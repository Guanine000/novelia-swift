package ech

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type recordingProgress struct {
	mu     sync.Mutex
	events [][3]int64
	stages []string
}

func (r *recordingProgress) OnProgress(received, total int64, attempt int) {
	r.mu.Lock()
	r.events = append(r.events, [3]int64{received, total, int64(attempt)})
	r.mu.Unlock()
}

func (r *recordingProgress) OnStage(stage string, attempt int) {
	r.mu.Lock()
	r.stages = append(r.stages, stage)
	r.mu.Unlock()
}

func TestStrongETag(t *testing.T) {
	for _, tc := range []struct{ in, want string }{{`"v1"`, `"v1"`}, {`W/"v1"`, ""}, {"v1", ""}} {
		if got := strongETag(tc.in); got != tc.want {
			t.Errorf("strongETag(%q)=%q want %q", tc.in, got, tc.want)
		}
	}
}

func TestDownloadEngineResumeAfterMidStreamDrop(t *testing.T) {
	payload := bytes.Repeat([]byte("Novelia-EPUB-Block-"), 12000) // ~228 KiB
	cutAt := len(payload) / 2
	var calls atomic.Int32
	var sawIfRange atomic.Bool

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := calls.Add(1)
		w.Header().Set("ETag", `"v1-etag"`)
		if n == 1 {
			w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write(payload[:cutAt])
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
			// 强制断开连接，模拟网络中断。
			if hj, ok := w.(http.Hijacker); ok {
				conn, _, err := hj.Hijack()
				if err == nil {
					_ = conn.Close()
				}
			}
			return
		}
		if r.Header.Get("If-Range") == `"v1-etag"` {
			sawIfRange.Store(true)
		}
		rangeHeader := r.Header.Get("Range")
		if !strings.HasPrefix(rangeHeader, "bytes=") {
			t.Errorf("expected Range header on retry, got %q", rangeHeader)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		startStr := strings.TrimSuffix(strings.TrimPrefix(rangeHeader, "bytes="), "-")
		start, err := strconv.Atoi(startStr)
		if err != nil || start <= 0 || start >= len(payload) {
			t.Errorf("unexpected resume offset: %q", rangeHeader)
			w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
			return
		}
		rest := payload[start:]
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, len(payload)-1, len(payload)))
		w.Header().Set("Content-Length", strconv.Itoa(len(rest)))
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write(rest)
	}))
	defer server.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "book.epub")
	part := filepath.Join(dir, "book.epub.part")

	engine := NewDownloadEngine(nil, nil, 2, 0)
	engine.retryBaseDelay = 5 * time.Millisecond
	task, err := engine.NewTask(server.URL+"/book.epub", `{"Accept":["application/epub+zip"]}`, dest, part, false, 10_000, 3)
	if err != nil {
		t.Fatalf("NewTask failed: %v", err)
	}
	progress := &recordingProgress{}
	res, err := task.Execute(progress)
	if err != nil {
		t.Fatalf("Execute failed: %v", err)
	}
	if res.StatusCode != http.StatusOK || !res.Resumed || res.Attempts != 2 {
		t.Fatalf("unexpected result: %+v", res)
	}
	if !sawIfRange.Load() {
		t.Fatalf("expected If-Range header matching stored ETag")
	}
	wantFinal := [3]int64{int64(len(payload)), int64(len(payload)), 2}
	if len(progress.events) == 0 || progress.events[len(progress.events)-1] != wantFinal {
		t.Fatalf("final progress = %v, want %v", progress.events, wantFinal)
	}
	got, err := os.ReadFile(dest)
	if err != nil {
		t.Fatalf("read destination failed: %v", err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("downloaded bytes mismatch: got %d want %d", len(got), len(payload))
	}
	if _, err := os.Stat(part); !os.IsNotExist(err) {
		t.Fatalf("part file should be moved away after completion")
	}
}

func TestDownloadEngineFallbackWhenServerIgnoresRangeOrReturns416(t *testing.T) {
	payload := []byte("full-content-from-zero")
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := calls.Add(1)
		if n == 1 && r.Header.Get("Range") != "" {
			w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(payload)))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	dir := t.TempDir()
	dest := filepath.Join(dir, "out.txt")
	part := filepath.Join(dir, "out.txt.part")
	// 伪造比远端更长的残片文件以触发 416。
	if err := os.WriteFile(part, bytes.Repeat([]byte("X"), 100), 0o600); err != nil {
		t.Fatal(err)
	}

	engine := NewDownloadEngine(nil, nil, 2, 0)
	engine.retryBaseDelay = 5 * time.Millisecond
	task, err := engine.NewTask(server.URL+"/out.txt", "{}", dest, part, false, 10_000, 2)
	if err != nil {
		t.Fatal(err)
	}
	if err := task.saveMetadata(partMetadata{
		Request: task.resumeIdentity(), Response: fingerprint(task.rawURL), ETag: `"old"`, Total: 200,
	}); err != nil {
		t.Fatal(err)
	}
	res, err := task.Execute(nil)
	if err != nil {
		t.Fatalf("Execute failed: %v", err)
	}
	if res.StatusCode != http.StatusOK || res.BytesWritten != int64(len(payload)) || calls.Load() != 2 {
		t.Fatalf("unexpected result: %+v", res)
	}
	got, _ := os.ReadFile(dest)
	if !bytes.Equal(got, payload) {
		t.Fatalf("got %q want %q", got, payload)
	}
}

func TestDownloadEngineRetries429And503ButNot401(t *testing.T) {
	var attempts atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/unauth" {
			attempts.Add(1)
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte("token expired"))
			return
		}
		n := attempts.Add(1)
		switch n {
		case 1:
			w.Header().Set("Retry-After", "1")
			w.WriteHeader(http.StatusTooManyRequests)
		case 2:
			w.WriteHeader(http.StatusServiceUnavailable)
		default:
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte("ok-after-retry"))
		}
	}))
	defer server.Close()

	dir := t.TempDir()
	engine := NewDownloadEngine(nil, nil, 2, 0)
	engine.retryBaseDelay = 5 * time.Millisecond

	// 429 -> 503 -> 200
	task, err := engine.NewTask(server.URL+"/flaky", "{}", filepath.Join(dir, "a.bin"), filepath.Join(dir, "a.part"), false, 5_000, 3)
	if err != nil {
		t.Fatal(err)
	}
	progress := &recordingProgress{}
	started := time.Now()
	res, err := task.Execute(progress)
	if err != nil {
		t.Fatalf("expected retry success, got %v", err)
	}
	if res.StatusCode != http.StatusOK || res.Attempts != 3 {
		t.Fatalf("unexpected result: %+v", res)
	}

	if elapsed := time.Since(started); elapsed < 900*time.Millisecond {
		t.Fatalf("Retry-After was ignored: %v", elapsed)
	}
	if want := []string{"queued", "waiting", "retrying", "waiting", "retrying", "waiting"}; !slices.Equal(progress.stages, want) {
		t.Fatalf("stages = %v, want %v", progress.stages, want)
	}

	// 401 绝不重试，直接返回给宿主做令牌续期。
	attempts.Store(0)
	unauthDest := filepath.Join(dir, "unauth.bin")
	task2, err := engine.NewTask(server.URL+"/unauth", "{}", unauthDest, filepath.Join(dir, "unauth.part"), false, 5_000, 3)
	if err != nil {
		t.Fatal(err)
	}
	res2, err := task2.Execute(nil)
	if err != nil {
		t.Fatalf("401 should return DownloadResult without transport error, got %v", err)
	}
	if res2.StatusCode != http.StatusUnauthorized || res2.Attempts != 1 || attempts.Load() != 1 {
		t.Fatalf("401 must not retry: res=%+v attempts=%d", res2, attempts.Load())
	}
}

func TestDownloadEngineConcurrencyAndRateLimit(t *testing.T) {
	var inFlight atomic.Int32
	var maxSeen atomic.Int32
	payload := bytes.Repeat([]byte("A"), 48*1024) // 48 KiB

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cur := inFlight.Add(1)
		for {
			prev := maxSeen.Load()
			if cur <= prev || maxSeen.CompareAndSwap(prev, cur) {
				break
			}
		}
		time.Sleep(40 * time.Millisecond)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(payload)
		inFlight.Add(-1)
	}))
	defer server.Close()

	dir := t.TempDir()
	engine := NewDownloadEngine(nil, nil, 2, 0)
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			task, err := engine.NewTask(server.URL+fmt.Sprintf("/f%d", idx), "{}", filepath.Join(dir, fmt.Sprintf("f%d", idx)), filepath.Join(dir, fmt.Sprintf("f%d.part", idx)), false, 10_000, 1)
			if err != nil {
				t.Errorf("NewTask %d: %v", idx, err)
				return
			}
			if _, err := task.Execute(nil); err != nil {
				t.Errorf("Execute %d: %v", idx, err)
			}
		}(i)
	}
	wg.Wait()
	if maxSeen.Load() > 2 {
		t.Fatalf("max concurrent exceeded 2: got %d", maxSeen.Load())
	}

	// 验证限速器：128 KiB 文件以 64 KiB/s 下载（初始突发 32 KiB），应耗时 >= 100ms。
	rateEngine := NewDownloadEngine(nil, nil, 1, 64*1024)
	bigPayload := bytes.Repeat([]byte("B"), 96*1024)
	rateServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(bigPayload)
	}))
	defer rateServer.Close()

	start := time.Now()
	task, err := rateEngine.NewTask(rateServer.URL+"/big", "{}", filepath.Join(dir, "big"), filepath.Join(dir, "big.part"), false, 10_000, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := task.Execute(nil); err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(start); elapsed < 400*time.Millisecond {
		t.Fatalf("expected rate-limited download to take >= 400ms, took %v", elapsed)
	}
}

func TestDownloadEngineCancel(t *testing.T) {
	started := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(bytes.Repeat([]byte("Z"), 8192))
		if f, ok := w.(http.Flusher); ok {
			f.Flush()
		}
		close(started)
		<-r.Context().Done()
	}))
	defer server.Close()

	dir := t.TempDir()
	engine := NewDownloadEngine(nil, nil, 1, 0)
	task, err := engine.NewTask(server.URL+"/slow", "{}", filepath.Join(dir, "slow"), filepath.Join(dir, "slow.part"), false, 10_000, 2)
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		<-started
		task.Cancel()
	}()
	_, err = task.Execute(nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("expected context.Canceled, got %v", err)
	}
	for _, path := range []string{task.destinationPath, task.partPath, task.metaPath()} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("unverified canceled download left %s: %v", filepath.Base(path), err)
		}
	}
}

// 本地假书源分别伪造版本变化、错误范围和无请求的 206，验证结果不会混入旧字节。
func TestDownloadEngineValidatesPartialResponse(t *testing.T) {
	for _, scenario := range []struct {
		name, etag, contentRange string
	}{
		{"changed version", `"new"`, "bytes 3-7/8"},
		{"missing validator", "", "bytes 3-7/8"},
		{"shifted start", `"old"`, "bytes 2-6/8"},
		{"short range", `"old"`, "bytes 3-6/8"},
		{"changed total", `"old"`, "bytes 3-8/9"},
		{"unknown total", `"old"`, "bytes 3-7/*"},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			var calls atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch calls.Add(1) {
				case 1:
					if r.Header.Get("Range") != "bytes=3-" || r.Header.Get("If-Range") != `"old"` {
						t.Errorf("first request did not use the saved validator: %v", r.Header)
					}
					w.Header().Set("ETag", scenario.etag)
					w.Header().Set("Content-Range", scenario.contentRange)
					w.WriteHeader(http.StatusPartialContent)
					_, _ = w.Write([]byte("stale"))
				default:
					if r.Header.Get("Range") != "" {
						t.Error("invalid partial response must lead to a full request")
					}
					_, _ = w.Write([]byte("new-data"))
				}
			}))
			defer server.Close()
			dir := t.TempDir()
			dest, part := filepath.Join(dir, "book.epub"), filepath.Join(dir, "book.part")
			task, err := NewDownloadEngine(nil, nil, 1, 0).NewTask(server.URL, "{}", dest, part, false, 2_000, 0)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(part, []byte("old"), 0o600); err != nil {
				t.Fatal(err)
			}
			if err := task.saveMetadata(partMetadata{
				Request: task.resumeIdentity(), Response: fingerprint(task.rawURL), ETag: `"old"`, Total: 8,
			}); err != nil {
				t.Fatal(err)
			}

			result, err := task.Execute(nil)
			if err != nil || result.Resumed || calls.Load() != 2 {
				t.Fatalf("expected full fallback: result=%+v calls=%d err=%v", result, calls.Load(), err)
			}
			if data, err := os.ReadFile(dest); err != nil || string(data) != "new-data" {
				t.Fatalf("full file=%q, err=%v", data, err)
			}
		})
	}

	t.Run("unsolicited partial", func(t *testing.T) {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			w.Header().Set("Content-Range", "bytes 0-3/8")
			w.WriteHeader(http.StatusPartialContent)
			_, _ = w.Write([]byte("half"))
		}))
		defer server.Close()
		dir := t.TempDir()
		dest := filepath.Join(dir, "book.epub")
		task, err := NewDownloadEngine(nil, nil, 1, 0).NewTask(server.URL, "{}", dest, dest+".part", false, 2_000, 1)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := task.Execute(nil); err == nil {
			t.Fatal("unsolicited 206 must not succeed")
		}
		if _, err := os.Stat(dest); !os.IsNotExist(err) {
			t.Fatalf("unexpected delivered file: %v", err)
		}
	})
}

type signalingProgress struct {
	stage func(string)
}

func (r signalingProgress) OnProgress(int64, int64, int) {}
func (r signalingProgress) OnStage(stage string, _ int)  { r.stage(stage) }

func TestDownloadEngineRetryAfterCanBeCancelled(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		w.Header().Set("Retry-After", "10")
		w.WriteHeader(http.StatusTooManyRequests)
	}))
	defer server.Close()
	dir := t.TempDir()
	dest := filepath.Join(dir, "out")
	task, err := NewDownloadEngine(nil, nil, 1, 0).NewTask(server.URL, "{}", dest, dest+".part", false, 2_000, 2)
	if err != nil {
		t.Fatal(err)
	}

	start := time.Now()
	_, err = task.Execute(signalingProgress{stage: func(stage string) {
		if stage == "retrying" {
			task.Cancel()
		}
	}})
	if !errors.Is(err, context.Canceled) || calls.Load() != 1 || time.Since(start) > 5*time.Second {
		t.Fatalf("retry delay was not cancellable: calls=%d, elapsed=%v, err=%v", calls.Load(), time.Since(start), err)
	}
}

func TestDownloadEngineSerializesSamePartAndCancelsWaiter(t *testing.T) {
	firstRequest := make(chan struct{})
	releaseFirst := make(chan struct{})
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if requests.Add(1) == 1 {
			close(firstRequest)
			select {
			case <-releaseFirst:
			case <-r.Context().Done():
				return
			}
		}
		_, _ = w.Write([]byte("payload"))
	}))
	defer server.Close()
	defer close(releaseFirst)
	dir := t.TempDir()
	part := filepath.Join(dir, "shared.part")
	newTask := func(filename string) *DownloadTask {
		task, err := NewDownloadEngine(nil, nil, 2, 0).NewTask(server.URL, "{}", filepath.Join(dir, filename), part, false, 2_000, 0)
		if err != nil {
			t.Fatal(err)
		}
		return task
	}
	first, waiter := newTask("first"), newTask("waiter")
	defer first.Cancel()
	firstResult := make(chan error, 1)
	go func() { _, err := first.Execute(nil); firstResult <- err }()
	select {
	case <-firstRequest:
	case <-time.After(2 * time.Second):
		t.Fatal("first download never reached the server")
	}

	queued := make(chan struct{})
	waiterResult := make(chan error, 1)
	go func() {
		_, err := waiter.Execute(signalingProgress{stage: func(stage string) {
			if stage == "queued" {
				close(queued)
			}
		}})
		waiterResult <- err
	}()
	<-queued
	select {
	case err := <-waiterResult:
		t.Fatalf("duplicate finished while the first task still owned the part: %v", err)
	case <-time.After(40 * time.Millisecond):
	}
	waiter.Cancel()
	select {
	case err := <-waiterResult:
		if !errors.Is(err, context.Canceled) || requests.Load() != 1 {
			t.Fatalf("waiting download used network or did not cancel: requests=%d err=%v", requests.Load(), err)
		}
	case <-time.After(time.Second):
		t.Fatal("waiting for a busy part ignored cancellation")
	}
	first.Cancel()
	if err := <-firstResult; !errors.Is(err, context.Canceled) {
		t.Fatalf("could not stop first download: %v", err)
	}
	if _, err := newTask("replacement").Execute(nil); err != nil {
		t.Fatalf("part was not released after cancellation: %v", err)
	}
}

// 两个认证请求即使被调用者错误地给了同一个残片路径，也不能共享残片。
func TestDownloadEngineRejectsPartFromDifferentCredentials(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer fixture-b" || r.Header.Get("Range") != "" {
			t.Errorf("unexpected account or resumed range: range=%q", r.Header.Get("Range"))
		}
		w.Header().Set("ETag", `"same-tag"`)
		_, _ = w.Write([]byte("second"))
	}))
	defer server.Close()
	dir := t.TempDir()
	dest, part := filepath.Join(dir, "file"), filepath.Join(dir, "file.part")
	engine := NewDownloadEngine(nil, nil, 1, 0)
	old, err := engine.NewTask(server.URL, `{"Authorization":["Bearer fixture-a"]}`, dest, part, false, 2_000, 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(part, []byte("fir"), 0o600); err != nil {
		t.Fatal(err)
	}
	meta := partMetadata{Request: old.resumeIdentity(), Response: fingerprint(old.rawURL), ETag: `"same-tag"`, Total: 6}
	if err := old.saveMetadata(meta); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(old.metaPath())
	if err != nil || bytes.Contains(raw, []byte("fixture-a")) || bytes.Contains(raw, []byte(server.URL)) {
		t.Fatalf("metadata should only store request and response fingerprints; read err=%v", err)
	}

	replacement, err := engine.NewTask(server.URL, `{"Authorization":["Bearer fixture-b"]}`, dest, part, false, 2_000, 0)
	if err != nil {
		t.Fatal(err)
	}
	result, err := replacement.Execute(nil)
	if err != nil || result.Resumed {
		t.Fatalf("unexpected cross-account resume result=%+v err=%v", result, err)
	}
	if data, err := os.ReadFile(dest); err != nil || string(data) != "second" {
		t.Fatalf("full file=%q, err=%v", data, err)
	}
}
