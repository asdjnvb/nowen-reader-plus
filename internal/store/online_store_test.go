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
