package netproxy

import (
	"context"
	"net/http"
	"net/url"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// proxyFor 用给定的选择函数算一次请求会走哪个代理，nil 表示直连。
func proxyFor(t *testing.T, fn func(*http.Request) (*url.URL, error), rawURL string) *url.URL {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		t.Fatalf("new request failed: %v", err)
	}
	got, err := fn(req)
	if err != nil {
		t.Fatalf("proxy func returned error: %v", err)
	}
	return got
}

// assertNotProxyHost 断言这次请求没有走 host 这个代理。
//
// 之所以不直接断言「一定直连」：http.ProxyFromEnvironment 在进程内缓存了
// 第一次读到的环境变量，跑单测时本机若配置了 HTTP_PROXY 就会被带进来。
// 这里的关注点是「有没有走本次会话申请的代理」，与直连判定无关。
func assertNotProxyHost(t *testing.T, got *url.URL, host string) {
	t.Helper()
	if got != nil && got.Host == host {
		t.Fatalf("不应走临时代理 %s，得到 %v", host, got)
	}
}

// 站点代理关着，但本次会话申请了临时代理 → 走代理想。
// 关键点：选择函数在会话开始之前就构造好了，也要能跟上（共享 transport 不重建）。
func TestBeginSessionOverridesDisabledScopeSwitch(t *testing.T) {
	off := false
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &off,
	})

	fn := ProxyFunc(ScopeMetadata)
	assertNotProxyHost(t, proxyFor(t, fn, "https://api.example.com"), "127.0.0.1:1080")

	session := BeginSession(ScopeMetadata, "socks5://127.0.0.1:1080")
	if got := proxyFor(t, fn, "https://api.example.com"); got == nil || got.String() != "socks5://127.0.0.1:1080" {
		t.Fatalf("临时覆盖未生效，得到 %v", got)
	}

	session.Close()
	assertNotProxyHost(t, proxyFor(t, fn, "https://api.example.com"), "127.0.0.1:1080")

	// 重复 Close 不应 panic，也不应误放别的会话的锁。
	session.Close()
}

// 临时覆盖只作用于申请它的场景，在线书源不该被带着走。
func TestBeginSessionIsScoped(t *testing.T) {
	off := false
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &off,
		SourceProxyEnabled:   &off,
	})

	metadataFn := ProxyFunc(ScopeMetadata)
	sourceFn := ProxyFunc(ScopeSource)

	session := BeginSession(ScopeMetadata, "http://127.0.0.1:1081")
	defer session.Close()

	if got := proxyFor(t, metadataFn, "https://api.example.com"); got == nil || got.Host != "127.0.0.1:1081" {
		t.Fatalf("刮削场景应走临时代理，得到 %v", got)
	}
	assertNotProxyHost(t, proxyFor(t, sourceFn, "https://book.example.com"), "127.0.0.1:1081")
}

// 直连名单在临时窗口里也要生效：国内站点没必要为了「临时走代理」多绕一圈。
func TestBeginSessionRespectsBypassList(t *testing.T) {
	off := false
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &off,
		MetadataProxyBypass:  "example.cn",
	})

	session := BeginSession(ScopeMetadata, "http://127.0.0.1:1082")
	defer session.Close()
	fn := ProxyFunc(ScopeMetadata)

	assertNotProxyHost(t, proxyFor(t, fn, "https://m.example.cn/x"), "127.0.0.1:1082")
	if got := proxyFor(t, fn, "https://api.example.com"); got == nil || got.Host != "127.0.0.1:1082" {
		t.Fatalf("名单之外的站点应走临时代理，得到 %v", got)
	}
}

// context 里的临时代理地址要先规范化，非法地址不能塞进来。
func TestWithSessionProxyNormalizes(t *testing.T) {
	ctx := WithSessionProxy(context.Background(), "  127.0.0.1:1080 ")
	if got := SessionProxyAddr(ctx); got != "http://127.0.0.1:1080" {
		t.Fatalf("应补全协议头，得到 %q", got)
	}

	// socks4 不在支持范围内，WithSessionProxy 必须拒绝而不是原样塞进去。
	if got := SessionProxyAddr(WithSessionProxy(context.Background(), "socks4://127.0.0.1:1080")); got != "" {
		t.Fatalf("非法协议不应写入 context，得到 %q", got)
	}
	if got := SessionProxyAddr(WithSessionProxy(context.Background(), "  ")); got != "" {
		t.Fatalf("空地址不应写入 context，得到 %q", got)
	}
	if got := SessionProxyAddr(context.Background()); got != "" {
		t.Fatalf("普通 context 应返回空串，得到 %q", got)
	}
}

// 没有覆盖值的会话等价于普通请求，行为不受影响。
func TestBeginSessionWithoutOverrideKeepsBehavior(t *testing.T) {
	on := true
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &on,
	})

	session := BeginSession(ScopeMetadata, "")
	defer session.Close()

	if got := proxyFor(t, ProxyFunc(ScopeMetadata), "https://api.example.com"); got == nil || got.Host != "127.0.0.1:7890" {
		t.Fatalf("无覆盖时应按站点配置走代理，得到 %v", got)
	}
}
