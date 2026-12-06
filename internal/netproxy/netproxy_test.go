package netproxy

import (
	"net/http"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

func setupSiteConfig(t *testing.T, cfg *config.SiteConfig) {
	t.Helper()
	t.Setenv("DATA_DIR", t.TempDir())
	if err := config.SaveSiteConfig(cfg); err != nil {
		t.Fatalf("save site config failed: %v", err)
	}
	ResetCache()
}

// 两个场景各自读自己的开关：书源关掉后刮削仍走代理，反之亦然。
func TestUsesProxyRespectsScopeSwitch(t *testing.T) {
	on, off := true, false
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &on,
		SourceProxyEnabled:   &off,
	})

	if UsesProxy(ScopeSource, "example.com") {
		t.Fatal("书源开关关闭时不应走代理")
	}
	if !UsesProxy(ScopeMetadata, "example.com") {
		t.Fatal("刮削开关开启时应走代理")
	}

	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		MetadataProxyEnabled: &off,
		SourceProxyEnabled:   &on,
	})

	if !UsesProxy(ScopeSource, "example.com") {
		t.Fatal("书源开关开启时应走代理")
	}
	if UsesProxy(ScopeMetadata, "example.com") {
		t.Fatal("刮削开关关闭时不应走代理")
	}
}

// 直连名单两个场景共用，命中时返回 false。
func TestUsesProxyHonoursBypassList(t *testing.T) {
	on := true
	setupSiteConfig(t, &config.SiteConfig{
		MetadataProxy:        "http://127.0.0.1:7890",
		SourceProxyEnabled:   &on,
		MetadataProxyBypass:  "picacomic.com,  bilibili.com",
		MetadataProxyEnabled: &on,
	})

	if UsesProxy(ScopeSource, "picacomic.com") {
		t.Fatal("整域命中名单应直连")
	}
	if UsesProxy(ScopeSource, "api.picacomic.com") {
		t.Fatal("子域命中名单应直连")
	}
	if !UsesProxy(ScopeSource, "notpicacomic.com") {
		t.Fatal("相似但不匹配的域名不应被误伤")
	}
	if !UsesProxy(ScopeSource, "example.com") {
		t.Fatal("未命中名单应走代理")
	}
}

// 同一配置下多次取 transport 必须是同一个实例（连接复用）；
// 改了地址后必须换新实例，且旧实例要关闭空闲连接。
func TestTransportCacheRebuildsOnConfigChange(t *testing.T) {
	on := true
	setupSiteConfig(t, &config.SiteConfig{MetadataProxy: "http://127.0.0.1:7890", MetadataProxyEnabled: &on})
	first := Transport(ScopeMetadata)
	if again := Transport(ScopeMetadata); again != first {
		t.Fatal("相同配置应复用同一个 transport")
	}

	setupSiteConfig(t, &config.SiteConfig{MetadataProxy: "socks5://127.0.0.1:1080", MetadataProxyEnabled: &on})
	second := Transport(ScopeMetadata)
	if second == first {
		t.Fatal("代理地址变更后应重建 transport")
	}
	if second.Proxy == nil {
		t.Fatal("重建后的 transport 应带上代理选择函数")
	}

	// 两个场景互不干扰：书源场景的缓存不受刮削场景重建影响。
	if Transport(ScopeSource) == first {
		t.Fatal("不同场景应各自持有 transport")
	}
}

// 未配置代理时应回退到环境变量选择函数，而不是返回 nil 或固定代理。
func TestProxyFuncFallsBackToEnvironmentWhenUnset(t *testing.T) {
	setupSiteConfig(t, &config.SiteConfig{})

	proxyFn := ProxyFunc(ScopeSource)
	if proxyFn == nil {
		t.Fatal("未配置代理时应回退到 http.ProxyFromEnvironment，而不是 nil")
	}
	req, err := http.NewRequest(http.MethodGet, "https://example.com", nil)
	if err != nil {
		t.Fatalf("new request failed: %v", err)
	}
	// 这里不断言具体结果：环境变量代理在标准库里是进程级缓存，
	// 断言具体值会让测试依赖执行顺序。只要求可调用且不报错。
	if _, err := proxyFn(req); err != nil {
		t.Fatalf("回退函数不应报错: %v", err)
	}
}
