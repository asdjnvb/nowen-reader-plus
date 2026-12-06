package service

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/netproxy"
)

// ============================================================
// 刮削出站代理
//
// 设计要点：
//  1. 代理的地址、直连名单与 transport 缓存统一在 internal/netproxy 里实现，
//     刮削（ScopeMetadata）与在线书源（ScopeSource）共用同一份地址，各自有开关；
//     翻译引擎与本地静态资源不受影响。
//  2. 未配置代理时保持原行为（http.ProxyFromEnvironment），
//     所以既有的 HTTP_PROXY 环境变量用法继续有效。
//  3. 代理地址支持 http / https / socks5 三种协议——Go 标准库原生支持
//     socks5 代理 URL，不需要额外依赖。
//  4. 每个场景共用一个按配置指纹缓存的 transport，保留连接复用；
//     配置变更时重建并关闭旧空闲连接，避免继续走上一个代理。
// ============================================================

// defaultProxyTestTarget 是连通性测试的默认目标。
// 选 generate_204 是因为它体积最小、语义无关，只要能拿到响应就说明链路通。
const defaultProxyTestTarget = "https://www.gstatic.com/generate_204"

// proxyTestUserAgent 让测试请求更像普通客户端，避免被目标站点按空 UA 拒绝。
const proxyTestUserAgent = "NowenReader/1.0 (metadata proxy test)"

// metadataProxyFunc 返回刮削链路的代理选择函数。
// 代理地址、直连名单与缓存都放在 netproxy 里，与在线书源共用同一份配置。
func metadataProxyFunc() func(*http.Request) (*url.URL, error) {
	return netproxy.ProxyFunc(netproxy.ScopeMetadata)
}

// metadataHTTPTransport 返回刮削专用共享 transport。
func metadataHTTPTransport() *http.Transport {
	return netproxy.Transport(netproxy.ScopeMetadata)
}

// metadataHTTPClient 构造刮削链路使用的 HTTP 客户端。
func metadataHTTPClient(timeout time.Duration) *http.Client {
	return &http.Client{
		Timeout:   timeout,
		Transport: metadataHTTPTransport(),
	}
}

// ============================================================
// 连通性测试
// ============================================================

// MetadataProxyTestResult 是代理连通性测试的结果。
type MetadataProxyTestResult struct {
	OK        bool   `json:"ok"`
	Proxy     string `json:"proxy"`     // 实际测试的代理地址（密码已掩码）
	Target    string `json:"target"`    // 测试目标
	Bypassed  bool   `json:"bypassed"`  // 目标命中直连名单
	Status    int    `json:"status"`    // 目标返回的状态码，0 表示没拿到响应
	LatencyMS int64  `json:"latencyMs"` // 从发请求到拿到响应头的耗时
	Note      string `json:"note"`      // 附加说明（链路通但状态码异常等）
	Error     string `json:"error"`     // 失败原因
}

// TestMetadataProxy 用给定代理访问一个轻量目标，验证链路是否可用。
// rawProxy 为空时使用站点配置；前端回传的掩码密码会先换回已保存的真实密码。
// 判定口径：能拿到响应即算连通（目标返回 4xx 也说明隧道是通的），
// 只有传输层失败与「代理要求认证」才算不通过。
func TestMetadataProxy(rawProxy, target string) MetadataProxyTestResult {
	rawProxy = strings.TrimSpace(rawProxy)
	if rawProxy == "" {
		rawProxy = config.MetadataProxyRaw()
	}
	rawProxy = config.MergeMetadataProxyPassword(rawProxy, config.MetadataProxyRaw())
	return testMetadataProxy(rawProxy, target, config.GetMetadataProxyBypass())
}

// testMetadataProxy 是 TestMetadataProxy 的实现，直连名单由调用方注入，
// 便于单测不依赖真实站点配置。rawProxy 为空表示直连测试。
func testMetadataProxy(rawProxy, target string, bypass []string) MetadataProxyTestResult {
	result := MetadataProxyTestResult{}

	rawProxy = strings.TrimSpace(rawProxy)

	// 地址为空表示「直连测试」：只验证本机能否直接访问目标，不涉及代理。
	direct := rawProxy == ""
	var proxyURL *url.URL
	if !direct {
		normalized, normalizeErr := config.NormalizeMetadataProxyURL(rawProxy)
		if normalizeErr != nil {
			result.Error = normalizeErr.Error()
			return result
		}
		result.Proxy = config.MaskMetadataProxyURL(normalized)
		parsed, parseErr := url.Parse(normalized)
		if parseErr != nil || parsed.Host == "" {
			result.Error = "代理地址不合法"
			return result
		}
		proxyURL = parsed
	}

	target = strings.TrimSpace(target)
	if target == "" {
		target = defaultProxyTestTarget
	}
	if !strings.Contains(target, "://") {
		target = "https://" + target
	}
	targetURL, err := url.Parse(target)
	if err != nil || targetURL.Host == "" {
		result.Target = target
		result.Error = "测试目标地址不合法"
		return result
	}
	if targetURL.Scheme != "http" && targetURL.Scheme != "https" {
		result.Target = target
		result.Error = "测试目标只支持 http / https"
		return result
	}
	result.Target = targetURL.String()

	transport := metadataBaseTransportForTest()
	switch {
	case direct:
		transport.Proxy = nil
		result.Note = "直连测试（未使用代理）"
	case proxyBypassMatchesHost(targetURL.Hostname(), bypass):
		// 目标在直连名单里，这次测试验证的是「直连通不通」。
		result.Bypassed = true
		transport.Proxy = nil
		result.Note = "目标命中直连名单，本次不走代理"
	default:
		transport.Proxy = http.ProxyURL(proxyURL)
	}

	client := &http.Client{Timeout: 12 * time.Second, Transport: transport}
	defer transport.CloseIdleConnections()

	start := time.Now()
	req, err := http.NewRequest(http.MethodGet, result.Target, nil)
	if err != nil {
		result.Error = "构造测试请求失败：" + err.Error()
		return result
	}
	req.Header.Set("User-Agent", proxyTestUserAgent)
	req.Header.Set("Accept", "*/*")

	resp, err := client.Do(req)
	result.LatencyMS = time.Since(start).Milliseconds()
	if err != nil {
		result.Error = describeProxyError(err)
		return result
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 8<<10))

	result.Status = resp.StatusCode
	switch {
	case resp.StatusCode == http.StatusProxyAuthRequired:
		result.Error = "代理要求认证（HTTP 407），请检查账号密码"
	case resp.StatusCode >= 500:
		// 目标自己出错不代表代理不通，如实告知但不判失败。
		result.OK = true
		result.Note = appendNote(result.Note, fmt.Sprintf("目标返回 HTTP %d，但链路已连通", resp.StatusCode))
	default:
		result.OK = true
	}
	return result
}

// appendNote 拼接附加说明，避免后来者覆盖掉原有提示。
func appendNote(existing, extra string) string {
	if existing == "" {
		return extra
	}
	return existing + "；" + extra
}

// proxyBypassMatchesHost 与 config.proxyBypassMatches 规则一致：
// 等于或「.后缀」结尾，确保 example.com 覆盖 a.example.com 但不误伤 notexample.com。
// 这里单独实现一份是为了让测试可以注入名单，不去读真实站点配置。
func proxyBypassMatchesHost(host string, suffixes []string) bool {
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" || len(suffixes) == 0 {
		return false
	}
	for _, suffix := range suffixes {
		suffix = strings.ToLower(strings.TrimSpace(suffix))
		if suffix == "" {
			continue
		}
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}

// metadataBaseTransportForTest 构造一次性 transport（测试用的是未保存的配置，
// 不能污染共享实例）。
func metadataBaseTransportForTest() *http.Transport {
	base, ok := http.DefaultTransport.(*http.Transport)
	if !ok {
		return &http.Transport{}
	}
	transport := base.Clone()
	transport.Proxy = nil
	return transport
}

// describeProxyError 把常见网络错误翻译成能指导操作的中文说明。
func describeProxyError(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	lowered := strings.ToLower(msg)

	switch {
	case strings.Contains(lowered, "proxyconnect") || strings.Contains(lowered, "proxy_connect"):
		if strings.Contains(lowered, "refused") {
			return "连不上代理服务器：端口被拒绝，检查地址与端口是否正确、代理软件是否已启动"
		}
		return "连不上代理服务器：" + msg
	case strings.Contains(lowered, "socks") && (strings.Contains(lowered, "connect") || strings.Contains(lowered, "handshake")):
		return "SOCKS5 握手失败：检查代理地址、端口与认证信息，确认它是 SOCKS5 而不是 HTTP 代理"
	case strings.Contains(lowered, "407"):
		return "代理要求认证（HTTP 407），请检查账号密码"
	case strings.Contains(lowered, "certificate") || strings.Contains(lowered, "x509"):
		return "证书校验失败：" + msg + "（可能被中间人拦截，或代理做了 HTTPS 解密）"
	case strings.Contains(lowered, "timeout") || strings.Contains(lowered, "deadline exceeded"):
		return "连接超时：代理可达但没有在 12 秒内完成转发"
	case strings.Contains(lowered, "no such host") || strings.Contains(lowered, "dns"):
		return "域名解析失败：" + msg
	case strings.Contains(lowered, "connection refused"):
		return "连接被拒绝：" + msg
	case strings.Contains(lowered, "network is unreachable") || strings.Contains(lowered, "no route to host"):
		return "网络不可达：请检查本机网络或代理所在网络"
	case strings.Contains(lowered, "eof"):
		return "连接被对端关闭（EOF）：代理可能不在该端口监听，或协议不匹配"
	}
	if ne, ok := err.(net.Error); ok && ne.Timeout() {
		return "连接超时：代理可达但没有在 12 秒内完成转发"
	}
	return msg
}
