package service

import "testing"

func TestDetectScript(t *testing.T) {
	cases := []struct {
		text string
		want string
	}{
		{"Action, Adventure, Fantasy", "latin"},
		{"Slice of Life", "latin"},
		{"动作, 冒险, 奇幻", "zh"},
		{"杜鹃之女", "zh"},
		{"[太郎プロジェクト(俺太郎)] 杜鹃之女", "ja"},
		{"俺の妹がこんなに可愛いわけがない", "ja"},
		{"進撃の巨人", "ja"},
		{"12345", "unknown"},
		{"!!!", "unknown"},
		{"", "unknown"},
		{"Fate/stay night 命运之夜", "unknown"},
	}
	for _, item := range cases {
		if got := DetectScript(item.text); got != item.want {
			t.Errorf("DetectScript(%q) = %q, want %q", item.text, got, item.want)
		}
	}
}

func TestNeedsTranslationSkipsSameLanguage(t *testing.T) {
	cases := []struct {
		text   string
		target string
		want   bool
	}{
		// 中文标题翻成中文：跳过，否则会把原标题翻坏
		{"杜鹃之女", "zh-CN", false},
		{"动作, 冒险", "zh-CN", false},
		// 英文标签翻成中文：需要翻译
		{"Action, Adventure", "zh-CN", true},
		// 日文标题（含假名）翻成中文：需要翻译，不能被汉字误判成中文
		{"進撃の巨人", "zh-CN", true},
		{"[太郎プロジェクト(俺太郎)] 杜鹃之女", "zh-CN", true},
		// 中文翻英文：需要翻译
		{"杜鹃之女", "en", true},
		// 英文翻英文：跳过
		{"Action", "en", false},
		// 纯数字与符号：跳过
		{"12345", "zh-CN", false},
		{"", "zh-CN", false},
	}
	for _, item := range cases {
		if got := needsTranslationWithPolicy(item.text, item.target, true); got != item.want {
			t.Errorf("needsTranslation(%q -> %s) = %v, want %v", item.text, item.target, got, item.want)
		}
	}
}

func TestNeedsTranslationPolicyOff(t *testing.T) {
	// 关闭"跳过同语言"后所有非空字段都要过引擎
	if !needsTranslationWithPolicy("杜鹃之女", "zh-CN", false) {
		t.Error("policy off should force translation")
	}
	if needsTranslationWithPolicy("   ", "zh-CN", false) {
		t.Error("blank text should never be translated")
	}
}

func TestLocalTranslateStrict(t *testing.T) {
	if got, ok := localTranslateStrict("Action, Adventure", "zh-CN"); !ok || got != "动作, 冒险" {
		t.Errorf("genre translation = %q (ok=%v)", got, ok)
	}
	if got, ok := localTranslateStrict("Action", "zh-CN"); !ok || got != "动作" {
		t.Errorf("tag translation = %q (ok=%v)", got, ok)
	}
	if _, ok := localTranslateStrict("完全没收录的词", "zh-CN"); ok {
		t.Error("unknown tag should miss local dictionary")
	}
}

func TestCollapseNewlines(t *testing.T) {
	got := collapseNewlines("第一行\r\n第二行\n\t缩进")
	if got != "第一行 第二行 缩进" {
		t.Errorf("collapseNewlines = %q", got)
	}
}
