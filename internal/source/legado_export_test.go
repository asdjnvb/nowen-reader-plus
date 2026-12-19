package source

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestExportLegadoSourcesRoundTripAndFilter(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	instances = nil
	t.Cleanup(func() { instances = nil })

	// Source A: full rules with an unknown field, grouped "小说".
	rawA := `{"bookSourceName":"旧名A","bookSourceUrl":"https://a.example","bookSourceGroup":"小说,精品","bookSourceType":0,"enabled":true,"searchUrl":"/s?q={{key}}","ruleSearch":{"bookList":".book"},"customField":"keep-me"}`
	// Source B: grouped "漫画", currently disabled.
	rawB := `{"bookSourceName":"名B","bookSourceUrl":"https://b.example","bookSourceGroup":"漫画","enabled":true}`
	// Source C: no group.
	rawC := `{"bookSourceName":"名C","bookSourceUrl":"https://c.example","enabled":true}`

	// Import through the real path so top-level fields mirror production.
	payload := "[" + strings.Join([]string{rawA, rawB, rawC}, ",") + "]"
	if _, err := ImportLegadoJSON([]byte(payload)); err != nil {
		t.Fatalf("import: %v", err)
	}
	// Reflect UI edits: rename A, disable B, set C's group. The export must use
	// these current values, not the stale ones inside legadoJson.
	all, err := ListInstances()
	if err != nil {
		t.Fatalf("list: %v", err)
	}
	byURL := map[string]Instance{}
	for _, in := range all {
		byURL[strings.TrimRight(in.BaseURL, "/")] = in
	}
	a := byURL["https://a.example"]
	a.Name = "新名A"
	if _, err := SaveInstance(a); err != nil {
		t.Fatal(err)
	}
	b := byURL["https://b.example"]
	b.Enabled = false
	if _, err := SaveInstance(b); err != nil {
		t.Fatal(err)
	}

	// Export all: three sources.
	got, err := ExportLegadoSources("")
	if err != nil {
		t.Fatalf("export all: %v", err)
	}
	if len(got) != 3 {
		t.Fatalf("expected 3 sources, got %d", len(got))
	}
	// Find A and verify current name + preserved rules + unknown field.
	var foundA LegadoSource
	for _, s := range got {
		if s.BookSourceURL == "https://a.example" {
			foundA = s
		}
	}
	if foundA.BookSourceName != "新名A" {
		t.Errorf("A name not overlaid: %q", foundA.BookSourceName)
	}
	if foundA.SearchURL != "/s?q={{key}}" || foundA.RuleSearch.BookList != ".book" {
		t.Errorf("A rules lost: %+v", foundA)
	}
	if foundA.Extra["customField"] != "keep-me" {
		t.Errorf("A unknown field lost: %+v", foundA.Extra)
	}
	// B exported as disabled.
	for _, s := range got {
		if s.BookSourceURL == "https://b.example" && s.Enabled {
			t.Errorf("B should export disabled: %+v", s)
		}
	}

	// Group filter "小说": only A, with group as the app's single bucket.
	novel, err := ExportLegadoSources("小说")
	if err != nil {
		t.Fatal(err)
	}
	if len(novel) != 1 || novel[0].BookSourceURL != "https://a.example" {
		t.Fatalf("group 小说 filter: %+v", novel)
	}
	if novel[0].BookSourceGroup != "小说" {
		t.Errorf("group should be current bucket: %q", novel[0].BookSourceGroup)
	}

	// Ungrouped filter: only C has no group (A→小说, B→漫画 from their
	// legadoJson bookSourceGroup during import).
	ungrouped, err := ExportLegadoSources(UngroupedFilter)
	if err != nil {
		t.Fatal(err)
	}
	if len(ungrouped) != 1 || ungrouped[0].BookSourceURL != "https://c.example" {
		t.Fatalf("expected 1 ungrouped (C), got %d: %+v", len(ungrouped), ungrouped)
	}

	// The exported array must be valid Legado JSON (array of objects).
	encoded, err := json.Marshal(got)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	var decoded []map[string]interface{}
	if err := json.Unmarshal(encoded, &decoded); err != nil || len(decoded) != 3 {
		t.Fatalf("not a valid legado array: %v (%s)", err, encoded)
	}
}
