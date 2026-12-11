package source

import (
	"context"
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

const (
	DefaultMaxPageBytes  = 8 << 20
	DefaultMaxImageBytes = 16 << 20
	fetchTimeout         = 15 * time.Second
	maxRedirects         = 5
)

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
	// Timeout overrides fetchTimeout for slow origins (some image CDNs need to
	// pull from their back origin on a cold miss). Zero keeps the default.
	Timeout time.Duration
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
	timeout := fetchTimeout
	if opts.Timeout > 0 {
		timeout = opts.Timeout
	}
	client := &http.Client{
		Timeout:   timeout,
		Transport: netproxy.Transport(netproxy.ScopeSource),
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= maxRedirects {
				return fmt.Errorf("too many redirects")
			}
			return checkPublicHost(req.URL.String(), netproxy.UsesProxy(netproxy.ScopeSource, req.URL.Hostname()))
		},
	}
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
	req.Header.Set("User-Agent", "NowenReader/1.0 (+source adapter)")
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
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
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
