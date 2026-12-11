// Package netproxy 提供站点统一的出站代理 transport 缓存。
//
// 代理地址全局只有一份（站点配置的 metadataProxy），按「使用场景」各自开关：
// 刮削链路看 metadataProxyEnabled，在线书源看 sourceProxyEnabled；
// 直连名单（metadataProxyBypass）两个场景共用，所以国内书源可以只写进名单里。
//
// 每个场景缓存一个 transport：按「地址 + 名单 + 开关」做指纹，
// 配置变更时重建并关闭旧空闲连接，避免继续复用上一个代理的长连接。
package netproxy

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// 使用场景。场景只影响读哪个开关，不影响代理地址本身。
const (
	// ScopeMetadata 刮削链路：公开源搜索/详情、哔咔、禁漫、刮削封面下载。
	ScopeMetadata = "metadata"
	// ScopeSource 在线书源：搜索、目录、正文、发现页。
	ScopeSource = "source"
)

type cachedTransport struct {
	key       string
	transport *http.Transport
}

var (
	mu    sync.Mutex
	cache = make(map[string]*cachedTransport, 2)
)

// scopeConfig 返回该场景的代理地址与开关状态。
func scopeConfig(scope string) (string, bool) {
	addr := config.MetadataProxyAddress()
	if scope == ScopeSource {
		return addr, config.IsSourceProxyEnabled()
	}
	return addr, config.IsMetadataProxyEnabled()
}

// ProxyFunc 返回该场景的代理选择函数。
//
// 未配置代理、开关关闭或地址非法时回退 http.ProxyFromEnvironment，
// 因此既有的 HTTP_PROXY 环境变量用法继续有效；命中直连名单的主机返回 (nil, nil)。
//
// 返回值每被调用一次都会重新看一眼当前的「请求级临时覆盖」，
// 所以共享 transport 不必重建也能跟随临时代理（见 BeginSession）。
func ProxyFunc(scope string) func(*http.Request) (*url.URL, error) {
	addr, enabled := scopeConfig(scope)
	var fixedURL *url.URL
	if enabled && addr != "" {
		if parsed, err := url.Parse(addr); err == nil && parsed.Host != "" {
			fixedURL = parsed
		}
	}

	return func(req *http.Request) (*url.URL, error) {
		if req == nil || req.URL == nil {
			return nil, nil
		}
		// 临时覆盖优先于站点开关：面板上勾了「本次走代理」就该走，
		// 哪怕站点级代理是关闭状态。直连名单仍然生效（国内站点不必绕一圈）。
		if override := overrideURL(scope); override != nil {
			if config.ShouldBypassMetadataProxy(req.URL.Hostname()) {
				return nil, nil
			}
			return override, nil
		}
		// 直连名单必须先于「回退环境变量」判断：站点没配代理地址时，
		// 走的是 HTTP_PROXY 环境变量，此时名单仍应生效，否则国内站点
		// （哔咔 / 禁漫）会被错误地送进无法访问它们的代理。
		if config.ShouldBypassMetadataProxy(req.URL.Hostname()) {
			return nil, nil
		}
		if fixedURL == nil {
			return http.ProxyFromEnvironment(req)
		}
		return fixedURL, nil
	}
}

// UsesProxy 报告该主机在该场景下是否会经代理发出请求。
//
// 供需要提前判断链路的调用方使用（例如在线书源的 SSRF 校验：
// 走代理时 DNS 由代理解析，本地解析失败不应直接拒绝请求）。
func UsesProxy(scope, host string) bool {
	if host == "" {
		return false
	}
	addr, enabled := scopeConfig(scope)
	if !enabled || addr == "" {
		return false
	}
	if config.ShouldBypassMetadataProxy(host) {
		return false
	}
	return true
}

// Transport 返回该场景共享的 transport。
func Transport(scope string) *http.Transport {
	addr, enabled := scopeConfig(scope)
	key := strings.Join([]string{
		scope,
		addr,
		strings.Join(config.GetMetadataProxyBypass(), ","),
		fmt.Sprint(enabled),
	}, "|")

	mu.Lock()
	defer mu.Unlock()

	if cached, ok := cache[scope]; ok && cached.key == key {
		return cached.transport
	}

	// 以默认 transport 为基准克隆，保留超时、HTTP/2 等既有默认值，
	// 只替换代理选择逻辑与每主机空闲连接数（并发抓取时会明显受益）。
	base, ok := http.DefaultTransport.(*http.Transport)
	var transport *http.Transport
	if ok {
		transport = base.Clone()
	} else {
		transport = &http.Transport{}
	}
	transport.Proxy = ProxyFunc(scope)
	transport.MaxIdleConnsPerHost = 8

	if prev, ok := cache[scope]; ok && prev.transport != nil {
		// 配置变了，旧代理下的长连接不能继续复用。
		prev.transport.CloseIdleConnections()
	}
	cache[scope] = &cachedTransport{key: key, transport: transport}
	return transport
}

// ============================================================
// 请求级临时代理
//
// 场景：设置里的代理关着，但这一次搜索想试试代理能不能通。
// 语义是「只影响本次请求」，所以不进站点配置、不改开关、也不落盘。
//
// 实现要点：
//  1. 覆盖值放在 context 里，由调用方（例如刮削搜索 handler）传入；
//     SearchMetadata 开一个 Session 吸收它，其余调用点不传即是普通请求。
//  2. Session 用读写锁保证窗口独占：普通请求持读锁（彼此并行），
//     带覆盖的请求持写锁，避免临时覆盖影响正在进行的其它请求。
//  3. 覆盖值存在 atomic 指针里，ProxyFunc 每次调用时读取，
//     因此共享 transport 不需要重建，禁漫那种自建 transport 也自动跟上。
// ============================================================

type overrideKey struct{}

// WithSessionProxy 把「本次请求强制使用的代理地址」放进 context。
// 传空串或非法地址视作未设置，避免调用方手滑把直连当代理。
func WithSessionProxy(ctx context.Context, addr string) context.Context {
	if ctx == nil {
		return ctx
	}
	addr = strings.TrimSpace(addr)
	if addr == "" {
		return ctx
	}
	normalized, err := config.NormalizeMetadataProxyURL(addr)
	if err != nil {
		return ctx
	}
	return context.WithValue(ctx, overrideKey{}, normalized)
}

// SessionProxyAddr 读取 context 里的临时代理地址，没有则返回空串。
func SessionProxyAddr(ctx context.Context) string {
	if ctx == nil {
		return ""
	}
	addr, _ := ctx.Value(overrideKey{}).(string)
	return addr
}

type overrideRef struct {
	scope string
	url   *url.URL
}

var sessionOverride atomic.Pointer[overrideRef]

// sessionGuard 让临时窗口与实际请求互斥：
// 普通请求持读锁，带覆盖的请求持写锁，窗口期间不会有别的请求混进来。
var sessionGuard sync.RWMutex

// overrideURL 返回该场景当前生效的临时覆盖地址。
func overrideURL(scope string) *url.URL {
	ref := sessionOverride.Load()
	if ref == nil || ref.scope != scope {
		return nil
	}
	return ref.url
}

// Session 表示一次请求级代理窗口，用完必须 Close。
type Session struct {
	release func()
}

// Close 结束窗口，恢复该场景原来的代理行为。
func (s *Session) Close() {
	if s == nil || s.release == nil {
		return
	}
	release := s.release
	s.release = nil
	release()
}

// BeginSession 开启请求级窗口。override 非空时，本窗口内的请求强制走该代理，
// 无视场景开关；为空时只持读锁，保证不与覆盖窗口重叠。
//
// override 必须是已规范化、合法的代理地址（WithSessionProxy 已做校验）；
// 解析失败时退化为普通会话，不会把请求指向一个坏地址。
func BeginSession(scope, override string) *Session {
	override = strings.TrimSpace(override)
	if override == "" {
		sessionGuard.RLock()
		return &Session{release: sessionGuard.RUnlock}
	}

	parsed, err := url.Parse(override)
	if err != nil || parsed.Host == "" {
		sessionGuard.RLock()
		return &Session{release: sessionGuard.RUnlock}
	}

	sessionGuard.Lock()
	sessionOverride.Store(&overrideRef{scope: scope, url: parsed})
	return &Session{release: func() {
		sessionOverride.Store(nil)
		// 经临时代理建立的空闲长连接不能留到窗口结束之后继续用。
		Transport(scope).CloseIdleConnections()
		sessionGuard.Unlock()
	}}
}

// Client 构造该场景使用的 HTTP 客户端（共享 transport，连接可复用）。
func Client(scope string, timeout time.Duration) *http.Client {
	return &http.Client{
		Timeout:   timeout,
		Transport: Transport(scope),
	}
}

// ResetCache 清空缓存，供测试在改动配置后强制重建。
func ResetCache() {
	mu.Lock()
	defer mu.Unlock()
	for _, cached := range cache {
		if cached.transport != nil {
			cached.transport.CloseIdleConnections()
		}
	}
	cache = make(map[string]*cachedTransport, 2)
}
