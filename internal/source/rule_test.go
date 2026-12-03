package source

import (
	"reflect"
	"testing"
)

const sampleHTML = `<html><body>
<div class="book-item"><h3 class="name"><a href="/book/1">书名甲</a></h3><p class="author">作者甲</p><span class="kind">玄幻</span></div>
<div class="book-item"><h3 class="name"><a href="/book/2">书名乙</a></h3><p class="author">作者乙</p><span class="kind">科幻</span></div>
<div id="content"><p>第一段正文</p><p>第二段正文</p></div>
<a id="next" href="/chapter/2.html">下一页</a>
</body></html>`

const sampleJSON = `{"code":0,"data":{"books":[{"title":"JSON书甲","author":"作者A","id":"b1"},{"title":"JSON书乙","author":"作者B","id":"b2"}]}}`

// TestRuleDefaultMultiClass covers Legado's "class.a b" shorthand, which means
// the element carries every listed class (Jsoup getElementsByClass semantics).
func TestRuleDefaultMultiClass(t *testing.T) {
	html := `<html><body>
<div class="des bb"><p>这里是一段简介</p></div>
<div class="des"><p>不应命中</p></div>
</body></html>`
	ctx := newEvalContext("text/html", html, "https://example.com")
	got := queryRule("class.des bb@tag.p@text", ctx)
	want := ruleResult{"这里是一段简介"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("multi-class rule: got %v want %v", got, want)
	}
}

func TestRuleCSS(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	got := queryRule("@css:.book-item .name a@text", ctx)
	want := ruleResult{"书名甲", "书名乙"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("css text: got %v want %v", got, want)
	}
	got = queryRule("@css:.book-item .name a@href", ctx)
	want = ruleResult{"/book/1", "/book/2"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("css href: got %v want %v", got, want)
	}
}

func TestRuleXPath(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	got := queryRule("//div[@class='book-item']//a/@href", ctx)
	want := ruleResult{"/book/1", "/book/2"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("xpath href: got %v want %v", got, want)
	}
}

func TestRuleJSONPath(t *testing.T) {
	ctx := newEvalContext("application/json", sampleJSON, "https://example.com")
	got := queryRule("@json:$.data.books[*].title", ctx)
	want := ruleResult{"JSON书甲", "JSON书乙"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("jsonpath titles: got %v want %v", got, want)
	}
	got = queryRule("$.data.books.0.author", ctx)
	want = ruleResult{"作者A"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("jsonpath single: got %v want %v", got, want)
	}
}

func TestRuleDefaultJSOUP(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	got := queryRule("class.book-item@tag.a@href", ctx)
	want := ruleResult{"/book/1", "/book/2"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("default jsoup: got %v want %v", got, want)
	}
}

func TestRuleRegexPurify(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	// Strip the .html suffix from URLs via purify rule.
	got := queryRule("@css:#next@href##\\.html##", ctx)
	want := ruleResult{"/chapter/2"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("regex purify: got %v want %v", got, want)
	}
}

func TestRuleConnector(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	// || takes the first non-empty result.
	got := queryRule("@css:.not-exist@text||@css:.book-item .name a@text", ctx)
	if len(got) == 0 || got[0] != "书名甲" {
		t.Fatalf("connector ||: got %v", got)
	}
}

func TestRuleJSRuns(t *testing.T) {
	ctx := newEvalContext("text/html", sampleHTML, "https://example.com")
	got := queryRule("@js:1+1", ctx)
	if len(got) != 1 || got[0] != "2" {
		t.Fatalf("JS rule should evaluate, got %v", got)
	}
}

func TestResolveURLAndTemplate(t *testing.T) {
	if got := resolveURL("https://example.com/base/", "/book/1"); got != "https://example.com/book/1" {
		t.Fatalf("resolve absolute path: %s", got)
	}
	if got := resolveURL("https://example.com/base/", "book/1"); got != "https://example.com/base/book/1" {
		t.Fatalf("resolve relative path: %s", got)
	}
	if got := fillTemplate("/s?q={{key}}&p={{page}}", "测试", 2); got != "/s?q=%E6%B5%8B%E8%AF%95&p=2" {
		t.Fatalf("fillTemplate: %s", got)
	}
}

// TestRuleCSSUnquotedAttributeValue covers meta rules written the way Jsoup
// allows them ([property=og:image]); cascadia needs the value quoted.
func TestRuleCSSUnquotedAttributeValue(t *testing.T) {
	page := `<html><head><meta property="og:image" content="https://img.example.com/a.jpg"></head><body></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com")
	if got := queryRule(`meta[property=og:image]@content`, ctx); len(got) != 1 || got[0] != "https://img.example.com/a.jpg" {
		t.Fatalf("default rule with unquoted attr: got %v", got)
	}
	if got := queryRule(`@css:meta[property=og:image]@content`, ctx); len(got) != 1 || got[0] != "https://img.example.com/a.jpg" {
		t.Fatalf("css rule with unquoted attr: got %v", got)
	}
}
