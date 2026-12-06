package config

import "testing"

func TestNormalizeMetadataProxyURL(t *testing.T) {
	cases := []struct {
		name    string
		raw     string
		want    string
		wantErr bool
	}{
		{name: "省略协议默认 http", raw: "127.0.0.1:7890", want: "http://127.0.0.1:7890"},
		{name: "http 原样通过", raw: "http://127.0.0.1:7890", want: "http://127.0.0.1:7890"},
		{name: "https 支持", raw: "https://proxy.example.com:8443", want: "https://proxy.example.com:8443"},
		{name: "socks5 支持", raw: "socks5://127.0.0.1:1080", want: "socks5://127.0.0.1:1080"},
		{name: "socks5h 支持", raw: "SOCKS5H://127.0.0.1:1080", want: "socks5h://127.0.0.1:1080"},
		{name: "带账号密码", raw: "http://user:pass@10.0.0.2:8080", want: "http://user:pass@10.0.0.2:8080"},
		{name: "丢弃路径与查询", raw: "http://127.0.0.1:7890/some/path?x=1", want: "http://127.0.0.1:7890"},
		{name: "空地址报错", raw: "   ", wantErr: true},
		{name: "不支持 socks4", raw: "socks4://127.0.0.1:1080", wantErr: true},
		{name: "缺主机报错", raw: "http://", wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := NormalizeMetadataProxyURL(tc.raw)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("期望报错，实际得到 %q", got)
				}
				return
			}
			if err != nil {
				t.Fatalf("意外报错: %v", err)
			}
			if got != tc.want {
				t.Fatalf("规范化结果不符\n got=%q\nwant=%q", got, tc.want)
			}
		})
	}
}

func TestMaskAndMergeProxyPassword(t *testing.T) {
	raw := "http://user:s3cret@10.0.0.2:8080"
	masked := MaskMetadataProxyURL(raw)
	if masked != "http://user:***@10.0.0.2:8080" {
		t.Fatalf("掩码结果不符: %s", masked)
	}
	if !ProxyURLHasPassword(raw) {
		t.Fatal("应识别出已配置密码")
	}
	if ProxyURLHasPassword(masked) {
		t.Fatal("掩码占位符不应被当成真实密码")
	}
	// 前端把掩码原样回传时，必须换回真实密码，否则密码会被 *** 覆盖。
	merged := MergeMetadataProxyPassword(masked, raw)
	if merged != raw {
		t.Fatalf("合并密码结果不符: %s", merged)
	}
	// 用户改成新密码时不能被旧值覆盖。
	updated := MergeMetadataProxyPassword("http://user:newpass@10.0.0.2:8080", raw)
	if updated != "http://user:newpass@10.0.0.2:8080" {
		t.Fatalf("新密码不应被覆盖: %s", updated)
	}
	// 无密码地址不受影响。
	if got := MaskMetadataProxyURL("http://127.0.0.1:7890"); got != "http://127.0.0.1:7890" {
		t.Fatalf("无密码地址不应被改动: %s", got)
	}
}

func TestParseMetadataProxyBypass(t *testing.T) {
	got := parseMetadataProxyBypass("picacomic.com, *.bilibili.com；127.0.0.1 https://cdn.example.com/path\npicacomic.com")
	want := []string{"picacomic.com", "bilibili.com", "127.0.0.1", "cdn.example.com"}
	if len(got) != len(want) {
		t.Fatalf("条目数不符: %v", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("第 %d 项不符: got=%v want=%v", i, got, want)
		}
	}
	if empty := parseMetadataProxyBypass("   "); empty != nil {
		t.Fatalf("空串应返回 nil，实际 %v", empty)
	}
}

func TestProxyBypassMatches(t *testing.T) {
	suffixes := []string{"example.com", "127.0.0.1"}
	cases := map[string]bool{
		"example.com":     true,
		"a.example.com":   true,
		"a.b.example.com": true,
		"notexample.com":  false,
		"example.com.cn":  false,
		"127.0.0.1:8080":  true,
		"other.com":       false,
		"":                false,
	}
	for host, want := range cases {
		if got := proxyBypassMatches(host, suffixes); got != want {
			t.Fatalf("host=%q got=%v want=%v", host, got, want)
		}
	}
	if proxyBypassMatches("example.com", nil) {
		t.Fatal("空名单不应命中任何主机")
	}
}
