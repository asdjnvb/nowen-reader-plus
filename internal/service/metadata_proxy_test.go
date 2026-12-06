package service

import (
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

// 直连测试：目标可达时应判定连通，并如实回报状态码与耗时。
func TestMetadataProxyDirectMode(t *testing.T) {
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()

	result := testMetadataProxy("", target.URL, nil)
	if !result.OK {
		t.Fatalf("直连应成功，实际失败: %+v", result)
	}
	if result.Status != http.StatusNoContent {
		t.Fatalf("状态码不符: %d", result.Status)
	}
	if result.Bypassed {
		t.Fatal("直连模式不应标记为绕过")
	}
	if !strings.Contains(result.Note, "直连") {
		t.Fatalf("直连提示缺失: %q", result.Note)
	}
}

// 走代理：请求必须真的落在代理服务器上（而不是直连目标），且结果判定为连通。
func TestMetadataProxyViaProxyServer(t *testing.T) {
	var proxyHits int32
	var seenURL atomic.Value
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&proxyHits, 1)
		seenURL.Store(r.RequestURI)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer proxy.Close()

	// 目标写成不可解析的域名：如果请求没走代理，就会解析失败。
	result := testMetadataProxy(proxy.URL, "http://metadata-proxy-test.invalid/health", nil)
	if !result.OK {
		t.Fatalf("经代理应成功，实际失败: %+v", result)
	}
	if got := atomic.LoadInt32(&proxyHits); got != 1 {
		t.Fatalf("代理收到请求数不符: %d", got)
	}
	if uri, _ := seenURL.Load().(string); !strings.Contains(uri, "metadata-proxy-test.invalid") {
		t.Fatalf("代理收到的请求地址不符: %q", uri)
	}
	if result.Bypassed {
		t.Fatal("普通代理模式不应标记为绕过")
	}
}

// 命中直连名单：不走代理，直接访问目标。
func TestMetadataProxyBypassList(t *testing.T) {
	var proxyHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&proxyHits, 1)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer proxy.Close()

	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()

	result := testMetadataProxy(proxy.URL, target.URL, []string{"127.0.0.1"})
	if !result.OK {
		t.Fatalf("直连应成功: %+v", result)
	}
	if !result.Bypassed {
		t.Fatal("命中直连名单却未标记 bypassed")
	}
	if hits := atomic.LoadInt32(&proxyHits); hits != 0 {
		t.Fatalf("绕过名单生效后代理不应被访问，实际 %d 次", hits)
	}
}

// 代理不可达：必须判定失败并给出可操作的说明，而不是空错误。
func TestMetadataProxyUnreachableProxy(t *testing.T) {
	// 先占一个端口再关掉，拿一个确定无人监听的地址。
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("准备空闲端口失败: %v", err)
	}
	deadAddr := listener.Addr().String()
	listener.Close()

	result := testMetadataProxy("http://"+deadAddr, "https://example.com", nil)
	if result.OK {
		t.Fatalf("代理不可达却判定成功: %+v", result)
	}
	if result.Error == "" {
		t.Fatal("失败时必须给出原因")
	}
	if !strings.Contains(result.Error, "代理") && !strings.Contains(result.Error, "拒绝") && !strings.Contains(result.Error, "超时") {
		t.Fatalf("错误说明不够具体: %q", result.Error)
	}
	if result.Proxy != "http://"+deadAddr {
		t.Fatalf("回显的代理地址不符: %q", result.Proxy)
	}
}

// 代理地址非法：直接报格式错误，不去发请求。
func TestMetadataProxyInvalidAddress(t *testing.T) {
	result := testMetadataProxy("socks4://1.2.3.4:1080", "https://example.com", nil)
	if result.OK {
		t.Fatal("非法协议不应判定成功")
	}
	if !strings.Contains(result.Error, "socks4") {
		t.Fatalf("错误说明应指出不支持的协议: %q", result.Error)
	}
}

// 代理密码回显必须是掩码，不能把明文带出去。
func TestMetadataProxyMaskedInResult(t *testing.T) {
	result := testMetadataProxy("http://user:s3cret@127.0.0.1:1", "https://example.com", nil)
	if strings.Contains(result.Proxy, "s3cret") {
		t.Fatalf("结果里泄露了代理密码: %q", result.Proxy)
	}
	if !strings.Contains(result.Proxy, ":***@") {
		t.Fatalf("密码应显示为掩码: %q", result.Proxy)
	}
}

// 目标返回 4xx 仍算链路连通；返回 407 才算代理认证失败。
func TestMetadataProxyStatusJudgement(t *testing.T) {
	notFound := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNotFound)
	}))
	defer notFound.Close()
	if result := testMetadataProxy("", notFound.URL, nil); !result.OK {
		t.Fatalf("目标 404 应视为链路连通: %+v", result)
	}

	authRequired := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusProxyAuthRequired)
	}))
	defer authRequired.Close()
	result := testMetadataProxy(authRequired.URL, "http://example.invalid/", nil)
	if result.OK {
		t.Fatalf("407 应判定失败: %+v", result)
	}
	if !strings.Contains(result.Error, "认证") {
		t.Fatalf("应提示认证问题: %q", result.Error)
	}
}

func TestDescribeProxyError(t *testing.T) {
	cases := []struct{ msg, want string }{
		{"proxyconnect tcp: dial tcp 127.0.0.1:7890: connect: connection refused", "端口被拒绝"},
		{"socks connect tcp: handshake failed: EOF", "SOCKS5"},
		{"net/http: TLS handshake timeout", "超时"},
		{"x509: certificate signed by unknown authority", "证书"},
	}
	for _, tc := range cases {
		got := describeProxyError(&fakeNetError{tc.msg})
		if !strings.Contains(got, tc.want) {
			t.Fatalf("msg=%q got=%q 期望包含 %q", tc.msg, got, tc.want)
		}
	}
	if describeProxyError(nil) != "" {
		t.Fatal("nil 错误应返回空串")
	}
}

type fakeNetError struct{ msg string }

func (e *fakeNetError) Error() string   { return e.msg }
func (e *fakeNetError) Timeout() bool   { return false }
func (e *fakeNetError) Temporary() bool { return false }
