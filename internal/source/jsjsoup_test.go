package source

import "testing"

// TestJSRuleWithJsoup covers the Jsoup bridge: seven bundled sources read
// metadata with org.jsoup instead of a CSS rule. Before the bridge such a rule
// threw "org is not defined" and yielded nothing.
func TestJSRuleWithJsoup(t *testing.T) {
	page := `<html><head>
<meta property="og:image" content="https://img.example.com/cover.jpg">
<meta property="og:novel:book_name" content="示例书名">
</head><body><div id="intro"><p>第一段</p><p>第二段</p></div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book/1")

	cases := []struct {
		rule string
		want string
	}{
		{
			`@js:org.jsoup.Jsoup.parse(result).select('meta[property=og:image]').first().attr('content')`,
			"https://img.example.com/cover.jpg",
		},
		{
			`@js:org.jsoup.Jsoup.parse(result).select('meta[property=og:novel:book_name]').attr('content')`,
			"示例书名",
		},
		{
			`@js:org.jsoup.Jsoup.parse(result).select('#intro').text()`,
			"第一段 第二段",
		},
		{
			`@js:var d=org.jsoup.Jsoup.parse(result); d.select('#intro p').size()+'/'+d.select('#intro p').get(1).text()`,
			"2/第二段",
		},
		{
			`@js:org.jsoup.Jsoup.parse(result).select('.missing').first() === null ? 'none' : 'found'`,
			"none",
		},
	}
	for _, tc := range cases {
		got := queryRule(tc.rule, ctx)
		if len(got) != 1 || got[0] != tc.want {
			t.Errorf("%s: got %v want %q", tc.rule, got, tc.want)
		}
	}
}

// TestJSRuleToastIsNoop keeps a rule that reports progress from failing.
func TestJSRuleToastIsNoop(t *testing.T) {
	page := `<html><body><div class="name">书名</div></body></html>`
	ctx := newEvalContext("text/html", page, "https://example.com/book/1")

	got := queryRule(`class.name@text@js:java.toast('解析中'); java.longToast('完成'); result+'!'`, ctx)
	if len(got) != 1 || got[0] != "书名!" {
		t.Fatalf("toast no-op: got %v", got)
	}
}

func TestFillTemplatePageArithmetic(t *testing.T) {
	cases := []struct {
		raw  string
		page int
		want string
	}{
		{"https://x.com/list?p={{page-1}}", 3, "https://x.com/list?p=2"},
		{"https://x.com/list?p={{page+2}}", 3, "https://x.com/list?p=5"},
		{"https://x.com/list?p={{java.page-1}}", 1, "https://x.com/list?p=0"},
		{"https://x.com/s?q={{key}}&p={{page}}", 2, "https://x.com/s?q=%E5%89%91%E6%9D%A5&p=2"},
	}
	for _, tc := range cases {
		if got := fillTemplate(tc.raw, "剑来", tc.page); got != tc.want {
			t.Errorf("fillTemplate(%q, page=%d): got %q want %q", tc.raw, tc.page, got, tc.want)
		}
	}
}
