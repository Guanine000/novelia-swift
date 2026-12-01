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
}

func (r *recordingProgress) OnProgress(received, total int64, attempt int) {
	r.mu.Lock()
	r.events = append(r.events, [3]int64{received, total, int64(attempt)})
	r.mu.Unlock()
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
	if err := os.WriteFile(part+".meta.json", []byte(fmt.Sprintf(`{"url":%q}`, server.URL+"/out.txt")), 0o600); err != nil {
		t.Fatal(err)
	}

	engine := NewDownloadEngine(nil, nil, 2, 0)
	engine.retryBaseDelay = 5 * time.Millisecond
	task, err := engine.NewTask(server.URL+"/out.txt", "{}", dest, part, false, 10_000, 2)
	if err != nil {
		t.Fatal(err)
	}
	res, err := task.Execute(nil)
	if err != nil {
		t.Fatalf("Execute failed: %v", err)
	}
	if res.StatusCode != http.StatusOK || res.BytesWritten != int64(len(payload)) {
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
			w.Header().Set("Retry-After", "0")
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
	res, err := task.Execute(nil)
	if err != nil {
		t.Fatalf("expected retry success, got %v", err)
	}
	if res.StatusCode != http.StatusOK || res.Attempts != 3 {
		t.Fatalf("unexpected result: %+v", res)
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
}
