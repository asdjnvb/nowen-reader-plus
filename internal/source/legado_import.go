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
