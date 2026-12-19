package source

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

// ImportLegadoResult summarizes a bulk import.
type ImportLegadoResult struct {
	Imported []Instance `json:"imported"`
	Skipped  []string   `json:"skipped"`
	Errors   []string   `json:"errors"`
}

// parseLegadoSources parses a pasted/uploaded payload that may be:
//   - a single book source JSON object
//   - a JSON array of book sources
//   - a JSONL / newline-separated list of objects
func parseLegadoSources(payload []byte) ([]LegadoSource, error) {
	trimmed := bytes.TrimSpace(payload)
	if len(trimmed) == 0 {
		return nil, fmt.Errorf("empty payload")
	}
	decoder := json.NewDecoder(bytes.NewReader(trimmed))
	var sources []LegadoSource
	// Try an array first.
	if trimmed[0] == '[' {
		if err := json.Unmarshal(trimmed, &sources); err != nil {
			return nil, fmt.Errorf("parse source array: %w", err)
		}
		return sources, nil
	}
	// Otherwise decode a stream of JSON objects (one per line or concatenated).
	for decoder.More() {
		var book LegadoSource
		if err := decoder.Decode(&book); err != nil {
			return nil, fmt.Errorf("parse source object: %w", err)
		}
		sources = append(sources, book)
	}
	if len(sources) == 0 {
		return nil, fmt.Errorf("no book sources found")
	}
	return sources, nil
}

// ImportLegadoJSON validates and saves book sources, skipping duplicates by
// bookSourceUrl and sources that are missing required fields.
func ImportLegadoJSON(payload []byte) (ImportLegadoResult, error) {
	result := ImportLegadoResult{}
	books, err := parseLegadoSources(payload)
	if err != nil {
		return result, err
	}
	existing, err := ListInstances()
	if err != nil {
		return result, err
	}
	seen := map[string]bool{}
	for _, instance := range existing {
		if instance.Provider == "legado" {
			seen[strings.TrimRight(instance.BaseURL, "/")] = true
		}
	}
	for _, book := range books {
		name := strings.TrimSpace(book.BookSourceName)
		baseURL := strings.TrimSpace(book.BookSourceURL)
		if name == "" || baseURL == "" {
			result.Errors = append(result.Errors, fmt.Sprintf("source %q missing name or bookSourceUrl", name))
			continue
		}
		key := strings.TrimRight(baseURL, "/")
		if seen[key] {
			result.Skipped = append(result.Skipped, name)
			continue
		}
		raw, err := json.Marshal(book)
		if err != nil {
			result.Errors = append(result.Errors, fmt.Sprintf("%s: %v", name, err))
			continue
		}
		instance := Instance{
			Provider: "legado",
			Name:     name,
			BaseURL:  baseURL,
			Enabled:  book.Enabled,
			Adult:    isAdultBookSource(book),
			Group:    legadoGroup(book.BookSourceGroup),
			Options:  map[string]string{"legadoJson": string(raw)},
		}
		saved, err := SaveInstance(instance)
		if err != nil {
			result.Errors = append(result.Errors, fmt.Sprintf("%s: %v", name, err))
			continue
		}
		seen[key] = true
		result.Imported = append(result.Imported, saved)
	}
	return result, nil
}

// legadoGroup turns legado's comma separated bookSourceGroup into the single
// bucket this app uses: "小说, 精品" becomes "小说". Empty stays empty so the
// source shows up under "未分组" instead of a bogus group.
func legadoGroup(raw string) string {
	parts := strings.FieldsFunc(raw, func(r rune) bool {
		switch r {
		case ',', '，', ';', '；', '|', '/':
			return true
		}
		return false
	})
	for _, part := range parts {
		value := strings.TrimSpace(part)
		if value == "" {
			continue
		}
		if runes := []rune(value); len(runes) > 20 {
			value = string(runes[:20])
		}
		return value
	}
	return ""
}

// BackfillGroups restores groups from the stored legado JSON. Older imports
// only looked at bookSourceGroup to flag adult sources, so every upgraded
// library showed up as "未分组" and the group pickers had nothing to offer.
func BackfillGroups() (int, error) {
	instances, err := ListInstances()
	if err != nil {
		return 0, err
	}
	updated := 0
	for _, instance := range instances {
		if strings.TrimSpace(instance.Group) != "" {
			continue
		}
		raw := ""
		if instance.Options != nil {
			raw = instance.Options["legadoJson"]
		}
		if raw == "" {
			continue
		}
		var book LegadoSource
		if err := json.Unmarshal([]byte(raw), &book); err != nil {
			continue
		}
		group := legadoGroup(book.BookSourceGroup)
		if group == "" {
			continue
		}
		instance.Group = group
		if _, err := SaveInstance(instance); err != nil {
			continue
		}
		updated++
	}
	return updated, nil
}

func isAdultBookSource(book LegadoSource) bool {
	group := strings.ToLower(book.BookSourceGroup)
	for _, marker := range []string{"成人", "r18", "nsfw", "成人向", "18+"} {
		if strings.Contains(group, marker) {
			return true
		}
	}
	comment := strings.ToLower(book.BookSourceComment)
	for _, marker := range []string{"成人", "r18", "nsfw"} {
		if strings.Contains(comment, marker) {
			return true
		}
	}
	return false
}

// FetchLegadoSubscription downloads a book-source subscription URL and imports
// all sources it contains. Subscriptions are plain text/JSON lists.
func FetchLegadoSubscription(ctx context.Context, rawURL string) (ImportLegadoResult, error) {
	data, _, err := Fetch(ctx, rawURL, rawURL, DefaultMaxPageBytes)
	if err != nil {
		return ImportLegadoResult{}, err
	}
	return ImportLegadoJSON(data)
}

// ExportLegadoSources is the inverse of ImportLegadoJSON. It rebuilds the
// original Legado book-source JSON for every configured legado instance, so the
// result can be re-imported here or pasted straight into 开源阅读. The stored
// legadoJson is the source of truth for all rules; the top-level instance fields
// (name/url/enabled/group) are overlaid because they can be edited separately
// in the UI and must be reflected in the export.
//
// groupFilter matches an instance's current group. An empty string exports all.
// UngroupedFilter exports only the sources with no group.
func ExportLegadoSources(groupFilter string) ([]LegadoSource, error) {
	instances, err := ListInstances()
	if err != nil {
		return nil, err
	}
	result := make([]LegadoSource, 0, len(instances))
	for _, instance := range instances {
		if instance.Provider != "legado" {
			continue
		}
		if groupFilter != "" {
			if groupFilter == UngroupedFilter {
				if strings.TrimSpace(instance.Group) != "" {
					continue
				}
			} else if instance.Group != groupFilter {
				continue
			}
		}
		raw := ""
		if instance.Options != nil {
			raw = instance.Options["legadoJson"]
		}
		var book LegadoSource
		if strings.TrimSpace(raw) != "" {
			if err := json.Unmarshal([]byte(raw), &book); err != nil {
				// A malformed stored rule should not abort the whole export. Fall
				// back to a minimal source built from the instance fields below.
				book = LegadoSource{}
			}
		}
		book.BookSourceName = instance.Name
		book.BookSourceURL = instance.BaseURL
		book.Enabled = instance.Enabled
		book.BookSourceGroup = instance.Group
		result = append(result, book)
	}
	return result, nil
}
