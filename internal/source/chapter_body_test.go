package source

import (
	"strings"
	"testing"
)

func TestCleanChapterBodyDropsHeadingParagraph(t *testing.T) {
	body := `<div class="con">

<p>第1章 林动</p><p>“唔。”</p><p>当林动费尽所有的力气睁开眼时……</p>

</div>`
	got := CleanChapterBody(body, "第1章 林动")
	if strings.Contains(got, "第1章 林动") {
		t.Fatalf("duplicated heading survived: %q", got)
	}
	if !strings.Contains(got, "“唔。”") || !strings.Contains(got, "睁开眼时") {
		t.Fatalf("prose was lost: %q", got)
	}
}

func TestCleanChapterBodyTrimsHeadingGluedToFirstSentence(t *testing.T) {
	body := `<div class="con"><p>第1章 楔子 繁华过眼开一季咔嚓……砰——</p><p>火焰燃烧着。</p></div>`
	got := CleanChapterBody(body, "第1章 楔子 繁华过眼开一季")
	if strings.Contains(got, "繁华过眼开一季") {
		t.Fatalf("heading prefix survived: %q", got)
	}
	if !strings.Contains(got, "咔嚓……砰——") {
		t.Fatalf("first sentence was cut away: %q", got)
	}
}

func TestCleanChapterBodyMatchesChineseNumeralHeading(t *testing.T) {
	body := `<p>第一章 陨落的天才</p><p>“斗之力，三段！”</p>`
	got := CleanChapterBody(body, "第1章 陨落的天才")
	if strings.Contains(got, "陨落的天才") {
		t.Fatalf("heading spelled with Chinese numeral survived: %q", got)
	}
	if !strings.Contains(got, "斗之力，三段") {
		t.Fatalf("prose was lost: %q", got)
	}
}

func TestCleanChapterBodyDropsHeadingOnlyLineWithDifferentNumber(t *testing.T) {
	body := `<p>第十章 转折</p><p>正文开始。</p>`
	got := CleanChapterBody(body, "第10章 完全不同的标题")
	if strings.Contains(got, "转折") {
		t.Fatalf("bare heading line survived: %q", got)
	}
	if !strings.Contains(got, "正文开始") {
		t.Fatalf("prose was lost: %q", got)
	}
}

func TestCleanChapterBodyRemovesScriptJunk(t *testing.T) {
	body := `<p>谢谢了！</p>
	window.fkp = "d2luZG93Lm9ua2V5Zm9jdXMoImpZbVhOWHFsYnljQng0NTNPcCtvUmV2WVg5NU8vZU8yYnp1RUd4cHM0R2pialpCd3BwV0NOUjI3WmRnNEhLaUdEN21yY0hrbnJncmVzQTZSYkgzRWJwQU9JcHNaM2NuSHM1Yno0cmtpL3dLbzVYaWF1T0V3Q0tuSERsWDQ4akpNIiwgMTYzMjI3OTEyMyk=";`
	got := CleanChapterBody(body, "上架感言")
	if strings.Contains(got, "window.fkp") || strings.Contains(got, "d2luZG93") {
		t.Fatalf("script junk survived: %q", got)
	}
	if !strings.Contains(got, "谢谢了") {
		t.Fatalf("prose was lost: %q", got)
	}
}

func TestCleanChapterBodyKeepsBodyWithoutHeading(t *testing.T) {
	body := `<p>月如银盘，漫天繁星。</p><p>山崖之颠……</p>`
	got := CleanChapterBody(body, "第2章 斗气大陆")
	if got != body {
		t.Fatalf("body without heading was modified: %q", got)
	}
}

func TestCleanChapterBodyNeverReturnsEmpty(t *testing.T) {
	body := `<p>第1章 林动</p>`
	got := CleanChapterBody(body, "第1章 林动")
	if strings.TrimSpace(got) == "" {
		t.Fatal("cleaner emptied the chapter, the reader would show a blank page")
	}
}

func TestCleanChapterBodyPlainText(t *testing.T) {
	body := "第3章 诗与棋\n时间流逝。\n转眼间，来到这个古代，已经三个月了。"
	got := CleanChapterBody(body, "第3章 诗与棋")
	if strings.Contains(got, "第3章") {
		t.Fatalf("heading survived in plain text: %q", got)
	}
	if !strings.Contains(got, "时间流逝") {
		t.Fatalf("prose was lost: %q", got)
	}

	glued := "第3章 诗与棋时间流逝。\n转眼间。"
	got = CleanChapterBody(glued, "第3章 诗与棋")
	if strings.Contains(got, "诗与棋") {
		t.Fatalf("glued heading survived in plain text: %q", got)
	}
	if !strings.Contains(got, "时间流逝") || !strings.Contains(got, "转眼间") {
		t.Fatalf("prose was lost: %q", got)
	}
}
