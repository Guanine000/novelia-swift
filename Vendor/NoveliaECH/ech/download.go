package ech

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// DownloadProgressListener 接收下载字节进度回调；在 Go 工作协程中调用，宿主需自行切回主线程更新 UI。
type DownloadProgressListener interface {
	OnProgress(receivedBytes, totalBytes int64, attempt int)
}

// DownloadResult 描述单次下载任务的最终 HTTP 结果与落盘统计。
type DownloadResult struct {
	StatusCode   int
	HeadersJSON  string
	BytesWritten int64
	Resumed      bool
	Attempts     int
}

type partMetadata struct {
	URL          string `json:"url"`
	ETag         string `json:"etag,omitempty"`
	LastModified string `json:"lastModified,omitempty"`
}

// byteRateLimiter 是支持动态调整速率的令牌桶，0 表示不限速。
type byteRateLimiter struct {
	mu           sync.Mutex
	bytesPerSec  float64
	tokens       float64
	maxBurst     float64
	lastRefillAt time.Time
}

func newByteRateLimiter(bytesPerSecond int64) *byteRateLimiter {
	l := &byteRateLimiter{lastRefillAt: time.Now()}
	l.setRate(bytesPerSecond)
	return l
}

func (l *byteRateLimiter) setRate(bytesPerSecond int64) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if bytesPerSecond <= 0 {
		l.bytesPerSec = 0
		l.tokens = 0
		l.maxBurst = 0
		return
	}
	l.bytesPerSec = float64(bytesPerSecond)
	// 允许 0.5 秒突发（至少 32 KiB），避免小块写入过于频繁地睡眠。
	burst := l.bytesPerSec * 0.5
	if burst < 32*1024 {
		burst = 32 * 1024
	}
	l.maxBurst = burst
	if l.tokens > l.maxBurst || l.tokens == 0 {
		l.tokens = l.maxBurst
	}
	l.lastRefillAt = time.Now()
}

func (l *byteRateLimiter) wait(ctx context.Context, n int) error {
	if n <= 0 {
		return nil
	}
	for {
		l.mu.Lock()
		if l.bytesPerSec <= 0 {
			l.mu.Unlock()
			return nil
		}
		now := time.Now()
		elapsed := now.Sub(l.lastRefillAt).Seconds()
		if elapsed > 0 {
			l.tokens += elapsed * l.bytesPerSec
			if l.tokens > l.maxBurst {
				l.tokens = l.maxBurst
			}
			l.lastRefillAt = now
		}
		need := float64(n)
		if l.tokens >= need {
			l.tokens -= need
			l.mu.Unlock()
			return nil
		}
		deficit := need - l.tokens
		l.tokens = 0
		waitDuration := time.Duration((deficit / l.bytesPerSec) * float64(time.Second))
		if waitDuration < time.Millisecond {
			waitDuration = time.Millisecond
		}
		l.mu.Unlock()

		timer := time.NewTimer(waitDuration)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}

// DownloadEngine 管理下载并发上限、全局字节限速与传输复用（支持复用 ECH 或走标准代理传输）。
type DownloadEngine struct {
	echClient         *Client
	proxy             ProxyResolver
	standardTransport *http.Transport

	semMu         sync.Mutex
	maxConcurrent int
	activeCount   int
	waiters       []chan struct{}

	limiter *byteRateLimiter

	// 测试可覆盖重试基数与响应执行函数。
	retryBaseDelay time.Duration
	retryMaxDelay  time.Duration
	doOverride     func(useECH bool, req *http.Request) (*http.Response, error)
}

func NewDownloadEngine(echClient *Client, proxy ProxyResolver, maxConcurrent int, maxBytesPerSecond int64) *DownloadEngine {
	if maxConcurrent <= 0 {
		maxConcurrent = 2
	}
	if maxConcurrent > 16 {
		maxConcurrent = 16
	}
	engine := &DownloadEngine{
		echClient:      echClient,
		proxy:          proxy,
		maxConcurrent:  maxConcurrent,
		limiter:        newByteRateLimiter(maxBytesPerSecond),
		retryBaseDelay: 500 * time.Millisecond,
		retryMaxDelay:  15 * time.Second,
	}
	engine.standardTransport = &http.Transport{
		Proxy: func(req *http.Request) (*url.URL, error) {
			if proxy == nil || req == nil || req.URL == nil {
				return nil, nil
			}
			return selectedProxy(proxy, req.URL.String())
		},
		DialContext: (&net.Dialer{
			Timeout:   30 * time.Second,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          32,
		MaxIdleConnsPerHost:   8,
		IdleConnTimeout:       90 * time.Second,
		TLSHandshakeTimeout:   20 * time.Second,
		ExpectContinueTimeout: time.Second,
	}
	return engine
}

func (e *DownloadEngine) SetMaxConcurrent(maxConcurrent int) {
	if maxConcurrent <= 0 {
		maxConcurrent = 2
	}
	if maxConcurrent > 16 {
		maxConcurrent = 16
	}
	e.semMu.Lock()
	e.maxConcurrent = maxConcurrent
	e.wakeWaitersLocked()
	e.semMu.Unlock()
}

func (e *DownloadEngine) SetMaxBytesPerSecond(maxBytesPerSecond int64) {
	e.limiter.setRate(maxBytesPerSecond)
}

func (e *DownloadEngine) acquireSlot(ctx context.Context) error {
	for {
		e.semMu.Lock()
		if e.activeCount < e.maxConcurrent {
			e.activeCount++
			e.semMu.Unlock()
			return nil
		}
		ch := make(chan struct{})
		e.waiters = append(e.waiters, ch)
		e.semMu.Unlock()

		select {
		case <-ctx.Done():
			e.semMu.Lock()
			for i, w := range e.waiters {
				if w == ch {
					e.waiters = append(e.waiters[:i], e.waiters[i+1:]...)
					break
				}
			}
			e.semMu.Unlock()
			return ctx.Err()
		case <-ch:
		}
	}
}

func (e *DownloadEngine) releaseSlot() {
	e.semMu.Lock()
	if e.activeCount > 0 {
		e.activeCount--
	}
	e.wakeWaitersLocked()
	e.semMu.Unlock()
}

func (e *DownloadEngine) wakeWaitersLocked() {
	for e.activeCount < e.maxConcurrent && len(e.waiters) > 0 {
		ch := e.waiters[0]
		e.waiters = e.waiters[1:]
		close(ch)
	}
}

func (e *DownloadEngine) doRequest(useECH bool, req *http.Request) (*http.Response, error) {
	if e.doOverride != nil {
		return e.doOverride(useECH, req)
	}
	if useECH && e.echClient != nil && req.URL != nil && protectedURL(req.URL.String()) {
		return e.echClient.doCurrent(req)
	}
	client := &http.Client{
		Transport: e.standardTransport,
	}
	return client.Do(req)
}

// DownloadTask 表示单次可取消、可断点续传的文件下载任务。
type DownloadTask struct {
	engine          *DownloadEngine
	rawURL          string
	headers         map[string][]string
	destinationPath string
	partPath        string
	useECH          bool
	timeout         time.Duration
	maxRetries      int

	ctx    context.Context
	cancel context.CancelFunc
}

func (e *DownloadEngine) NewTask(rawURL, headersJSON, destinationPath, partPath string, useECH bool, timeoutMillis int64, maxRetries int) (*DownloadTask, error) {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return nil, errors.New("invalid download URL")
	}
	if strings.TrimSpace(destinationPath) == "" || strings.TrimSpace(partPath) == "" {
		return nil, errors.New("invalid download path")
	}
	headers := make(map[string][]string)
	if strings.TrimSpace(headersJSON) != "" {
		if err := json.Unmarshal([]byte(headersJSON), &headers); err != nil {
			return nil, errors.New("invalid download headers")
		}
	}
	if maxRetries < 0 {
		maxRetries = 3
	}
	if maxRetries > 8 {
		maxRetries = 8
	}
	var timeout time.Duration
	if timeoutMillis > 0 {
		timeout = time.Duration(timeoutMillis) * time.Millisecond
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &DownloadTask{
		engine:          e,
		rawURL:          u.String(),
		headers:         headers,
		destinationPath: destinationPath,
		partPath:        partPath,
		useECH:          useECH,
		timeout:         timeout,
		maxRetries:      maxRetries,
		ctx:             ctx,
		cancel:          cancel,
	}, nil
}

func (t *DownloadTask) Cancel() {
	t.cancel()
}

func (t *DownloadTask) metaPath() string {
	return t.partPath + ".meta.json"
}

func (t *DownloadTask) loadResumeState() (int64, partMetadata) {
	info, err := os.Stat(t.partPath)
	if err != nil || info.IsDir() || info.Size() <= 0 {
		return 0, partMetadata{}
	}
	raw, err := os.ReadFile(t.metaPath())
	if err != nil {
		// 没有匹配的元数据时保守重置，避免拼接不同请求的历史残片。
		_ = os.Remove(t.partPath)
		return 0, partMetadata{}
	}
	var meta partMetadata
	if err := json.Unmarshal(raw, &meta); err != nil || meta.URL != t.rawURL {
		_ = os.Remove(t.partPath)
		_ = os.Remove(t.metaPath())
		return 0, partMetadata{}
	}
	return info.Size(), meta
}

func (t *DownloadTask) saveMetadata(meta partMetadata) {
	if raw, err := json.Marshal(meta); err == nil {
		_ = os.MkdirAll(filepath.Dir(t.metaPath()), 0o755)
		_ = os.WriteFile(t.metaPath(), raw, 0o600)
	}
}

func (t *DownloadTask) clearPartFiles() {
	_ = os.Remove(t.partPath)
	_ = os.Remove(t.metaPath())
}

func isRetryableStatus(code int) bool {
	switch code {
	case http.StatusRequestTimeout, http.StatusTooManyRequests,
		http.StatusInternalServerError, http.StatusBadGateway,
		http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return true
	default:
		return false
	}
}

func (e *DownloadEngine) retryDelay(attempt int, resp *http.Response) time.Duration {
	if resp != nil {
		if raw := strings.TrimSpace(resp.Header.Get("Retry-After")); raw != "" {
			if seconds, err := strconv.Atoi(raw); err == nil && seconds >= 0 {
				d := time.Duration(seconds) * time.Second
				if d > 30*time.Second {
					d = 30 * time.Second
				}
				return d
			}
			if when, err := http.ParseTime(raw); err == nil {
				if d := time.Until(when); d > 0 {
					if d > 30*time.Second {
						d = 30 * time.Second
					}
					return d
				}
			}
		}
	}
	base := e.retryBaseDelay
	if base <= 0 {
		base = 500 * time.Millisecond
	}
	maxDelay := e.retryMaxDelay
	if maxDelay <= 0 {
		maxDelay = 15 * time.Second
	}
	shift := attempt - 1
	if shift < 0 {
		shift = 0
	}
	if shift > 10 {
		shift = 10
	}
	delay := base * time.Duration(1<<shift)
	if delay > maxDelay {
		delay = maxDelay
	}
	// 加入 0~20% 抖动，避免并发重试齐步打向服务端。
	if delay >= 10*time.Millisecond {
		jitter := time.Duration(rand.Int63n(int64(delay / 5)))
		delay += jitter
	}
	return delay
}

func parseContentRange(header string) (start, end, total int64, ok bool) {
	// 形如 "bytes 100-199/200" 或 "bytes 100-199/*"
	h := strings.TrimSpace(header)
	if !strings.HasPrefix(strings.ToLower(h), "bytes ") {
		return 0, 0, -1, false
	}
	rest := strings.TrimSpace(h[6:])
	slash := strings.IndexByte(rest, '/')
	if slash < 0 {
		return 0, 0, -1, false
	}
	rangePart := strings.TrimSpace(rest[:slash])
	totalPart := strings.TrimSpace(rest[slash+1:])
	dash := strings.IndexByte(rangePart, '-')
	if dash < 0 {
		return 0, 0, -1, false
	}
	s, err1 := strconv.ParseInt(rangePart[:dash], 10, 64)
	e, err2 := strconv.ParseInt(rangePart[dash+1:], 10, 64)
	if err1 != nil || err2 != nil || s < 0 || e < s {
		return 0, 0, -1, false
	}
	if totalPart == "*" {
		return s, e, -1, true
	}
	tot, err3 := strconv.ParseInt(totalPart, 10, 64)
	if err3 != nil || tot <= e {
		return 0, 0, -1, false
	}
	return s, e, tot, true
}

func encodeHeadersJSON(h http.Header) string {
	if h == nil {
		return "{}"
	}
	raw, err := json.Marshal(h)
	if err != nil {
		return "{}"
	}
	return string(raw)
}

func writeErrorPreview(destinationPath string, body io.Reader) int64 {
	_ = os.MkdirAll(filepath.Dir(destinationPath), 0o755)
	data, _ := io.ReadAll(io.LimitReader(body, 64*1024))
	_ = os.WriteFile(destinationPath, data, 0o600)
	return int64(len(data))
}

func (t *DownloadTask) Execute(listener DownloadProgressListener) (*DownloadResult, error) {
	if err := t.engine.acquireSlot(t.ctx); err != nil {
		return nil, err
	}
	defer t.engine.releaseSlot()

	if err := os.MkdirAll(filepath.Dir(t.destinationPath), 0o755); err != nil {
		return nil, fmt.Errorf("create destination dir: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(t.partPath), 0o755); err != nil {
		return nil, fmt.Errorf("create part dir: %w", err)
	}

	offset, meta := t.loadResumeState()
	resumedAny := false
	rangeResetDone := false
	var lastErr error

	maxAttempts := t.maxRetries + 1
	for attempt := 1; attempt <= maxAttempts; attempt++ {
		if err := t.ctx.Err(); err != nil {
			return nil, err
		}

		reqCtx := t.ctx
		var reqCancel context.CancelFunc
		if t.timeout > 0 {
			reqCtx, reqCancel = context.WithTimeout(t.ctx, t.timeout)
		}
		req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, t.rawURL, nil)
		if err != nil {
			if reqCancel != nil {
				reqCancel()
			}
			return nil, err
		}
		for name, values := range t.headers {
			switch strings.ToLower(name) {
			case "host", "content-length", "connection", "transfer-encoding", "range", "if-range":
				continue
			}
			for _, v := range values {
				req.Header.Add(name, v)
			}
		}
		if req.Header.Get("User-Agent") == "" {
			req.Header.Set("User-Agent", "Novelia-ECH/1")
		}
		if offset > 0 {
			req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
			if meta.ETag != "" {
				req.Header.Set("If-Range", meta.ETag)
			} else if meta.LastModified != "" {
				req.Header.Set("If-Range", meta.LastModified)
			}
		}

		resp, err := t.engine.doRequest(t.useECH, req)
		if err != nil {
			if reqCancel != nil {
				reqCancel()
			}
			if t.ctx.Err() != nil {
				return nil, t.ctx.Err()
			}
			lastErr = err
			if attempt < maxAttempts {
				if waitErr := sleepContext(t.ctx, t.engine.retryDelay(attempt, nil)); waitErr != nil {
					return nil, waitErr
				}
				continue
			}
			return nil, lastErr
		}

		// 416 表示本地残片超出远端长度，清空残片并立即从 0 重试一次。
		if resp.StatusCode == http.StatusRequestedRangeNotSatisfiable && offset > 0 && !rangeResetDone {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 8*1024))
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			t.clearPartFiles()
			offset = 0
			meta = partMetadata{}
			rangeResetDone = true
			attempt--
			continue
		}

		// 可重试的 HTTP 状态码（408/429/5xx）。
		if isRetryableStatus(resp.StatusCode) {
			if attempt < maxAttempts {
				delay := t.engine.retryDelay(attempt, resp)
				_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 8*1024))
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				if waitErr := sleepContext(t.ctx, delay); waitErr != nil {
					return nil, waitErr
				}
				continue
			}
			written := writeErrorPreview(t.destinationPath, resp.Body)
			headersJSON := encodeHeadersJSON(resp.Header)
			status := resp.StatusCode
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			return &DownloadResult{
				StatusCode:   status,
				HeadersJSON:  headersJSON,
				BytesWritten: written,
				Resumed:      resumedAny,
				Attempts:     attempt,
			}, nil
		}

		// 不可重试的非 2xx（如 401/403/404）：立即交回宿主处理（如 401 续期）。
		if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
			written := writeErrorPreview(t.destinationPath, resp.Body)
			headersJSON := encodeHeadersJSON(resp.Header)
			status := resp.StatusCode
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			return &DownloadResult{
				StatusCode:   status,
				HeadersJSON:  headersJSON,
				BytesWritten: written,
				Resumed:      resumedAny,
				Attempts:     attempt,
			}, nil
		}

		appendMode := false
		var totalBytes int64 = -1
		if resp.StatusCode == http.StatusPartialContent && offset > 0 {
			start, _, total, ok := parseContentRange(resp.Header.Get("Content-Range"))
			if ok && start == offset {
				appendMode = true
				resumedAny = true
				totalBytes = total
				if totalBytes < 0 && resp.ContentLength >= 0 {
					totalBytes = offset + resp.ContentLength
				}
			} else {
				// 服务端返回的起始偏移与预期不一致，回退为从 0 重下。
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				t.clearPartFiles()
				offset = 0
				meta = partMetadata{}
				if attempt < maxAttempts {
					continue
				}
				return nil, errors.New("unexpected content-range from server")
			}
		} else {
			// 200 OK：从头覆盖写入（即使之前请求了 Range，服务端不支持也平滑降级）。
			offset = 0
			if resp.ContentLength >= 0 {
				totalBytes = resp.ContentLength
			}
		}

		meta = partMetadata{
			URL:          t.rawURL,
			ETag:         strings.TrimSpace(resp.Header.Get("ETag")),
			LastModified: strings.TrimSpace(resp.Header.Get("Last-Modified")),
		}
		t.saveMetadata(meta)

		flags := os.O_CREATE | os.O_WRONLY
		if appendMode {
			flags |= os.O_APPEND
		} else {
			flags |= os.O_TRUNC
		}
		file, err := os.OpenFile(t.partPath, flags, 0o600)
		if err != nil {
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			return nil, fmt.Errorf("open part file: %w", err)
		}

		written, streamErr := t.streamBody(reqCtx, file, resp.Body, offset, totalBytes, attempt, listener)
		closeErr := file.Close()
		_ = resp.Body.Close()
		if reqCancel != nil {
			reqCancel()
		}

		if streamErr == nil && closeErr == nil {
			// 校验已知 Content-Length 是否完整接收。
			if totalBytes >= 0 && written < totalBytes {
				streamErr = io.ErrUnexpectedEOF
			}
		}

		if streamErr != nil || closeErr != nil {
			if t.ctx.Err() != nil {
				return nil, t.ctx.Err()
			}
			offset = written
			if streamErr != nil {
				lastErr = streamErr
			} else {
				lastErr = closeErr
			}
			if attempt < maxAttempts {
				if waitErr := sleepContext(t.ctx, t.engine.retryDelay(attempt, nil)); waitErr != nil {
					return nil, waitErr
				}
				continue
			}
			return nil, lastErr
		}

		// 下载完整：清理元数据并原子移动到最终目标路径。
		_ = os.Remove(t.metaPath())
		_ = os.Remove(t.destinationPath)
		if err := os.Rename(t.partPath, t.destinationPath); err != nil {
			return nil, fmt.Errorf("commit download file: %w", err)
		}
		if listener != nil {
			finalTotal := totalBytes
			if finalTotal < 0 {
				finalTotal = written
			}
			listener.OnProgress(written, finalTotal, attempt)
		}
		return &DownloadResult{
			StatusCode:   http.StatusOK,
			HeadersJSON:  encodeHeadersJSON(resp.Header),
			BytesWritten: written,
			Resumed:      resumedAny,
			Attempts:     attempt,
		}, nil
	}

	if lastErr != nil {
		return nil, lastErr
	}
	return nil, errors.New("download failed")
}

func (t *DownloadTask) streamBody(
	ctx context.Context,
	file *os.File,
	body io.Reader,
	initialOffset int64,
	totalBytes int64,
	attempt int,
	listener DownloadProgressListener,
) (int64, error) {
	buf := make([]byte, 32*1024)
	written := initialOffset
	lastReportedBytes := initialOffset
	lastReportedAt := time.Now()
	if listener != nil {
		listener.OnProgress(written, totalBytes, attempt)
	}
	for {
		if err := ctx.Err(); err != nil {
			return written, err
		}
		n, readErr := body.Read(buf)
		if n > 0 {
			if err := t.engine.limiter.wait(ctx, n); err != nil {
				return written, err
			}
			wn, writeErr := file.Write(buf[:n])
			written += int64(wn)
			if writeErr != nil {
				return written, writeErr
			}
			if wn != n {
				return written, io.ErrShortWrite
			}
			if listener != nil && (written-lastReportedBytes >= 64*1024 || time.Since(lastReportedAt) >= 100*time.Millisecond) {
				listener.OnProgress(written, totalBytes, attempt)
				lastReportedBytes = written
				lastReportedAt = time.Now()
			}
		}
		if readErr != nil {
			if errors.Is(readErr, io.EOF) {
				return written, nil
			}
			return written, readErr
		}
	}
}

func sleepContext(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return ctx.Err()
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
