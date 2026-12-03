package source

import (
	"strings"
	"testing"
)

// TestNewEvalContextAcceptsBOMPrefixedPage covers the "book title shows the
// site name" bug at its root: the source ships its pages with a UTF-8 BOM,
// TrimSpace keeps it, the document never looked like HTML, and every rule —
// including the title rule — silently returned empty.
func TestNewEvalContextAcceptsBOMPrefixedPage(t *testing.T) {
	page := "\ufeff<!DOCTYPE html><html><head><title>【超级淫乱系统】（142）_海棠书屋</title></head><body></body></html>"
	ctx := newEvalContext("text/html; charset=UTF-8", page, "https://example.com/")
	if ctx.htmlRoot == nil {
		t.Fatal("BOM-prefixed page was not parsed as HTML")
	}
	title := TrimTitleNoise(queryRule(`@css:title@text`, ctx).first())
	if title == "" {
		t.Fatal("title rule returned nothing for a BOM-prefixed page")
	}
	if !strings.Contains(title, "超级淫乱系统") {
		t.Fatalf("unexpected title %q", title)
	}
}
