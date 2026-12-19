package source

import (
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/netproxy"
)

// cookieContextKey carries the current source instance id through the request
// context so FetchDetailed can attach the source's persisted cookie jar and
// handle a 403 + Set-Cookie challenge. Only sources with cookieStore enabled
// set these values; everyone else keeps the plain, cookie-free behaviour.
type cookieContextKey struct{}

type cookieContextValue struct {
	sourceID string
	enabled  bool
}

// WithCookieContext marks a request as belonging to one source and whether
// that source opted into persistent cookie storage.
func WithCookieContext(ctx context.Context, sourceID string, enabled bool) context.Context {
	return context.WithValue(ctx, cookieContextKey{}, cookieContextValue{sourceID: sourceID, enabled: enabled})
}

func cookieContext(ctx context.Context) cookieContextValue {
	if ctx == nil {
		return cookieContextValue{}
	}
	value, _ := ctx.Value(cookieContextKey{}).(cookieContextValue)
	return value
}

const (
	DefaultMaxPageBytes  = 8 << 20
	DefaultMaxImageBytes = 16 << 20
	fetchTimeout         = 15 * time.Second
	maxRedirects         = 5

	// defaultUserAgent mimics a mainstream desktop browser. Many novel sites
	// reject non-browser UAs outright with 403; a source may still override
	// this through its "header" field (applied after the default).
	defaultUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

	// transientRetryLimit is the number of extra attempts for connection-
	// level hiccups (EOF, reset) and retryable status codes (429/502/503/504).
	transientRetryLimit = 2
)

// isTransientStatus reports whether a status code is worth retrying. These are
// gateway/rate-limit hiccups that frequently clear on an immediate retry,
// unlike a genuine 404/403 which will never succeed no matter how often tried.
func isTransientStatus(code int) bool {
	switch code {
	case http.StatusTooManyRequests, http.StatusBadGateway,
		http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return true
	}
	return false
}

// isTransientNetErr reports whether a transport error looks like a short-lived
// connection hiccup rather than a permanent DNS/SSRF/parse failure.
func isTransientNetErr(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	for _, token := range []string{"eof", "connection reset", "broken pipe", "unexpected eof"} {
		if strings.Contains(msg, token) {
			return true
		}
	}
	// net.Error timeouts are occasionally transient too, but only the explicit
	// "context deadline exceeded" is excluded (a real timeout should stay slow).
	return false
}

// isCertVerifyError reports whether a transport error is an x509 certificate
// verification failure — the cases a source author can only fix by disabling
// verification for that site (self-signed / expired certificates).
func isCertVerifyError(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "x509:") ||
		strings.Contains(msg, "certificate signed by unknown authority") ||
		strings.Contains(msg, "certificate has expired or is not yet valid")
}

func privateSourcesAllowed() bool {
	value := strings.TrimSpace(os.Getenv("NOWEN_ALLOW_PRIVATE_SOURCES"))
	return value == "1" || strings.EqualFold(value, "true")
}

func isBlockedIP(ip net.IP) bool {
	return ip == nil || ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() ||
		ip.IsLinkLocalMulticast() || ip.IsMulticast() || ip.IsUnspecified()
}

// hostOf 从原始 URL 中取主机名，解析失败返回空串（后续校验会给出具体错误）。
func hostOf(rawURL string) string {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	return parsed.Hostname()
}

// assertPublicHost blocks SSRF by resolving the host and rejecting any
// non-public address. Local debugging can opt in via NOWEN_ALLOW_PRIVATE_SOURCES.
func assertPublicHost(rawURL string) error {
	return checkPublicHost(rawURL, false)
}

// checkPublicHost 是 assertPublicHost 的实现。
//
// allowUnresolved 为 true 表示这次请求会经站点代理转发（DNS 由代理解析）：
// 此时本地解析失败不再阻断，否则被污染的域名会在请求发出前就被拒掉，
// 代理配置形同虚设。解析成功时仍照旧拒绝私网地址，恶意书源指向内网依旧挡得住。
func checkPublicHost(rawURL string, allowUnresolved bool) error {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return fmt.Errorf("invalid URL: %w", err)
	}
	scheme := strings.ToLower(parsed.Scheme)
	if scheme != "http" && scheme != "https" {
		return fmt.Errorf("unsupported URL scheme %q", scheme)
	}
	if privateSourcesAllowed() {
		return nil
	}
	host := parsed.Hostname()
	if host == "" {
		return fmt.Errorf("URL has no host")
	}
	if ip := net.ParseIP(host); ip != nil {
		if isBlockedIP(ip) {
			return fmt.Errorf("target address is private, access denied")
		}
		return nil
	}
	addresses, err := net.LookupIP(host)
	if err != nil {
		if allowUnresolved {
			return nil
		}
		return fmt.Errorf("resolve host: %w", err)
	}
	if len(addresses) == 0 {
		if allowUnresolved {
			return nil
		}
		return fmt.Errorf("host has no addresses")
	}
	for _, ip := range addresses {
		if isBlockedIP(ip) {
			return fmt.Errorf("target address is private, access denied")
		}
	}
	return nil
}

// Fetch performs a bounded, SSRF-guarded GET. The caller decides the size
// limit; both page and image payloads use the same guard.
func Fetch(ctx context.Context, rawURL, referer string, maxBytes int64) ([]byte, string, error) {
	return FetchWithHeaders(ctx, rawURL, referer, maxBytes, nil)
}

// FetchWithHeaders is Fetch with per-source headers (Legado's "header" field).
// Custom headers are applied last so a source can override the default UA.
func FetchWithHeaders(ctx context.Context, rawURL, referer string, maxBytes int64, headers map[string]string) ([]byte, string, error) {
	return FetchWithOptions(ctx, rawURL, referer, maxBytes, headers, RequestOptions{})
}

// RequestOptions mirrors the ",{...}" suffix Legado allows after a rule URL.
// Plenty of sources only answer a POST search, and the body carries the
// {{key}}/{{page}} placeholders exactly like the URL does.
type RequestOptions struct {
	Method  string
	Body    string
	Headers map[string]string
}

// FetchResult is the full response, for callers (JS rules) that need the
// status line or response headers as well as the body.
type FetchResult struct {
	Body        []byte
	ContentType string
	Status      int
	Header      http.Header
}

// FetchWithOptions performs the request described by opts. A GET with no
// options behaves exactly like FetchWithHeaders.
func FetchWithOptions(ctx context.Context, rawURL, referer string, maxBytes int64, headers map[string]string, opts RequestOptions) ([]byte, string, error) {
	result, err := FetchDetailed(ctx, rawURL, referer, maxBytes, headers, opts)
	if err != nil {
		return nil, "", err
	}
	return result.Body, result.ContentType, nil
}

// FetchDetailed is FetchWithOptions with the status and headers kept.
func FetchDetailed(ctx context.Context, rawURL, referer string, maxBytes int64, headers map[string]string, opts RequestOptions) (*FetchResult, error) {
	usesProxy := netproxy.UsesProxy(netproxy.ScopeSource, hostOf(rawURL))
	if err := checkPublicHost(rawURL, usesProxy); err != nil {
		return nil, err
	}
	cc := cookieContext(ctx)
	useCookies := cc.enabled && cc.sourceID != ""
	host := hostOf(rawURL)

	// makeClient wraps a transport with the shared timeout and the SSRF guard
	// on redirects. The transport is a parameter so a TLS-verification failure
	// can swap in an insecure clone for one retry without touching the shared,
	// cached transport used by every other source.
	makeClient := func(tr http.RoundTripper) *http.Client {
		return &http.Client{
			Timeout:   fetchTimeout,
			Transport: tr,
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				if len(via) >= maxRedirects {
					return fmt.Errorf("too many redirects")
				}
				return checkPublicHost(req.URL.String(), netproxy.UsesProxy(netproxy.ScopeSource, req.URL.Hostname()))
			},
		}
	}
	client := makeClient(netproxy.Transport(netproxy.ScopeSource))

	// doRequest builds a fresh request each attempt. A POST body is a
	// strings.Reader that cannot be replayed, so the retry must recreate it.
	// extraCookies are the in-memory cookies picked up from a 403 challenge —
	// they are presented on the retry even for sources that did not opt into
	// persistent cookie storage.
	doRequest := func(cl *http.Client, extraCookies []*http.Cookie) (*http.Response, error) {
		method := http.MethodGet
		var body io.Reader
		if strings.EqualFold(strings.TrimSpace(opts.Method), http.MethodPost) {
			method = http.MethodPost
			body = strings.NewReader(opts.Body)
		}
		req, err := http.NewRequestWithContext(ctx, method, rawURL, body)
		if err != nil {
			return nil, err
		}
		req.Header.Set("User-Agent", defaultUserAgent)
		if referer != "" {
			req.Header.Set("Referer", referer)
		}
		for name, value := range headers {
			if strings.TrimSpace(name) == "" {
				continue
			}
			req.Header.Set(name, value)
		}
		for name, value := range opts.Headers {
			if strings.TrimSpace(name) == "" {
				continue
			}
			req.Header.Set(name, value)
		}
		if method == http.MethodPost && req.Header.Get("Content-Type") == "" {
			req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		}
		// Attach cookies unless the rules set an explicit Cookie header.
		if req.Header.Get("Cookie") == "" {
			var merged []*http.Cookie
			if useCookies {
				// Persisted jar cookies are stored as a header string; parse them
				// back so challenge cookies can override individual names.
				for _, part := range strings.Split(cookieHeaderFor(cc.sourceID, host), ";") {
					if kv := strings.SplitN(strings.TrimSpace(part), "=", 2); len(kv) == 2 {
						merged = append(merged, &http.Cookie{Name: kv[0], Value: kv[1]})
					}
				}
			}
			merged = mergeCookies(merged, extraCookies)
			if len(merged) > 0 {
				req.Header.Set("Cookie", cookiePairs(merged))
			}
		}
		return cl.Do(req)
	}

	var (
		resp            *http.Response
		err             error
		extraCookies    []*http.Cookie
		transientTries  int
		certRetried     bool
		challengeDone   bool
	)
	for {
		resp, err = doRequest(client, extraCookies)
		if err != nil {
			if isCertVerifyError(err) && !certRetried {
				certRetried = true
				client = makeClient(insecureTLSClone(netproxy.Transport(netproxy.ScopeSource)))
				continue
			}
			if isTransientNetErr(err) && transientTries < transientRetryLimit {
				transientTries++
				if waitErr := sleepWithContext(ctx, retryBackoff(transientTries)); waitErr != nil {
					return nil, waitErr
				}
				continue
			}
			return nil, err
		}

		// Any response may hand down cookies. Opted-in sources persist them for
		// future requests; everyone else keeps them in memory for this call only.
		cookies := resp.Cookies()
		if useCookies && len(cookies) > 0 {
			storeSetCookies(cc.sourceID, host, cookies)
		}

		// 403 + Set-Cookie is a light rate-control challenge: present the cookie
		// and retry once. Now applies to all sources, in-memory; a genuine 403
		// without a cookie, or a second 403, is reported as-is (no loop).
		if resp.StatusCode == http.StatusForbidden && len(cookies) > 0 && !challengeDone {
			challengeDone = true
			extraCookies = mergeCookies(extraCookies, cookies)
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
			resp.Body.Close()
			continue
		}

		// Gateway/rate-limit hiccups clear on an immediate retry far more often
		// than a 404/403 ever will. Cap attempts so a down site fails fast.
		if isTransientStatus(resp.StatusCode) && transientTries < transientRetryLimit {
			transientTries++
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
			resp.Body.Close()
			if waitErr := sleepWithContext(ctx, retryBackoff(transientTries)); waitErr != nil {
				return nil, waitErr
			}
			continue
		}

		break
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > maxBytes {
		return nil, fmt.Errorf("response exceeds %d bytes", maxBytes)
	}
	// GBK/Big5 pages are converted here so every rule (and every extracted
	// chapter) works on UTF-8 text.
	contentType := resp.Header.Get("Content-Type")
	return &FetchResult{
		Body:        decodeBody(contentType, data),
		ContentType: contentType,
		Status:      resp.StatusCode,
		Header:      resp.Header,
	}, nil
}

// insecureTLSClone returns a clone of tr that skips certificate verification.
// Used only for a single retry after a genuine x509 verification failure, so
// normal sites keep full verification; only self-signed / expired-certificate
// sites fall back. The proxy and all other settings are preserved by Clone.
func insecureTLSClone(tr *http.Transport) *http.Transport {
	clone := tr.Clone()
	if clone.TLSClientConfig == nil {
		clone.TLSClientConfig = &tls.Config{}
	}
	clone.TLSClientConfig.InsecureSkipVerify = true
	return clone
}

// mergeCookies combines persisted jar cookies with challenge cookies, with the
// latter (newer) winning on name collisions. Name comparison is case-sensitive
// per RFC 6265; duplicates are resolved in favour of the last value.
func mergeCookies(base, extra []*http.Cookie) []*http.Cookie {
	merged := make([]*http.Cookie, 0, len(base)+len(extra))
	index := make(map[string]int, len(base)+len(extra))
	for _, c := range append(append([]*http.Cookie{}, base...), extra...) {
		if c == nil || c.Name == "" {
			continue
		}
		if i, ok := index[c.Name]; ok {
			merged[i] = c
			continue
		}
		index[c.Name] = len(merged)
		merged = append(merged, c)
	}
	return merged
}

// cookiePairs renders cookies into a Cookie request-header value.
func cookiePairs(cookies []*http.Cookie) string {
	parts := make([]string, 0, len(cookies))
	for _, c := range cookies {
		parts = append(parts, c.Name+"="+c.Value)
	}
	return strings.Join(parts, "; ")
}

// retryBackoff grows linearly with the attempt number (300ms, 600ms). Kept
// short so a transient hiccup does not visibly stall reading, but non-zero to
// give a briefly overloaded site room to recover.
func retryBackoff(attempt int) time.Duration {
	return time.Duration(attempt) * 300 * time.Millisecond
}

// sleepWithContext waits for d or aborts when ctx is cancelled.
func sleepWithContext(ctx context.Context, d time.Duration) error {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
