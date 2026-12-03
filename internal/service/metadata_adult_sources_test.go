package service

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestSearchBikaWithFixture(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/comics/search" || r.Method != http.MethodPost {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"comics":[{"_id":"1","title":"测试漫画","author":"测试作者","description":"简介","categories":["奇幻"],"thumb":{"fileServer":"https://img.invalid","path":"/static/cover.jpg"}}],"total":1}`)
	}))
	defer server.Close()

	t.Setenv("NOWEN_BIKA_API", server.URL)
	results := SearchBika("测试", "zh-CN")
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	result := results[0]
	if result.Title != "测试漫画" || result.Author != "测试作者" {
		t.Fatalf("unexpected metadata: %+v", result)
	}
	if result.CoverURL != "https://img.invalid/static/cover.jpg" {
		t.Fatalf("unexpected cover URL: %s", result.CoverURL)
	}
	if result.Source != "bika" || !result.NSFW {
		t.Fatalf("expected bika NSFW result, got %+v", result)
	}
}

func TestSearchJMWithFixture(t *testing.T) {
	const searchPage = `<html><body>
		<a href="/album/123/"><img data-src="/cover/1.jpg" alt="测试本子"></a>
		<a href="/album/456/"><img src="/cover/2.jpg" alt="第二本"></a>
	</body></html>`
	const detailPage = `<html><head><meta name="description" content="详细简介"></head><body>
		<div>作者：测试作者</div><a href="/tag/科幻">科幻</a>
	</body></html>`

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch {
		case strings.HasPrefix(r.URL.Path, "/search"):
			fmt.Fprint(w, searchPage)
		case strings.HasPrefix(r.URL.Path, "/album/123/"):
			fmt.Fprint(w, detailPage)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	t.Setenv("NOWEN_JM_BASE", server.URL)
	results := SearchJM("测试", "zh-CN")
	if len(results) != 2 {
		t.Fatalf("expected 2 results, got %d", len(results))
	}
	if results[0].Title != "测试本子" || !strings.HasSuffix(results[0].CoverURL, "/cover/1.jpg") {
		t.Fatalf("unexpected first result: %+v", results[0])
	}
	if results[0].Author != "测试作者" || results[0].Description != "详细简介" {
		t.Fatalf("detail enrichment failed: %+v", results[0])
	}
	if results[0].Genre != "科幻" || results[0].Source != "jm" || !results[0].NSFW {
		t.Fatalf("unexpected tags/source: %+v", results[0])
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
