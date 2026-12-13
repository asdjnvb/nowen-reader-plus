package store

import (
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/model"
)

// 「跳过元数据刮削」标记需要能落库、能读回，并只影响被标记的书库。
func TestLibrarySkipScrapeFlag(t *testing.T) {
	setupTestDB(t)

	mk := func(id, name, rootPath string, skip bool) *model.Library {
		lib := &model.Library{
			ID:            id,
			Name:          name,
			Type:          "comic",
			RootPath:      rootPath,
			Enabled:       true,
			DefaultAccess: "private",
			ScanEnabled:   true,
			SkipScrape:    skip,
		}
		if err := CreateLibrary(lib); err != nil {
			t.Fatalf("create library %s: %v", id, err)
		}
		return lib
	}

	mk("lib_src", "来源库", "/tmp/src", false)
	mk("lib_done", "已整理库", "/tmp/done", true)

	skipped, err := GetScrapeSkippedLibraryIDs()
	if err != nil {
		t.Fatalf("get skipped ids: %v", err)
	}
	if len(skipped) != 1 || !skipped["lib_done"] {
		t.Fatalf("unexpected skipped set: %v", skipped)
	}

	loaded, err := GetLibraryByID("lib_done")
	if err != nil || loaded == nil {
		t.Fatalf("load library: %v", err)
	}
	if !loaded.SkipScrape {
		t.Fatalf("skipScrape not persisted on create")
	}

	// 关掉开关后应从集合里移除
	loaded.SkipScrape = false
	if err := UpdateLibrary(loaded); err != nil {
		t.Fatalf("update library: %v", err)
	}
	skipped, _ = GetScrapeSkippedLibraryIDs()
	if len(skipped) != 0 {
		t.Fatalf("expected empty skipped set after toggle off, got %v", skipped)
	}
}
