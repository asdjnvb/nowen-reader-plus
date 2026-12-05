package service

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
	"time"
)

func TestBikaSignatureShape(t *testing.T) {
	sig := bikaSignature("comics/advanced-search?page=1", "1700000000", "POST")
	if len(sig) != 64 {
		t.Fatalf("signature must be 64 hex chars, got %d (%s)", len(sig), sig)
	}
	if !regexp.MustCompile(`^[0-9a-f]{64}$`).MatchString(sig) {
		t.Fatalf("signature must be lowercase hex: %s", sig)
	}
	// 同一输入必须稳定，签名参与请求校验。
	if again := bikaSignature("comics/advanced-search?page=1", "1700000000", "POST"); again != sig {
		t.Fatalf("signature is not deterministic: %s vs %s", sig, again)
	}
	// 方法或路径不同必须得到不同签名。
	if other := bikaSignature("comics/advanced-search?page=2", "1700000000", "POST"); other == sig {
		t.Fatal("signature must depend on the path")
	}
	if other := bikaSignature("comics/advanced-search?page=1", "1700000000", "GET"); other == sig {
		t.Fatal("signature must depend on the method")
	}
}

func TestBikaHeadersCarrySignedFields(t *testing.T) {
	headers := bikaHeaders("auth/sign-in", "POST", "")
	if headers["signature"] == "" || headers["time"] == "" || headers["nonce"] == "" {
		t.Fatalf("missing signature fields: %+v", headers)
	}
	if headers["api-key"] != bikaAPIKey {
		t.Fatalf("unexpected api-key: %s", headers["api-key"])
	}
	if _, ok := headers["authorization"]; ok {
		t.Fatal("login request must not carry authorization")
	}

	withToken := bikaHeaders("comics/advanced-search?page=1", "POST", "abc")
	if withToken["authorization"] != "abc" {
		t.Fatalf("unexpected authorization: %s", withToken["authorization"])
	}
}

func TestBikaDirectImageURL(t *testing.T) {
	cases := []struct {
		name       string
		fileServer string
		path       string
		want       string
	}{
		{"补 static 前缀", "https://storage-b.picacomic.com", "cover.jpg", "https://storage-b.picacomic.com/static/cover.jpg"},
		{"已含 static", "https://static.picacomic.com", "cover.jpg", "https://static.picacomic.com/cover.jpg"},
		{"去掉多余斜杠", "https://storage-b.picacomic.com/", "/cover.jpg", "https://storage-b.picacomic.com/static/cover.jpg"},
		{"参数缺失", "", "cover.jpg", ""},
	}
	for _, tc := range cases {
		if got := BikaDirectImageURL(tc.fileServer, tc.path); got != tc.want {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestBikaCoverProxyURL(t *testing.T) {
	proxy := BikaCoverProxyURL("https://storage-b.picacomic.com", "cover.jpg")
	if !strings.HasPrefix(proxy, BikaImageProxyPath+"?") {
		t.Fatalf("unexpected proxy url: %s", proxy)
	}
	if !strings.Contains(proxy, "fs=") || !strings.Contains(proxy, "p=cover.jpg") {
		t.Fatalf("proxy url must carry fs and p: %s", proxy)
	}
	if BikaCoverProxyURL("", "cover.jpg") != "" || BikaCoverProxyURL("https://x", "") != "" {
		t.Fatal("incomplete image params must yield an empty url")
	}
}

func TestBikaFetchImageFallsBackToOrigin(t *testing.T) {
	var relayHits, originHits int
	relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		relayHits++
		http.Error(w, "blocked", http.StatusBadGateway)
	}))
	defer relay.Close()
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		originHits++
		w.Header().Set("Content-Type", "image/jpeg")
		fmt.Fprint(w, "binary-image")
	}))
	defer origin.Close()

	token := "test-token"
	bikaTokenMu.Lock()
	bikaToken = token
	bikaTokenAt = time.Now()
	bikaTokenMu.Unlock()
	t.Cleanup(ResetBikaToken)

	// 直接验证线路回退：relay 失败后应命中 origin。
	data, contentType, err := fetchImageFromCandidates([]string{relay.URL + "/cover.jpg", origin.URL + "/cover.jpg"}, token)
	if err != nil {
		t.Fatalf("fetch failed: %v", err)
	}
	if string(data) != "binary-image" || contentType != "image/jpeg" {
		t.Fatalf("unexpected image: %q %s", data, contentType)
	}
	if relayHits != 1 || originHits != 1 {
		t.Fatalf("expected one attempt per host, got relay=%d origin=%d", relayHits, originHits)
	}
}

func TestBikaSearchRejectsMissingCredentials(t *testing.T) {
	t.Setenv("NOWEN_BIKA_API", "https://example.invalid")
	t.Setenv("NOWEN_BIKA_EMAIL", "")
	t.Setenv("NOWEN_BIKA_PASSWORD", "")
	ResetBikaToken()
	t.Cleanup(ResetBikaToken)

	if results := SearchBika("测试", "zh-CN"); len(results) != 0 {
		t.Fatalf("search without credentials must return nothing, got %d", len(results))
	}
}

func TestBikaTokenReuseAndReset(t *testing.T) {
	var logins int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/auth/sign-in" {
			logins++
			fmt.Fprint(w, `{"code":200,"data":{"token":"tok"}}`)
			return
		}
		fmt.Fprint(w, `{"code":200,"data":{"comics":{"docs":[],"total":0}}}`)
	}))
	defer server.Close()

	t.Setenv("NOWEN_BIKA_API", server.URL)
	t.Setenv("NOWEN_BIKA_EMAIL", "user@example.com")
	t.Setenv("NOWEN_BIKA_PASSWORD", "secret")
	ResetBikaToken()
	t.Cleanup(ResetBikaToken)

	SearchBika("a", "zh-CN")
	SearchBika("b", "zh-CN")
	if logins != 1 {
		t.Fatalf("token must be cached between searches, logins=%d", logins)
	}

	ResetBikaToken()
	SearchBika("c", "zh-CN")
	if logins != 2 {
		t.Fatalf("reset must force a fresh login, logins=%d", logins)
	}
}

func TestBikaSearchParsesEnvelope(t *testing.T) {
	// 官方返回 code/message/data 包裹，解析必须走 data.comics.docs。
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/auth/sign-in" {
			fmt.Fprint(w, `{"code":200,"data":{"token":"tok"}}`)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"code":    200,
			"message": "",
			"data": map[string]interface{}{
				"comics": map[string]interface{}{
					"docs": []map[string]interface{}{
						{"_id": "x", "title": "标题", "author": "", "categories": []string{}, "tags": []string{"独占"}, "thumb": map[string]string{"fileServer": "", "path": ""}},
					},
					"total": 1,
				},
			},
		})
	}))
	defer server.Close()

	t.Setenv("NOWEN_BIKA_API", server.URL)
	t.Setenv("NOWEN_BIKA_EMAIL", "user@example.com")
	t.Setenv("NOWEN_BIKA_PASSWORD", "secret")
	ResetBikaToken()
	t.Cleanup(ResetBikaToken)

	results := SearchBika("标题", "zh-CN")
	if len(results) != 1 || results[0].Title != "标题" || results[0].Genre != "独占" {
		t.Fatalf("unexpected results: %+v", results)
	}
	if results[0].CoverURL != "" {
		t.Fatalf("missing thumb must not produce a cover url: %s", results[0].CoverURL)
	}
}
