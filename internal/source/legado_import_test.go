package source

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestParseLegadoSources(t *testing.T) {
	single := `{"bookSourceName":"单源","bookSourceUrl":"https://a.example","bookSourceType":0,"enabled":true}`
	books, err := parseLegadoSources([]byte(single))
	if err != nil || len(books) != 1 || books[0].BookSourceName != "单源" {
		t.Fatalf("single: %v %+v", err, books)
	}

	array := `[{"bookSourceName":"甲","bookSourceUrl":"https://a.example"},{"bookSourceName":"乙","bookSourceUrl":"https://b.example"}]`
	books, err = parseLegadoSources([]byte(array))
	if err != nil || len(books) != 2 {
		t.Fatalf("array: %v %+v", err, books)
	}

	jsonl := single + "\n" + `{"bookSourceName":"双源","bookSourceUrl":"https://b.example"}`
	books, err = parseLegadoSources([]byte(jsonl))
	if err != nil || len(books) != 2 {
		t.Fatalf("jsonl: %v %+v", err, books)
	}
}

func TestParseExploreURL(t *testing.T) {
	jsonArray := `[{"title":"榜单","url":"https://a.example/rank"},{"title":"分类","url":"https://a.example/cat"}]`
	categories, err := ParseExploreURL(jsonArray)
	if err != nil || len(categories) != 2 || categories[0].Title != "榜单" {
		t.Fatalf("json exploreUrl: %v %+v", err, categories)
	}

	lines := "榜单,https://a.example/rank\n分类,https://a.example/cat"
	categories, err = ParseExploreURL(lines)
	if err != nil || len(categories) != 2 || categories[1].URL != "https://a.example/cat" {
		t.Fatalf("line exploreUrl: %v %+v", err, categories)
	}
}

func TestLegadoAggregateFields(t *testing.T) {
	// Unknown fields must survive a round-trip.
	raw := `{"bookSourceName":"源","bookSourceUrl":"https://a.example","customField":"keep-me"}`
	var book LegadoSource
	if err := json.Unmarshal([]byte(raw), &book); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if book.Extra["customField"] != "keep-me" {
		t.Fatalf("extra not kept: %+v", book.Extra)
	}
	encoded, err := json.Marshal(book)
	if err != nil || !strings.Contains(string(encoded), "keep-me") {
		t.Fatalf("re-encode lost extra: %s %v", encoded, err)
	}
}
