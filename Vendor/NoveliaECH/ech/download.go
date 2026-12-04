package ech

import (
	"compress/gzip"
	"context"
	"crypto/sha256"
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
	OnStage(stage string, attempt int)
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
	Request  string `json:"request"`
	Response string `json:"response"`
	ETag     string `json:"etag"`
	Total    int64  `json:"total"`
}

// 同一进程中的所有引擎共用路径互斥；等待同一残片时不占网络并发名额。
var activeParts = struct {
	sync.Mutex
	paths map[string]chan struct{}
}{paths: make(map[string]chan struct{})}

func acquirePart(ctx context.Context, path string) (func(), error) {
	for {
		activeParts.Lock()
		if err := ctx.Err(); err != nil {
			activeParts.Unlock()
			return nil, err
		}
		active := activeParts.paths[path]
		if active == nil {
			active = make(chan struct{})
			activeParts.paths[path] = active
			activeParts.Unlock()
			return func() {
				activeParts.Lock()
				delete(activeParts.paths, path)
				close(active)
				activeParts.Unlock()
			}, nil
		}
		activeParts.Unlock()
		select {
		case <-active:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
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
		// 等待过程仍保留已累积的额度；提前扣光会让小块读写的余量重复丢失。
		deficit := need - l.tokens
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
		if err := ctx.Err(); err != nil {
			e.semMu.Unlock()
			return err
		}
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

var errDownloadRedirect = errors.New("download redirect")

func (e *DownloadEngine) doRequest(useECH bool, req *http.Request, listener DownloadProgressListener, attempt int) (*http.Response, error) {
	// 两个传输都只发一跳，以便逐跳选择 ECH，并在跨源前裁掉凭据。
	standardClient := &http.Client{
		Transport:     e.standardTransport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	seen := make(map[string]struct{}, 4)
	for redirects := 0; ; redirects++ {
		seen[req.URL.String()] = struct{}{}
		echForHop := useECH && protectedURL(req.URL.String())
		var resp *http.Response
		var err error
		switch {
		case e.doOverride != nil:
			resp, err = e.doOverride(echForHop, req)
		case echForHop && e.echClient != nil:
			resp, err = e.echClient.doCurrent(req)
		case echForHop:
			return nil, errors.New("ECH download client unavailable")
		default:
			resp, err = standardClient.Do(req)
		}
		if err != nil {
			return nil, err
		}
		if listener != nil {
			listener.OnStage(fmt.Sprintf("response_%d", resp.StatusCode), attempt)
		}
		switch resp.StatusCode {
		case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther,
			http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
			_ = resp.Body.Close()
		default:
			return resp, nil
		}
		if redirects >= 10 {
			return nil, fmt.Errorf("%w: too many hops", errDownloadRedirect)
		}
		location := resp.Header.Get("Location")
		if location == "" {
			return nil, fmt.Errorf("%w: missing Location (HTTP %d)", errDownloadRedirect, resp.StatusCode)
		}
		next, err := req.URL.Parse(location)
		if err != nil || next.User != nil || next.Hostname() == "" {
			return nil, fmt.Errorf("%w: invalid Location", errDownloadRedirect)
		}
		sameOrigin := sameDownloadOrigin(req.URL, next)
		// 允许 HTTP 本地书源的同源跳转；HTTPS 请求绝不降级。
		if next.Scheme != "https" && !(next.Scheme == "http" && sameOrigin) {
			return nil, fmt.Errorf("%w: HTTPS required for cross-origin target", errDownloadRedirect)
		}

		if _, visited := seen[next.String()]; visited {
			return nil, fmt.Errorf("%w: loop", errDownloadRedirect)
		}

		hop := req.Clone(req.Context())
		hop.URL = next
		hop.Host = next.Host
		if !sameOrigin {
			// CDN 使用 Location 本身授权；只传输协商和 Range 所需的请求头。
			hop.Header = make(http.Header)
			for _, name := range []string{"Accept", "Accept-Encoding", "Cache-Control", "User-Agent", "Range", "If-Range"} {
				for _, value := range req.Header.Values(name) {
					hop.Header.Add(name, value)
				}
			}
		}
		req = hop
		if listener != nil {
			classification := "redirect_same"
			if !sameOrigin {
				classification = "redirect_cross"
			}
			listener.OnStage(fmt.Sprintf("%s_%d", classification, resp.StatusCode), attempt)
		}
	}
}

func sameDownloadOrigin(first, second *url.URL) bool {
	port := func(u *url.URL) string {
		if value := u.Port(); value != "" {
			return value
		}
		if u.Scheme == "https" {
			return "443"
		}
		return "80"
	}
	return first.Scheme == second.Scheme && strings.EqualFold(first.Hostname(), second.Hostname()) &&
		port(first) == port(second)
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
	partPath, err = filepath.Abs(partPath)
	if err != nil {
		return nil, err
	}
	destinationPath, err = filepath.Abs(destinationPath)
	if err != nil {
		return nil, err
	}
	if destinationPath == partPath || destinationPath == partPath+".meta.json" {
		return nil, errors.New("download destination overlaps partial file")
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

func (t *DownloadTask) resumeIdentity() string {
	// 请求头可能包含认证凭据，只持久化摘要。JSON 的 map 键以稳定顺序编码。
	headers, _ := json.Marshal(t.headers)
	return fingerprint(t.rawURL + "\n" + string(headers))
}

func fingerprint(value string) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte(value)))
}

func (m partMetadata) canResume(offset int64) bool {
	return offset > 0 && offset < m.Total && m.Response != "" && strongETag(m.ETag) != ""
}

func (t *DownloadTask) loadResumeState() (int64, partMetadata) {
	info, err := os.Stat(t.partPath)
	if err != nil || !info.Mode().IsRegular() {
		return 0, partMetadata{}
	}
	raw, err := os.ReadFile(t.metaPath())
	var meta partMetadata
	if err != nil || json.Unmarshal(raw, &meta) != nil || meta.Request != t.resumeIdentity() || !meta.canResume(info.Size()) {
		t.clearPartFiles()
		return 0, partMetadata{}
	}
	return info.Size(), meta
}

func (t *DownloadTask) saveMetadata(meta partMetadata) error {
	raw, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	return os.WriteFile(t.metaPath(), raw, 0o600)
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
				return time.Duration(min(seconds, 30)) * time.Second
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

// 只有带引号的强 ETag 才能作为 If-Range 验证器，弱验证器不能保证字节身份。
func strongETag(value string) string {
	v := strings.TrimSpace(value)
	if v == "" || strings.HasPrefix(strings.ToUpper(v), "W/") || len(v) < 2 || v[0] != '"' || v[len(v)-1] != '"' {
		return ""
	}
	return v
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
	if listener != nil {
		listener.OnStage("queued", 0)
	}
	releasePart, err := acquirePart(t.ctx, t.partPath)
	if err != nil {
		return nil, err
	}
	defer releasePart()
	if err := t.engine.acquireSlot(t.ctx); err != nil {
		return nil, err
	}
	defer t.engine.releaseSlot()
	waitForRetry := func(attempt int, response *http.Response) error {
		if listener != nil {
			listener.OnStage("retrying", attempt)
		}
		return sleepContext(t.ctx, t.engine.retryDelay(attempt, response))
	}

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
		// Range、Content-Length 和落盘计数应使用同一种字节表示。
		req.Header.Set("Accept-Encoding", "identity")
		if offset > 0 {
			req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
			req.Header.Set("If-Range", meta.ETag)
		}
		if listener != nil {
			listener.OnStage("waiting", attempt)
		}

		resp, err := t.engine.doRequest(t.useECH, req, listener, attempt)
		if err != nil {
			if reqCancel != nil {
				reqCancel()
			}
			if t.ctx.Err() != nil {
				return nil, t.ctx.Err()
			}
			if errors.Is(err, errDownloadRedirect) {
				return nil, err
			}
			lastErr = err
			if attempt < maxAttempts {
				if waitErr := waitForRetry(attempt, nil); waitErr != nil {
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
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				if waitErr := waitForRetry(attempt, resp); waitErr != nil {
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

		responseIdentity := ""
		if resp.Request != nil && resp.Request.URL != nil {
			responseIdentity = fingerprint(resp.Request.URL.String())
		}
		encoding := strings.TrimSpace(resp.Header.Get("Content-Encoding"))
		compressed := strings.EqualFold(encoding, "gzip")
		if encoding != "" && !strings.EqualFold(encoding, "identity") && !compressed {
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			return nil, errors.New("unexpected download content encoding")
		}
		etag := strongETag(resp.Header.Get("ETag"))
		totalBytes := resp.ContentLength
		flags := os.O_CREATE | os.O_WRONLY | os.O_TRUNC
		if resp.StatusCode == http.StatusPartialContent {
			start, end, total, ok := parseContentRange(resp.Header.Get("Content-Range"))
			validLength := resp.ContentLength < 0 || resp.ContentLength == total-start
			if compressed || !ok || offset == 0 || start != offset || total != meta.Total || end != total-1 ||
				!validLength || etag != meta.ETag || responseIdentity != meta.Response {
				// 压缩表示、版本、最终地址或范围不符时，丢弃旧残片并允许一次完整请求。
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				t.clearPartFiles()
				if offset == 0 || rangeResetDone {
					return nil, errors.New("unverified partial download response")
				}
				offset, meta = 0, partMetadata{}
				rangeResetDone = true
				attempt--
				continue
			}
			totalBytes = total
			flags = os.O_WRONLY | os.O_APPEND
			resumedAny = true
		} else {
			// 先废弃旧身份，避免全量重写在任一时刻被误认为旧版本的残片。
			offset = 0
			resumedAny = false
			if err := os.Remove(t.metaPath()); err != nil && !os.IsNotExist(err) {
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				return nil, fmt.Errorf("reset partial download metadata: %w", err)
			}
			meta = partMetadata{Request: t.resumeIdentity(), Response: responseIdentity, ETag: etag, Total: totalBytes}
			if compressed {
				// 解压后的字节数与 HTTP Content-Length/Range 无关，gzip 响应不可续传。
				totalBytes = -1
				meta = partMetadata{}
			}
		}
		file, err := os.OpenFile(t.partPath, flags, 0o600)
		if err != nil {
			_ = resp.Body.Close()
			if reqCancel != nil {
				reqCancel()
			}
			return nil, fmt.Errorf("open part file: %w", err)
		}
		if offset == 0 && meta.canResume(1) {
			if err := t.saveMetadata(meta); err != nil {
				// 元数据不可用时，本次传输仍可完整结束，出错时从头重来。
				meta = partMetadata{}
			}
		}

		var body io.Reader = resp.Body
		var gz *gzip.Reader
		if compressed {
			var gzipErr error
			gz, gzipErr = gzip.NewReader(resp.Body)
			if gzipErr != nil {
				_ = file.Close()
				_ = resp.Body.Close()
				if reqCancel != nil {
					reqCancel()
				}
				t.clearPartFiles()
				return nil, fmt.Errorf("decode gzip download: %w", gzipErr)
			}
			body = gz
		}
		written, streamErr := t.streamBody(reqCtx, file, body, offset, totalBytes, attempt, listener)
		if gz != nil {
			_ = gz.Close()
			if streamErr != nil {
				streamErr = fmt.Errorf("decode gzip download: %w", streamErr)
			}
		}
		closeErr := file.Close()
		_ = resp.Body.Close()
		if reqCancel != nil {
			reqCancel()
		}

		if streamErr == nil && totalBytes >= 0 && written != totalBytes {
			streamErr = io.ErrUnexpectedEOF
		}
		if streamErr != nil || closeErr != nil || t.ctx.Err() != nil {
			offset = written
			if compressed || closeErr != nil || errors.Is(streamErr, errExcessDownloadBody) || !meta.canResume(offset) {
				t.clearPartFiles()
				offset, meta = 0, partMetadata{}
			}
			if err := t.ctx.Err(); err != nil {
				return nil, err
			}
			lastErr = errors.Join(streamErr, closeErr)
			if attempt < maxAttempts {
				if waitErr := waitForRetry(attempt, nil); waitErr != nil {
					return nil, waitErr
				}
				continue
			}
			return nil, lastErr
		}
		resultHeaders := resp.Header.Clone()
		if compressed {
			resultHeaders.Del("Content-Encoding")
			resultHeaders.Del("Content-Length")
			resultHeaders.Del("Content-Range")
		}

		// 原子交付文件后再删残片元数据，交付失败时保留原目标。
		if err := os.Rename(t.partPath, t.destinationPath); err != nil {
			return nil, fmt.Errorf("commit download file: %w", err)
		}
		_ = os.Remove(t.metaPath())
		if listener != nil {
			finalTotal := totalBytes
			if finalTotal < 0 {
				finalTotal = written
			}
			listener.OnProgress(written, finalTotal, attempt)
		}
		return &DownloadResult{
			StatusCode:   http.StatusOK,
			HeadersJSON:  encodeHeadersJSON(resultHeaders),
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

var errExcessDownloadBody = errors.New("download body exceeds its stated length")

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
			if totalBytes >= 0 && int64(n) > totalBytes-written {
				return written, errExcessDownloadBody
			}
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
