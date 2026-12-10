package source

import (
	"strings"
	"testing"
)

// Regression tests for the two gaps that made Legado "发现" categories look
// broken in NowenReader: @attribute getters were treated as selector steps,
// and the "<firstPage,otherPages>" paging segment was never expanded.

const exploreFixture = `<!DOCTYPE html><html><body>
<div class="list">
  <div class="item"><span><a href="/book/1" title="书名甲">链接文字甲</a></span></div>
  <div class="item"><span><a href="/book/2" title="书名乙">链接文字乙</a></span></div>
  <div class="item"><span><a href="/book/3">没有 title</a></span></div>
</div>
<img class="cover" src="/thumb.jpg" data-original="/big.jpg" alt="封面">
<table><tbody><tr><td>玄幻</td><td class="n"><a href="/book/4">书名丙</a></td></tr></tbody></table>
</body></html>`

func TestAttributeGettersInDiscoverRules(t *testing.T) {
	ctx := newEvalContext("text/html", exploreFixture, "")

	cases := []struct {
		rule string
		want string
	}{
		{`a[title]@title`, "书名甲"},
		{`@css:a[title]@title`, "书名甲"},
		{`span[0]@a@title`, "书名甲"},
		{`img.cover@data-original`, "/big.jpg"},
		{`img.cover@alt`, "封面"},
		{`tag.td.1@tag.a@text`, "书名丙"},
		{`a[title]@href`, "/book/1"},
	}
	for _, tc := range cases {
		got := queryRule(tc.rule, ctx).first()
		if got != tc.want {
			t.Errorf("rule %q: got %q, want %q (all=%v)", tc.rule, got, tc.want, queryRule(tc.rule, ctx))
		}
	}

	// A bare element name at the end of a chain is still a selector step.
	if got := queryRule(`.item@span`, ctx).first(); !strings.Contains(got, "书名甲") {
		t.Errorf(".item@span should select the span element, got %q", got)
	}

	// An element with no such attribute must not leave an empty slot in front
	// of the next result: ruleResult.first() would otherwise return "".
	all := queryRule(`a@title`, ctx)
	for _, value := range all {
		if value == "" {
			t.Fatalf("a@title returned an empty slot: %v", all)
		}
	}
}

func TestTableRowDiscoverItem(t *testing.T) {
	// Discover lists are frequently <tr> fragments. Parsing them as a whole
	// document drops the table cells, so every per-item rule returns nothing.
	ctx := newEvalContext("text/html", `<tr><td>玄幻</td><td class="n"><a href="/book/4">书名丙</a></td></tr>`, "")
	if got := queryRule(`tag.td.1@tag.a@text`, ctx).first(); got != "书名丙" {
		t.Errorf("table-row item: name rule got %q, want 书名丙", got)
	}
	if got := queryRule(`tag.td.1@tag.a@href`, ctx).first(); got != "/book/4" {
		t.Errorf("table-row item: url rule got %q, want /book/4", got)
	}
}

func TestRecursiveJSONPathDiscover(t *testing.T) {
	raw := `{"result":{"classficationBooks":[{"bookTitle":"甲","bookId":1},{"bookTitle":"乙","bookId":2}]}}`
	ctx := newEvalContext("application/json", raw, "")
	items := queryRule(`$..classficationBooks[*]`, ctx)
	if len(items) != 2 {
		t.Fatalf("recursive bookList returned %d items, want 2: %v", len(items), items)
	}
	if got := queryRule(`$.bookTitle`, itemContext(ctx, items[0])).first(); got != "甲" {
		t.Errorf("per-item JSON rule got %q, want 甲", got)
	}
}

func TestFillTemplatePageAlternatives(t *testing.T) {
	cases := []struct {
		raw  string
		page int
		want string
	}{
		{`/nav/xuanhuan<,_{{page}}>.html`, 1, `/nav/xuanhuan.html`},
		{`/nav/xuanhuan<,_{{page}}>.html`, 2, `/nav/xuanhuan_2.html`},
		{`/nav/xuanhuan<,_{{page}}>.html`, 5, `/nav/xuanhuan_5.html`},
		{`/list/{{page}}.html`, 1, `/list/1.html`},
		{`/index<,_{{page}}>.html,{"method":"POST","body":"p={{page}}"}`, 2, `/index_2.html,{"method":"POST","body":"p=2"}`},
		{`<js>if (a < b, c > d) {}</js>/list/{{page}}.html`, 1, `<js>if (a < b, c > d) {}</js>/list/1.html`},
	}
	for _, tc := range cases {
		if got := fillTemplateWithBase(tc.raw, "", tc.page, ""); got != tc.want {
			t.Errorf("fillTemplateWithBase(%q, page=%d) = %q, want %q", tc.raw, tc.page, got, tc.want)
		}
	}
}
