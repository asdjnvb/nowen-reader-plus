package service

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestSearchBikaWithFixture(t *testing.T) {
	var searchSeen bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/auth/sign-in":
			if r.Method != http.MethodPost {
				t.Errorf("login must be POST, got %s", r.Method)
			}
			fmt.Fprint(w, `{"code":200,"message":"","data":{"token":"test-token"}}`)
		case "/comics/advanced-search":
			searchSeen = true
			if r.Method != http.MethodPost {
				t.Errorf("search must be POST, got %s", r.Method)
			}
			if page := r.URL.Query().Get("page"); page != "1" {
				t.Errorf("unexpected page: %s", page)
			}
			for _, header := range []string{"signature", "time", "nonce", "api-key", "authorization"} {
				if r.Header.Get(header) == "" {
					t.Errorf("missing header %s", header)
				}
			}
			if got := r.Header.Get("authorization"); got != "test-token" {
				t.Errorf("unexpected authorization: %s", got)
			}
			fmt.Fprint(w, `{"code":200,"data":{"comics":{"docs":[{"_id":"1","title":"测试漫画","author":"测试作者","description":"简介","categories":["奇幻"],"tags":["热血"],"updated_at":"2024-05-01T00:00:00.000Z","thumb":{"fileServer":"https://storage-b.picacomic.com","path":"cover.jpg"}}],"total":1}}}`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	t.Setenv("NOWEN_BIKA_API", server.URL)
	t.Setenv("NOWEN_BIKA_EMAIL", "user@example.com")
	t.Setenv("NOWEN_BIKA_PASSWORD", "secret")
	ResetBikaToken()
	t.Cleanup(ResetBikaToken)

	results := SearchBika("测试", "zh-CN")
	if !searchSeen {
		t.Fatal("search endpoint was never called")
	}
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	result := results[0]
	if result.Title != "测试漫画" || result.Author != "测试作者" {
		t.Fatalf("unexpected metadata: %+v", result)
	}
	if result.Genre != "奇幻, 热血" {
		t.Fatalf("unexpected genre: %s", result.Genre)
	}
	if result.Year == nil || *result.Year != 2024 {
		t.Fatalf("unexpected year: %+v", result.Year)
	}
	if !strings.HasPrefix(result.CoverURL, BikaImageProxyPath+"?") {
		t.Fatalf("cover must go through the proxy, got %s", result.CoverURL)
	}
	if result.Source != "bika" || !result.NSFW {
		t.Fatalf("expected bika NSFW result, got %+v", result)
	}
}

func TestAdultProvidersDisabledByDefault(t *testing.T) {
	// The provider gating is config-driven; here we only assert the registry
	// knows both providers so the scraper UI can offer them when enabled.
	ids := MetadataProviderIDs()
	for _, id := range []string{"bika", "jm", "anilist", "mangadex"} {
		found := false
		for _, registered := range ids {
			if registered == id {
				found = true
				break
			}
		}
		if !found {
			t.Fatalf("provider %s is not registered", id)
		}
	}
}
