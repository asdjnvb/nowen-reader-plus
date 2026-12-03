package store

import "testing"

func TestOnlineLibraryShelf(t *testing.T) {
	setupTestDB(t)

	const id = "online:test-instance:https%3A%2F%2Fexample.com%2Fbook"
	if err := UpsertOnlineComic(id, "测试在线书", "测试在线书", "作者", "简介", "", "novel", "测试源", 12); err != nil {
		t.Fatalf("upsert online comic: %v", err)
	}

	if in, err := OnlineComicInLibrary(id); err != nil || in {
		t.Fatalf("new online book should not be on shelf: in=%v err=%v", in, err)
	}

	if err := SetOnlineComicInLibrary(id, true); err != nil {
		t.Fatalf("add to online library: %v", err)
	}
	if in, err := OnlineComicInLibrary(id); err != nil || !in {
		t.Fatalf("online book should be on shelf: in=%v err=%v", in, err)
	}

	status, err := OnlineLibraryStatus([]string{id, "missing"})
	if err != nil || !status[id] || status["missing"] {
		t.Fatalf("unexpected status: %+v err=%v", status, err)
	}
	if count, err := CountOnlineLibraryComics(); err != nil || count != 1 {
		t.Fatalf("count = %d err=%v", count, err)
	}

	shelf, err := GetAllComics(ComicListOptions{ContentType: "online", Page: 1, PageSize: 10})
	if err != nil || shelf.Total != 1 || len(shelf.Comics) != 1 {
		t.Fatalf("online shelf = %+v err=%v", shelf, err)
	}
	physical, err := GetAllComics(ComicListOptions{Page: 1, PageSize: 10})
	if err != nil || physical.Total != 0 {
		t.Fatalf("online book leaked into physical shelf: %+v err=%v", physical, err)
	}

	if err := SetOnlineComicInLibrary(id, false); err != nil {
		t.Fatalf("remove from online library: %v", err)
	}
	if count, err := CountOnlineLibraryComics(); err != nil || count != 0 {
		t.Fatalf("count after remove = %d err=%v", count, err)
	}
}

func TestOnlineMetaSnapshotAndCoverCache(t *testing.T) {
	setupTestDB(t)

	const id = "online:meta-instance:ref"
	if err := UpsertOnlineComic(id, "缓存书", "缓存书", "作者", "旧简介", "", "novel", "测试源", 3); err != nil {
		t.Fatalf("upsert online comic: %v", err)
	}
	if meta, err := LoadOnlineMeta(id); err != nil || meta != nil {
		t.Fatalf("fresh row should have no snapshot: meta=%+v err=%v", meta, err)
	}

	snapshot := OnlineMeta{
		InstanceID:   "meta-instance",
		InstanceName: "测试源",
		Ref:          "ref",
		Title:        "缓存书",
		Author:       "作者",
		Description:  "抓取到的简介",
		ChapterCount: 42,
		CachedAt:     "2026-12-03T00:00:00Z",
	}
	if err := SaveOnlineMeta(id, snapshot); err != nil {
		t.Fatalf("save meta: %v", err)
	}
	loaded, err := LoadOnlineMeta(id)
	if err != nil || loaded == nil || loaded.Description != "抓取到的简介" || loaded.ChapterCount != 42 {
		t.Fatalf("load meta = %+v err=%v", loaded, err)
	}

	if err := UpdateOnlineComicDetails(id, "缓存书", "作者", "新简介", "", 42); err != nil {
		t.Fatalf("update details: %v", err)
	}
	comic, err := GetComicByID(id)
	if err != nil || comic == nil || comic.Description != "新简介" || comic.PageCount != 42 {
		t.Fatalf("comic after update = %+v err=%v", comic, err)
	}

	jpeg := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46}
	if _, err := SaveOnlineCover(id, jpeg); err != nil {
		t.Fatalf("save cover: %v", err)
	}
	data, mediaType, ok := LoadOnlineCover(id)
	if !ok || mediaType != "image/jpeg" || len(data) != len(jpeg) {
		t.Fatalf("load cover ok=%v media=%s len=%d", ok, mediaType, len(data))
	}
	if !HasOnlineCover(id) {
		t.Fatal("HasOnlineCover should report the mirrored cover")
	}
}
