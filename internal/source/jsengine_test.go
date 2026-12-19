package source

import (
	"context"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// TestJSRuleTransformsPreviousResult covers the most common shape in real
// sources: "<rule>@js:<transform>" where the script rewrites the matched value.
func TestJSRuleTransformsPreviousResult(t *testing.T) {
	page := `<html><body><div class="total">总字数：12345</div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book/1")

	got := queryRule(`class.total@text@js:result.replace('总字数：','')+'字'`, ctx)
	if len(got) != 1 || got[0] != "12345字" {
		t.Fatalf("js transform: got %v", got)
	}
}

// TestJSRuleBlockProducesContent mirrors 599小说网: a <js> block rewrites the
// value and the trailing rule reads the rewritten document.
func TestJSRuleBlockProducesContent(t *testing.T) {
	page := `<html><body><div id="next_url" data-x="1"><a href="/book/2_2.html">下一页</a></div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book/2_1.html")

	got := queryRule(`#next_url@html <js> result.replace(/下一页/g, '') </js>`, ctx)
	if len(got) == 0 || strings.Contains(got[0], "下一页") {
		t.Fatalf("js block should strip the label, got %v", got)
	}
}

// TestJSRuleTemplateInsideScript covers 晋江: rule values interpolated into the
// script as {{…}} before it runs.
func TestJSRuleTemplateInsideScript(t *testing.T) {
	page := `{"isvip":"1","chaptertype":"0"}`
	ctx := newEvalContext("application/json", page, "https://example.com/api")

	got := queryRule(`<js> vip = ("{{$.isvip}}"!="0"); type = ("{{$.chaptertype}}"=="1"); result = !type?(vip?true:false):false </js>`, ctx)
	if len(got) != 1 || got[0] != "true" {
		t.Fatalf("template inside script: got %v", got)
	}
}

// TestJSRuleSeesWholePageWithoutPrefix covers 书耽: "<js> decode(result) </js>"
// with no preceding rule — result is the response body, as in Legado.
func TestJSRuleSeesWholePageWithoutPrefix(t *testing.T) {
	page := `<div class="book">书名甲</div>`
	ctx := newEvalContext("text/html", page, "https://example.com/")
	got := queryRule(`<js> typeof result === "string" && result.indexOf("书名甲") >= 0 ? "ok" : "no" </js>`, ctx)
	if len(got) != 1 || got[0] != "ok" {
		t.Fatalf("script should see the page as result, got %v", got)
	}
}

// TestJSRuleHTTPBindings checks java.ajax / java.get against a live server, the
// way sources enrich a search row with a second request.
func TestJSRuleHTTPBindings(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/meta":
			fmt.Fprint(w, "分类：玄幻")
		case "/cookie":
			w.Header().Set("Set-Cookie", "sid=abc123")
			fmt.Fprint(w, "ok")
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "JS 测试源",
		RuleSearch:     LegadoRuleSearch{},
	}, server.URL)

	page := `<html><body><li class="item">书名甲</li></body></html>`
	ctx := newEvalContext("text/html", page, server.URL+"/")
	ctx.host = &jsEnv{provider: provider, request: context.Background()}

	got := queryRule(`class.item@text@js:result + "/" + java.ajax(baseUrl + "meta")`, ctx)
	if len(got) != 1 || got[0] != "书名甲/分类：玄幻" {
		t.Fatalf("java.ajax: got %v", got)
	}

	got = queryRule(`class.item@text@js:result + "/" + java.get(baseUrl + "cookie").header("Set-Cookie")`, ctx)
	if len(got) != 1 || !strings.Contains(got[0], "sid=abc123") {
		t.Fatalf("java.get header: got %v", got)
	}
}

// TestJSRuleElementAPI covers java.getElements(...).toArray() with attr(), which
// several catalog rules use to rebuild chapter links.
func TestJSRuleElementAPI(t *testing.T) {
	page := `<html><body><div class="list">
		<a href="/c/1">第1章</a>
		<a href="/c/2">第2章</a>
	</div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book")

	got := queryRule(`@js: var links = java.getElements("class.list@tag.a").toArray(); var out = []; links.forEach(function (a) { out.push(a.attr("href") + "|" + a.text()); }); out`, ctx)
	if len(got) != 2 || got[0] != "/c/1|第1章" || got[1] != "/c/2|第2章" {
		t.Fatalf("element api: got %v", got)
	}
}

// TestJSRuleLibraryAndVariables covers jsLib helpers plus the per-source
// variable, both of which sources share across rules.
func TestJSRuleLibraryAndVariables(t *testing.T) {
	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "JS 库源",
		JsLib:          `function shout(text) { return String(text).toUpperCase(); }`,
	}, "https://example.com")

	ctx := newEvalContext("text/html", `<span class="n">abc</span>`, "https://example.com/")
	ctx.host = &jsEnv{provider: provider, request: context.Background()}

	got := queryRule(`class.n@text@js: java.put("tab", "2"); shout(result) + java.get("tab")`, ctx)
	if len(got) != 1 || got[0] != "ABC2" {
		t.Fatalf("jsLib + variables: got %v", got)
	}
	if value := provider.jsVariable("tab"); value != "2" {
		t.Fatalf("variable should persist on the provider, got %q", value)
	}
}

// TestJSRuleBase64Binding covers the decode helper several sources wrap around
// request URLs.
func TestJSRuleBase64Binding(t *testing.T) {
	ctx := newEvalContext("text/html", `<i class="x">aGVsbG8=</i>`, "https://example.com/")
	got := queryRule(`class.x@text@js: java.base64Decode(result)`, ctx)
	if len(got) != 1 || got[0] != "hello" {
		t.Fatalf("base64Decode: got %v", got)
	}
}

// TestSearchURLFromJavaScript covers scripted searchUrl fields, which build the
// address from key/page instead of a template.
func TestSearchURLFromJavaScript(t *testing.T) {
	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "JS 搜索源",
		SearchURL:      `@js: "https://example.com/api/search?q=" + encodeURIComponent(key) + "&from=" + (page - 1) * 10`,
	}, "https://example.com")

	target, opts, err := provider.searchRequest(context.Background(), "斗破 苍穹", 2)
	if err != nil {
		t.Fatalf("searchRequest: %v", err)
	}
	if opts.Method != "" && opts.Method != "GET" {
		t.Fatalf("unexpected method %q", opts.Method)
	}
	want := "https://example.com/api/search?q=%E6%96%97%E7%A0%B4%20%E8%8B%8D%E7%A9%B9&from=10"
	if target != want {
		t.Fatalf("search URL = %q, want %q", target, want)
	}
}

// TestExploreURLFromJavaScript covers scripted exploreUrl categories, which
// return the JSON list the parser already understands.
func TestExploreURLFromJavaScript(t *testing.T) {
	provider := newTestLegadoProvider(t, LegadoSource{
		BookSourceName: "JS 发现源",
		ExploreURL:     `@js: JSON.stringify([{title: "玄幻", url: "/list/1/{{page}}/"}, {title: "都市", url: "/list/2/{{page}}/"}])`,
	}, "https://example.com")

	categories := provider.exploreCategories()
	if len(categories) != 2 {
		t.Fatalf("categories = %d, want 2", len(categories))
	}
	if categories[0].Title != "玄幻" || categories[0].URL != "/list/1/1/" {
		t.Fatalf("first category = %+v", categories[0])
	}
}

// TestJSRuleDoesNotBreakOnBrokenScript keeps the fallback path honest: a syntax
// error must yield no values instead of panicking the request.
func TestJSRuleDoesNotBreakOnBrokenScript(t *testing.T) {
	ctx := newEvalContext("text/html", `<p class="x">v</p>`, "https://example.com/")
	if got := queryRule(`class.x@text@js:(function(){`, ctx); len(got) != 0 {
		t.Fatalf("broken script should yield nothing, got %v", got)
	}
}

// TestRuleChildrenStep covers the "children" selector step, which a CSS
// selector cannot express for an arbitrary node: 奇怪小说's catalog rule walks
// the direct children of <dl> and the old implementation matched nothing.
func TestRuleChildrenStep(t *testing.T) {
	page := `<html><body><div class="listmain"><dl>
		<dt>《书名》最新章节列表</dt>
		<dd><a href="/c/2">第2章</a></dd>
		<dt>《书名》全部章节</dt>
		<dd><a href="/c/1">第1章</a></dd>
	</dl></div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book/")

	got := queryRule(`class.listmain@tag.dl@children`, ctx)
	if len(got) != 4 {
		t.Fatalf("children step matched %d nodes, want 4", len(got))
	}
	if !strings.HasPrefix(got[0], "<dt") || !strings.HasPrefix(got[1], "<dd") {
		t.Fatalf("children step order is wrong: %v", got[:2])
	}
}

// TestJSRuleEmptyArrayDoesNotEchoPage guards the regression where an empty
// result fell back to `result` (the whole page) and produced one bogus chapter.
func TestJSRuleEmptyArrayDoesNotEchoPage(t *testing.T) {
	ctx := newEvalContext("text/html", `<html><body>整页内容</body></html>`, "https://example.com/")
	if got := queryRule(`@js: []`, ctx); len(got) != 0 {
		t.Fatalf("empty array should stay empty, got %v", got)
	}
}

// TestJSRuleGetStringReadsPage covers java.getString inside a script, which is
// how sources read one detail field while transforming another.
func TestJSRuleGetStringReadsPage(t *testing.T) {
	page := `<html><body><span class="author">天蚕土豆</span></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/")

	got := queryRule(`@js: "作者：" + java.getString("class.author@text")`, ctx)
	if len(got) != 1 || got[0] != "作者：天蚕土豆" {
		t.Fatalf("java.getString: got %v", got)
	}
}

// TestJSRuleSymmetricCrypto covers the Legado createSymmetricCrypto API used
// by encrypted-chapter sources (书耽, biquge clones). It must decrypt in a
// real goja rule, not just at the Go helper level.
func TestJSRuleSymmetricCrypto(t *testing.T) {
	key := []byte("0123456789abcdef")
	iv := []byte("abcdef0123456789")
	c := newSymmetricCrypto("AES/CBC/PKCS5Padding", key, iv)
	plain := "第一章 测试正文"
	enc := c.encryptBase64(plain)

	keyB64 := base64.StdEncoding.EncodeToString(key)
	ivB64 := base64.StdEncoding.EncodeToString(iv)
	rule := `<js> java.createSymmetricCrypto("AES/CBC/PKCS5Padding", java.base64DecodeToByteArray("` + keyB64 + `"), java.base64DecodeToByteArray("` + ivB64 + `")).decryptStr("` + enc + `") </js>`

	ctx := newEvalContext("text/html", "", "https://example.com/")
	got := queryRule(rule, ctx)
	if len(got) != 1 || got[0] != plain {
		t.Fatalf("createSymmetricCrypto decrypt via JS rule: got %v want %q", got, plain)
	}
}
