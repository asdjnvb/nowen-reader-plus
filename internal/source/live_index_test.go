package source

// Opt-in live check: run with NW_LIVE_INDEX=1. It replays the sources cached in
// .cache/sources.json that use index syntax in their table-of-contents rule and
// prints how many chapters each one yields. The same run against an older build
// is how the list-index change was validated in the field.

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

func TestLiveIndexSources(t *testing.T) {
	if os.Getenv("NW_LIVE_INDEX") == "" {
		t.Skip("set NW_LIVE_INDEX=1 to run the live source check")
	}
	raw, err := os.ReadFile("../../.cache/sources.json")
	if err != nil {
		t.Skipf("no cached sources: %v", err)
	}
	var instances []Instance
	if err := json.Unmarshal(raw, &instances); err != nil {
		t.Fatalf("decode instances: %v", err)
	}
	query := os.Getenv("NW_LIVE_QUERY")
	if query == "" {
		query = "剑来"
	}
	limit := 0
	for _, instance := range instances {
		if instance.Provider != "legado" || !instance.Enabled {
			continue
		}
		book, err := decodeLegadoSource(instance)
		if err != nil || !usesIndexRule(book) {
			continue
		}
		if limit >= 12 {
			break
		}
		limit++
		provider, err := newLegadoProvider(instance)
		if err != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
		start := time.Now()
		books, err := provider.Search(ctx, query, 1)
		if err != nil || len(books) == 0 {
			cancel()
			t.Logf("%-24s search=FAIL(%v)", instance.Name, err)
			continue
		}
		manifest, err := provider.Manifest(ctx, books[0].ID)
		cancel()
		chapters := 0
		if manifest != nil {
			chapters = len(manifest.Items)
		}
		t.Logf("%-24s chapters=%-5d first=%-20s %s (%v)",
			instance.Name, chapters, truncate(books[0].Title, 20), time.Since(start).Round(time.Second), err)
	}
}

func decodeLegadoSource(instance Instance) (*LegadoSource, error) {
	var book LegadoSource
	if err := json.Unmarshal([]byte(instance.Options["legadoJson"]), &book); err != nil {
		return nil, err
	}
	return &book, nil
}

// usesIndexRule reports whether the source's TOC rule relies on the ".N" /
// "[N]" list index.
func usesIndexRule(book *LegadoSource) bool {
	rules := []string{book.RuleToc.ChapterList, book.RuleToc.ChapterName, book.RuleToc.ChapterURL,
		book.RuleSearch.BookList, book.RuleContent.Content}
	for _, rule := range rules {
		for _, step := range strings.Split(rule, "@") {
			if base, _, ok := splitIndexStep(step); ok && base != "" {
				return true
			}
		}
	}
	return false
}

func truncate(value string, limit int) string {
	runes := []rune(value)
	if len(runes) <= limit {
		return value
	}
	return string(runes[:limit])
}
