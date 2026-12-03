package store

import (
	"testing"
	"time"
)

func TestAltCatalogPersistsPerSource(t *testing.T) {
	setupTestDB(t)
	key := "剑来|烽火戏诸侯"

	if err := SaveAltCatalog(key, []AltCatalogEntry{
		{InstanceID: "a", LatestChapter: "第一千二百章 收官", ChapterCount: 1200},
		{InstanceID: "b", LatestChapter: "第二十章 试探", ChapterCount: 20},
		// An empty latest chapter must not be stored: "unknown" is not "no chapters".
		{InstanceID: "c"},
	}); err != nil {
		t.Fatalf("save alt catalog: %v", err)
	}

	loaded := LoadAltCatalog(key, time.Hour)
	if len(loaded) != 2 {
		t.Fatalf("loaded %d entries, want 2: %+v", len(loaded), loaded)
	}
	if loaded["a"].LatestChapter != "第一千二百章 收官" || loaded["a"].ChapterCount != 1200 {
		t.Fatalf("entry a = %+v", loaded["a"])
	}
	if _, ok := loaded["c"]; ok {
		t.Fatal("an empty summary must not be cached")
	}
	if other := LoadAltCatalog("别的书|别人", time.Hour); len(other) != 0 {
		t.Fatalf("another work must not see these rows: %+v", other)
	}

	// A newer chapter overwrites the previous one instead of adding a row.
	if err := SaveAltCatalog(key, []AltCatalogEntry{
		{InstanceID: "a", LatestChapter: "第一千二百零一章 收网", ChapterCount: 1201},
	}); err != nil {
		t.Fatalf("update alt catalog: %v", err)
	}
	loaded = LoadAltCatalog(key, time.Hour)
	if loaded["a"].ChapterCount != 1201 {
		t.Fatalf("update did not overwrite: %+v", loaded["a"])
	}

	if err := ClearAltCatalog(key); err != nil {
		t.Fatalf("clear alt catalog: %v", err)
	}
	if left := LoadAltCatalog(key, time.Hour); len(left) != 0 {
		t.Fatalf("clear left %d rows", len(left))
	}
}

func TestAltCatalogRespectsTTL(t *testing.T) {
	setupTestDB(t)
	key := "剑来|烽火戏诸侯"
	stale := time.Now().Add(-3 * time.Hour).Format(time.RFC3339)
	if _, err := db.Exec(`
		INSERT INTO "OnlineAltCatalog" ("bookKey", "instanceId", "latestChapter", "chapterCount", "cachedAt")
		VALUES (?, 'a', '旧章', 10, ?)`, key, stale); err != nil {
		t.Fatalf("seed stale row: %v", err)
	}
	if loaded := LoadAltCatalog(key, time.Hour); len(loaded) != 0 {
		t.Fatalf("a stale summary must be ignored: %+v", loaded)
	}
	if loaded := LoadAltCatalog(key, 4*time.Hour); len(loaded) != 1 {
		t.Fatalf("a longer ttl should accept the row: %+v", loaded)
	}
	// ttl 0 is what the switch-source panel uses: no time-based expiry at all,
	// the row lives until the book is deleted or the source is switched.
	if loaded := LoadAltCatalog(key, 0); len(loaded) != 1 {
		t.Fatalf("ttl 0 must not filter by age: %+v", loaded)
	}
}
