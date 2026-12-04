package store

import "testing"

func TestAuthorAndGenreFilters(t *testing.T) {
	setupTestDB(t)
	for _, statement := range []string{
		`INSERT INTO "Library" ("id", "name", "rootPath", "type", "enabled") VALUES
		 ('lib-ag', 'AG', '/ag', 'comic', 1)`,
		`INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "author", "genre") VALUES
		 ('ag-1', '1.cbz', 'A', 'comic', 'lib-ag', '愤怒的香蕉', '悬疑, 犯罪'),
		 ('ag-2', '2.cbz', 'B', 'comic', 'lib-ag', '作者：天蚕土豆', '奇幻'),
		 ('ag-3', '3.cbz', 'C', 'comic', 'lib-ag', '忘语', '悬疑')`,
	} {
		if _, err := db.Exec(statement); err != nil {
			t.Fatal(err)
		}
	}

	t.Run("author filter strips baked-in label", func(t *testing.T) {
		result, err := GetAllComics(ComicListOptions{Author: "天蚕土豆", Page: 1, PageSize: 24})
		if err != nil {
			t.Fatal(err)
		}
		if result.Total != 1 || len(result.Comics) != 1 || result.Comics[0].ID != "ag-2" {
			t.Fatalf("expected only ag-2, got total=%d comics=%v", result.Total, result.Comics)
		}
	})

	t.Run("author filter matches plain name", func(t *testing.T) {
		result, err := GetAllComics(ComicListOptions{Author: "愤怒的香蕉", Page: 1, PageSize: 24})
		if err != nil {
			t.Fatal(err)
		}
		if result.Total != 1 || len(result.Comics) != 1 || result.Comics[0].ID != "ag-1" {
			t.Fatalf("expected only ag-1, got total=%d comics=%v", result.Total, result.Comics)
		}
	})

	t.Run("genre filter matches tokens", func(t *testing.T) {
		result, err := GetAllComics(ComicListOptions{Genre: "悬疑", Page: 1, PageSize: 24})
		if err != nil {
			t.Fatal(err)
		}
		if result.Total != 2 || len(result.Comics) != 2 {
			t.Fatalf("expected 2 comics, got total=%d comics=%v", result.Total, result.Comics)
		}
	})

	t.Run("genre filter does not match partial token", func(t *testing.T) {
		result, err := GetAllComics(ComicListOptions{Genre: "疑", Page: 1, PageSize: 24})
		if err != nil {
			t.Fatal(err)
		}
		if result.Total != 0 {
			t.Fatalf("expected no match for partial genre token, got total=%d", result.Total)
		}
	})

	t.Run("genre filter works on logical shelf", func(t *testing.T) {
		result, err := GetAllComicsShelfSafe(ComicListOptions{SeriesView: true, Genre: "奇幻", Page: 1, PageSize: 24})
		if err != nil {
			t.Fatal(err)
		}
		if result.Total != 1 || len(result.Comics) != 1 || result.Comics[0].ID != "ag-2" {
			t.Fatalf("expected only ag-2, got total=%d comics=%v", result.Total, result.Comics)
		}
	})
}
