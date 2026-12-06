package config

import "testing"

// 在线书源代理开关：默认开启，显式关闭后只影响书源，不影响刮削。
func TestSourceProxyEnabledDefaultsAndOverride(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())

	// 未显式配置时视为开启。
	if err := SaveSiteConfig(&SiteConfig{MetadataProxy: "http://127.0.0.1:7890"}); err != nil {
		t.Fatalf("save site config failed: %v", err)
	}
	if !IsSourceProxyEnabled() {
		t.Fatal("未配置时应默认开启在线书源代理")
	}

	off := false
	if err := SaveSiteConfig(&SiteConfig{MetadataProxy: "http://127.0.0.1:7890", SourceProxyEnabled: &off}); err != nil {
		t.Fatalf("save site config failed: %v", err)
	}
	if IsSourceProxyEnabled() {
		t.Fatal("显式关闭后应不再使用代理")
	}
	// 刮削开关不受影响，地址也仍然可读。
	if !IsMetadataProxyEnabled() {
		t.Fatal("关闭书源代理不应影响刮削开关")
	}
	if got := MetadataProxyAddress(); got != "http://127.0.0.1:7890" {
		t.Fatalf("MetadataProxyAddress 应返回规范化地址，得到 %q", got)
	}
}

// 刮削总开关关闭时，地址仍应可取（书源可能仍要使用），但刮削侧不再生效。
func TestMetadataProxyAddressIgnoresSwitch(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())

	off := false
	if err := SaveSiteConfig(&SiteConfig{MetadataProxy: "socks5://127.0.0.1:1080", MetadataProxyEnabled: &off}); err != nil {
		t.Fatalf("save site config failed: %v", err)
	}
	if got := MetadataProxyAddress(); got != "socks5://127.0.0.1:1080" {
		t.Fatalf("地址不应受开关影响，得到 %q", got)
	}
	if got := GetMetadataProxy(); got != "" {
		t.Fatalf("刮削侧关闭时应返回空串，得到 %q", got)
	}
}
