package source

import (
	"reflect"
	"testing"
)

// indexHTML has two blocks of spans and two lists on purpose: with the old
// ":nth-of-type(n)" translation of "tag.x.1" the second list leaks into the
// result, and "class.des.0" misses because .des is not the first child.
const indexHTML = `<html><body>
<div class="info"><span>作者：张三</span><span>状态：连载</span><em>标</em><span>字数：1000</span></div>
<div class="info"><span>作者：李四</span></div>
<ul class="list"><li>一</li><li>二</li><li>三</li><li>四</li></ul>
<p>中间段落</p>
<div class="des"><p>这里是一段简介</p></div>
<ul class="list2"><li>A</li><li>B</li></ul>
<div class="section-box"><div class="section-list"><dd>旧卷</dd></div></div>
<div class="section-box"><div class="section-list"><dd>新卷一</dd><dd>新卷二</dd></div></div>
</body></html>`

func indexTestContext() *evalContext {
	return newEvalContext("text/html", indexHTML, "https://example.com")
}

// TestRuleIndexIsListPosition checks that ".0"/".1" index the matched list
// rather than the element's position among its siblings.
func TestRuleIndexIsListPosition(t *testing.T) {
	ctx := indexTestContext()
	cases := []struct {
		rule string
		want ruleResult
	}{
		// All <li> on the page share one list; index 1 is the second of them.
		{"tag.li.1@text", ruleResult{"二"}},
		{"tag.li.0@text", ruleResult{"一"}},
		{"class.info.0@tag.span.1@text", ruleResult{"状态：连载"}},
		{"class.info.1@tag.span.0@text", ruleResult{"作者：李四"}},
		// .des is preceded by other elements; the index must not care.
		{"class.des.0@tag.p@text", ruleResult{"这里是一段简介"}},
		// Out of range yields nothing instead of a wrong element.
		{"tag.li.9@text", nil},
	}
	for _, tc := range cases {
		got := queryRule(tc.rule, ctx)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("%s: got %v want %v", tc.rule, got, tc.want)
		}
	}
}

// TestRuleIndexBracketForms covers the bracket syntax Legado also accepts:
// [-1] last, [!0] everything but the first, [0,1] a list, [1:3] a slice.
func TestRuleIndexBracketForms(t *testing.T) {
	ctx := indexTestContext()
	cases := []struct {
		rule string
		want ruleResult
	}{
		{"tag.li[-1]@text", ruleResult{"B"}},
		{"tag.li[!0]@text", ruleResult{"二", "三", "四", "A", "B"}},
		{"tag.li[0,1]@text", ruleResult{"一", "二"}},
		{"tag.li[1:3]@text", ruleResult{"二", "三"}},
		{"tag.li[0:6:2]@text", ruleResult{"一", "三", "A"}},
		{"tag.li[::-1]@text", ruleResult{"B", "A", "四", "三", "二", "一"}},
		{"tag.li[-2:]@text", ruleResult{"A", "B"}},
		// A bare numeric step picks from the current nodes.
		{"tag.li@1@text", ruleResult{"二"}},
		// Negative dot index: "class.section-box.-1" is the last box.
		{"class.section-box.-1@class.section-list@tag.dd@text", ruleResult{"新卷一", "新卷二"}},
		{"class.section-box.0@class.section-list@tag.dd@text", ruleResult{"旧卷"}},
		// Exclusion suffix "!0" drops a position (sources use it for a table
		// header row); "!-1" drops the last one.
		{"tag.li!0@text", ruleResult{"二", "三", "四", "A", "B"}},
		{"tag.li!-1@text", ruleResult{"一", "二", "三", "四", "A"}},
	}
	for _, tc := range cases {
		got := queryRule(tc.rule, ctx)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("%s: got %v want %v", tc.rule, got, tc.want)
		}
	}
}

func TestParseIndexSpec(t *testing.T) {
	cases := []struct {
		raw     string
		ok      bool
		length  int
		wantPos []int
	}{
		{"0", true, 4, []int{0}},
		{"-1", true, 4, []int{3}},
		{"!0", true, 4, []int{1, 2, 3}},
		{"1,2", true, 4, []int{1, 2}},
		{"1:3", true, 5, []int{1, 2}},
		{"0:4:2", true, 5, []int{0, 2}},
		{"3:0:-1", true, 4, []int{3, 2, 1}},
		{"9", true, 4, nil},
		{"", false, 4, nil},
		{"x", false, 4, nil},
		{"1:2:0", false, 4, nil},
	}
	for _, tc := range cases {
		spec, ok := parseIndexSpec(tc.raw)
		if ok != tc.ok {
			t.Errorf("parseIndexSpec(%q): ok=%v want %v", tc.raw, ok, tc.ok)
			continue
		}
		if !ok {
			continue
		}
		got := spec.selectPositions(tc.length)
		if !reflect.DeepEqual(got, tc.wantPos) {
			t.Errorf("parseIndexSpec(%q).selectPositions(%d): got %v want %v", tc.raw, tc.length, got, tc.wantPos)
		}
	}
}
