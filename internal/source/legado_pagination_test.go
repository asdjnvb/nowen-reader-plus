package source

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// newTestLegadoProvider builds a provider around an in-memory book source.
func newTestLegadoProvider(t *testing.T, book LegadoSource, serverURL string) *LegadoProvider {
	t.Helper()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	book.BookSourceURL = serverURL
	book.Enabled = true
	raw, err := json.Marshal(book)
	if err != nil {
		t.Fatalf("marshal source: %v", err)
	}
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     book.BookSourceName,
		BaseURL:  serverURL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": string(raw)},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	t.Cleanup(func() { _ = DeleteInstance(instance.ID) })

	provider, err := NewProvider(instance)
	if err != nil {
		t.Fatalf("new provider: %v", err)
	}
	legado, ok := provider.(*LegadoProvider)
	if !ok {
		t.Fatal("provider is not legado")
	}
	return legado
}

func TestLegadoSearchUsesPostRequestOptions(t *testing.T) {
	var gotMethod, gotKey, gotPage string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		if r.URL.Path != "/search.php" {
			http.NotFound(w, r)
			return
		}
		gotMethod = r.Method
		gotKey = r.FormValue("searchkey")
		gotPage = r.FormValue("page")
		fmt.Fprint(w, `<html><body><div class="item"><a class="title" href="/book/1">搜索书甲</a></div></body></html>`)
	}))
	defer server.Close()

	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "POST 源",
		SearchURL:      server.URL + `/search.php,{"method":"POST","body":"searchkey={{key}}&page={{page}}"}`,
		RuleSearch: LegadoRuleSearch{
			BookList: "@css:.item",
			Name:     "@css:.title@text",
			BookURL:  "@css:.title@href",
		},
	}, server.URL)

	books, err := provider.Search(context.Background(), "斗破 苍穹", 2)
	if err != nil {
		t.Fatalf("search: %v", err)
	}
	if len(books) != 1 || books[0].Title != "搜索书甲" {
		t.Fatalf("unexpected books: %+v", books)
	}
	if gotMethod != http.MethodPost {
		t.Fatalf("search used %s, want POST", gotMethod)
	}
	if gotKey != "斗破 苍穹" {
		t.Fatalf("body template did not expand {{key}}: %q", gotKey)
	}
	if gotPage != "2" {
		t.Fatalf("body template did not expand {{page}}: %q", gotPage)
	}
}

func TestLegadoManifestFollowsNextTocPage(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/book/1":
			fmt.Fprint(w, `<html><body><ul id="list">`+
				`<li><a href="/c1">第1章 起点</a></li>`+
				`<li><a href="/c2">第2章 承接</a></li>`+
				`</ul><a id="next" href="/book/1_2">下一页</a></body></html>`)
		case "/book/1_2":
			fmt.Fprint(w, `<html><body><ul id="list">`+
				`<li><a href="/c2">第2章 承接</a></li>`+
				`<li><a href="/c3">第3章 转折</a></li>`+
				`<li><a href="/c4">第4章 收束</a></li>`+
				`</ul></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "目录分页源",
		RuleToc: LegadoRuleToc{
			ChapterList: "@css:#list li",
			ChapterName: "@css:a@text",
			ChapterURL:  "@css:a@href",
			NextTocURL:  "@css:#next@href",
		},
	}, server.URL)

	manifest, err := provider.Manifest(context.Background(), server.URL+"/book/1")
	if err != nil {
		t.Fatalf("manifest: %v", err)
	}
	if len(manifest.Items) != 4 {
		t.Fatalf("expected 4 chapters across both pages, got %d: %+v", len(manifest.Items), manifest.Items)
	}
	wantTitles := []string{"第1章 起点", "第2章 承接", "第3章 转折", "第4章 收束"}
	for i, want := range wantTitles {
		if manifest.Items[i].Title != want {
			t.Fatalf("chapter %d title = %q, want %q", i, manifest.Items[i].Title, want)
		}
		if manifest.Items[i].Seq != i+1 {
			t.Fatalf("chapter %d seq = %d", i, manifest.Items[i].Seq)
		}
	}
}

func TestLegadoContentFollowsNextContentPage(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/c1":
			fmt.Fprint(w, `<html><body><div id="txt"><p>第一页的内容。</p></div>`+
				`<a id="next" href="/c1_2">下一页</a></body></html>`)
		case "/c1_2":
			fmt.Fprint(w, `<html><body><div id="txt"><p>第二页的内容。</p></div>`+
				`<a id="next" href="/c1_3">下一页</a></body></html>`)
		case "/c1_3":
			fmt.Fprint(w, `<html><body><div id="txt"><p>第三页的内容。</p></div></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "正文分页源",
		RuleContent: LegadoRuleContent{
			Content:        "@css:#txt@html",
			NextContentURL: "@css:#next@href",
		},
	}, server.URL)

	content, err := provider.Content(context.Background(), server.URL+"/book/1", server.URL+"/c1")
	if err != nil {
		t.Fatalf("content: %v", err)
	}
	for _, want := range []string{"第一页的内容", "第二页的内容", "第三页的内容"} {
		if !strings.Contains(content.Text, want) {
			t.Fatalf("chapter is missing %q: %q", want, content.Text)
		}
	}
	if strings.Index(content.Text, "第一页") > strings.Index(content.Text, "第三页") {
		t.Fatalf("pages were appended out of order: %q", content.Text)
	}
}

func TestLegadoContentStopsWhenNextPageMissing(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body><div id="txt"><p>唯一一页。</p></div></body></html>`)
	}))
	defer server.Close()

	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "单页源",
		RuleContent: LegadoRuleContent{
			Content:        "@css:#txt@html",
			NextContentURL: "@css:#next@href",
		},
	}, server.URL)

	content, err := provider.Content(context.Background(), server.URL+"/book/1", server.URL+"/c1")
	if err != nil {
		t.Fatalf("content: %v", err)
	}
	if strings.Count(content.Text, "唯一一页") != 1 {
		t.Fatalf("unexpected body: %q", content.Text)
	}
}

func TestCleanContinuationPageDropsNavigation(t *testing.T) {
	got := cleanContinuationPage("<p>下一页</p><p>续写的内容。</p>")
	if strings.Contains(got, "下一页") {
		t.Fatalf("navigation link survived: %q", got)
	}
	if !strings.Contains(got, "续写的内容") {
		t.Fatalf("prose was lost: %q", got)
	}

	plain := cleanContinuationPage("本章未完，请点击下一页继续阅读\n真正的正文。")
	if strings.Contains(plain, "本章未完") || !strings.Contains(plain, "真正的正文") {
		t.Fatalf("plain continuation not cleaned: %q", plain)
	}
}
