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

func TestLegadoProviderSearchAndExplore(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch {
		case strings.HasPrefix(r.URL.Path, "/search"):
			fmt.Fprint(w, `<html><body>`+
				`<div class="item"><a class="title" href="/book/1">搜索书甲</a><span class="author">作者甲</span></div>`+
				`<div class="item"><a class="title" href="/book/2">搜索书乙</a><span class="author">作者乙</span></div>`+
				`</body></html>`)
		case r.URL.Path == "/rank":
			fmt.Fprint(w, `<html><body>`+
				`<div class="item"><a class="title" href="/book/3">榜单书甲</a><span class="author">作者丙</span></div>`+
				`</body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	book := LegadoSource{
		BookSourceName: "测试源",
		BookSourceURL:  server.URL,
		BookSourceType: 0,
		Enabled:        true,
		SearchURL:      server.URL + "/search?q={{key}}&p={{page}}",
		ExploreURL:     fmt.Sprintf(`[{"title":"排行榜","url":"%s/rank"}]`, server.URL),
		RuleSearch: LegadoRuleSearch{
			BookList: "@css:.item",
			Name:     "@css:.title@text",
			Author:   "@css:.author@text",
			BookURL:  "@css:.title@href",
		},
		RuleExplore: LegadoRuleSearch{
			BookList: "@css:.item",
			Name:     "@css:.title@text",
			Author:   "@css:.author@text",
			BookURL:  "@css:.title@href",
		},
	}
	raw, _ := json.Marshal(book)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "测试源",
		BaseURL:  server.URL,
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
	books, err := provider.Search(context.Background(), "测试", 1)
	if err != nil {
		t.Fatalf("search: %v", err)
	}
	if len(books) != 2 || books[0].Title != "搜索书甲" || books[0].Author != "作者甲" {
		t.Fatalf("unexpected search books: %+v", books)
	}
	if !strings.HasSuffix(books[0].ID, "/book/1") {
		t.Fatalf("unexpected book url: %s", books[0].ID)
	}

	legado, ok := provider.(*LegadoProvider)
	if !ok {
		t.Fatal("provider is not legado")
	}
	categories := legado.ExploreCategories()
	if len(categories) != 1 || categories[0].Title != "排行榜" {
		t.Fatalf("unexpected categories: %+v", categories)
	}
	exploreBooks, err := legado.Explore(context.Background(), categories[0].URL, 1)
	if err != nil {
		t.Fatalf("explore: %v", err)
	}
	if len(exploreBooks) != 1 || exploreBooks[0].Title != "榜单书甲" {
		t.Fatalf("unexpected explore books: %+v", exploreBooks)
	}
}

func TestLegadoSourceJSONRoundTrip(t *testing.T) {
	raw := `{"bookSourceName":"完整源","bookSourceUrl":"https://x.example","bookSourceType":1,` +
		`"enabled":true,"searchUrl":"https://x.example/s?q={{key}}",` +
		`"exploreUrl":"[{\"title\":\"榜\",\"url\":\"https://x.example/r\"}]",` +
		`"ruleSearch":{"bookList":"@css:.item","name":"@css:a@text","bookUrl":"@css:a@href"},` +
		`"ruleToc":{"chapterList":"@css:.chap","chapterName":"@css:a@text","chapterUrl":"@css:a@href"},` +
		`"ruleContent":{"content":"@css:img@src"}}`
	var book LegadoSource
	if err := json.Unmarshal([]byte(raw), &book); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if book.BookSourceType != 1 || book.RuleSearch.BookList != "@css:.item" ||
		book.RuleToc.ChapterList != "@css:.chap" || book.RuleContent.Content != "@css:img@src" {
		t.Fatalf("fields not parsed: %+v", book)
	}
	categories, err := ParseExploreURL(book.ExploreURL)
	if err != nil || len(categories) != 1 {
		t.Fatalf("explore: %v %+v", err, categories)
	}
}
