package source

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestParseLegadoSources(t *testing.T) {
	single := `{"bookSourceName":"单源","bookSourceUrl":"https://a.example","bookSourceType":0,"enabled":true}`
	books, err := parseLegadoSources([]byte(single))
	if err != nil || len(books) != 1 || books[0].BookSourceName != "单源" {
		t.Fatalf("single: %v %+v", err, books)
	}

	array := `[{"bookSourceName":"甲","bookSourceUrl":"https://a.example"},{"bookSourceName":"乙","bookSourceUrl":"https://b.example"}]`
	books, err = parseLegadoSources([]byte(array))
	if err != nil || len(books) != 2 {
		t.Fatalf("array: %v %+v", err, books)
	}

	jsonl := single + "\n" + `{"bookSourceName":"双源","bookSourceUrl":"https://b.example"}`
	books, err = parseLegadoSources([]byte(jsonl))
	if err != nil || len(books) != 2 {
		t.Fatalf("jsonl: %v %+v", err, books)
	}
}

func TestParseLegadoSourcesWithStringNumbers(t *testing.T) {
	raw := `[{"bookSourceName":"旧源","bookSourceUrl":"https://a.example","bookSourceType":"0","customOrder":"3","lastUpdateTime":"1795453222196","weight":"1"}]`
	books, err := parseLegadoSources([]byte(raw))
	if err != nil || len(books) != 1 {
		t.Fatalf("string numbers: %v %+v", err, books)
	}
	if books[0].BookSourceType != 0 || books[0].CustomOrder != 3 || books[0].LastUpdateTime != 1795453222196 || books[0].Weight != 1 {
		t.Fatalf("unexpected flex values: %+v", books[0])
	}
}

func TestParseExploreURL(t *testing.T) {
	jsonArray := `[{"title":"榜单","url":"https://a.example/rank"},{"title":"分类","url":"https://a.example/cat"}]`
	categories, err := ParseExploreURL(jsonArray)
	if err != nil || len(categories) != 2 || categories[0].Title != "榜单" {
		t.Fatalf("json exploreUrl: %v %+v", err, categories)
	}

	lines := "榜单,https://a.example/rank\n分类,https://a.example/cat"
	categories, err = ParseExploreURL(lines)
	if err != nil || len(categories) != 2 || categories[1].URL != "https://a.example/cat" {
		t.Fatalf("line exploreUrl: %v %+v", err, categories)
	}
}

// TestParseExploreURLColonForm covers the classic "title::url" text form, which
// live sources use far more often than the JSON array.
func TestParseExploreURLColonForm(t *testing.T) {
	raw := "最近更新::/zuixin/{{page}}.html\n" +
		"热门小说::/paihang/{{page}}.html\n" +
		"三合一::/withpage/{{page}}.html::/nopage/\n" +
		"带选项::/gbk/{{page}}.html,{\"charset\":\"gbk\"}"
	categories, err := ParseExploreURL(raw)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if len(categories) != 4 {
		t.Fatalf("expected 4 categories, got %+v", categories)
	}
	if categories[0].Title != "最近更新" || categories[0].URL != "/zuixin/{{page}}.html" {
		t.Fatalf("title/url not split: %+v", categories[0])
	}
	if categories[2].URL != "/withpage/{{page}}.html" {
		t.Fatalf("paginated variant should win: %+v", categories[2])
	}
	if !strings.Contains(categories[3].URL, "{{page}}") {
		t.Fatalf("request options should stay attached to the url: %+v", categories[3])
	}
	for _, category := range categories {
		if strings.Contains(category.URL, "::") {
			t.Fatalf("separator leaked into the url: %+v", category)
		}
	}
}

func TestParseLegadoHeaders(t *testing.T) {
	headers := parseLegadoHeaders(`{"User-Agent":"Legado/3.0","Cookie":"k=v"}`)
	if headers["User-Agent"] != "Legado/3.0" || headers["Cookie"] != "k=v" {
		t.Fatalf("unexpected headers: %+v", headers)
	}
	if got := parseLegadoHeaders("not-json"); got != nil {
		t.Fatalf("malformed header should be ignored: %+v", got)
	}
}

func TestLegadoAggregateFields(t *testing.T) {
	// Unknown fields must survive a round-trip.
	raw := `{"bookSourceName":"源","bookSourceUrl":"https://a.example","customField":"keep-me"}`
	var book LegadoSource
	if err := json.Unmarshal([]byte(raw), &book); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if book.Extra["customField"] != "keep-me" {
		t.Fatalf("extra not kept: %+v", book.Extra)
	}
	encoded, err := json.Marshal(book)
	if err != nil || !strings.Contains(string(encoded), "keep-me") {
		t.Fatalf("re-encode lost extra: %s %v", encoded, err)
	}
}

func TestLegadoGroupKeepsFirstTag(t *testing.T) {
	cases := map[string]string{
		"小说":        "小说",
		"小说, 精品":    "小说",
		"  漫画，完结  ": "漫画",
		"":          "",
		" , , ":     "",
		"出版|杂志":     "出版",
	}
	for raw, want := range cases {
		if got := legadoGroup(raw); got != want {
			t.Errorf("legadoGroup(%q) = %q, want %q", raw, got, want)
		}
	}
}

func TestImportKeepsSourceGroup(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	instances = nil
	// 全局缓存要还回去，否则同包后续测试会读到这份临时数据。
	t.Cleanup(func() { instances = nil })
	raw := `[{"bookSourceName":"分组源","bookSourceUrl":"https://group.example","bookSourceGroup":"小说,精品"}]`
	result, err := ImportLegadoJSON([]byte(raw))
	if err != nil {
		t.Fatalf("import: %v", err)
	}
	if len(result.Imported) != 1 {
		t.Fatalf("expected one import, got %+v", result)
	}
	if got := result.Imported[0].Group; got != "小说" {
		t.Fatalf("imported group = %q, want 小说", got)
	}
}
