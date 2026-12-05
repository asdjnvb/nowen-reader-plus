package store

import (
	"sort"
	"testing"
)

// TestTagFiltersUseIntersection 多选标签必须是「交集」：只返回同时拥有全部所选标签的作品。
//
// 以前用 IN 是并集，勾选越多结果越多；现在应当逐步收窄到共同作品。
func TestTagFiltersUseIntersection(t *testing.T) {
	setupTestDB(t)
	for _, statement := range []string{
		`INSERT INTO "Library" ("id", "name", "rootPath", "type", "enabled") VALUES
		 ('lib-tag', 'TAG', '/tag', 'comic', 1)`,
		`INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId") VALUES
		 ('tag-a', 'a.cbz', 'A only', 'comic', 'lib-tag'),
		 ('tag-b', 'b.cbz', 'B only', 'comic', 'lib-tag'),
		 ('tag-ab', 'ab.cbz', 'A and B', 'comic', 'lib-tag'),
		 ('tag-abc', 'abc.cbz', 'A B C', 'comic', 'lib-tag')`,
		`INSERT INTO "Tag" ("id", "name") VALUES (1, '热血'), (2, '恋爱'), (3, '悬疑')`,
		`INSERT INTO "ComicTag" ("comicId", "tagId") VALUES
		 ('tag-a', 1),
		 ('tag-b', 2),
		 ('tag-ab', 1), ('tag-ab', 2),
		 ('tag-abc', 1), ('tag-abc', 2), ('tag-abc', 3)`,
	} {
		if _, err := db.Exec(statement); err != nil {
			t.Fatal(err)
		}
	}

	ids := func(t *testing.T, opts ComicListOptions) []string {
		t.Helper()
		result, err := GetAllComics(opts)
		if err != nil {
			t.Fatal(err)
		}
		out := make([]string, 0, len(result.Comics))
		for _, c := range result.Comics {
			out = append(out, c.ID)
		}
		sort.Strings(out)
		if result.Total != len(out) {
			t.Fatalf("total=%d but comics=%d", result.Total, len(out))
		}
		return out
	}

	t.Run("single tag keeps union behaviour", func(t *testing.T) {
		got := ids(t, ComicListOptions{Tags: []string{"热血"}, Page: 1, PageSize: 24})
		want := []string{"tag-a", "tag-ab", "tag-abc"}
		if !equalStrings(got, want) {
			t.Fatalf("single tag: got %v want %v", got, want)
		}
	})

	t.Run("two tags match only the shared works", func(t *testing.T) {
		got := ids(t, ComicListOptions{Tags: []string{"热血", "恋爱"}, Page: 1, PageSize: 24})
		want := []string{"tag-ab", "tag-abc"}
		if !equalStrings(got, want) {
			t.Fatalf("two tags: got %v want %v", got, want)
		}
	})

	t.Run("three tags narrow further", func(t *testing.T) {
		got := ids(t, ComicListOptions{Tags: []string{"热血", "恋爱", "悬疑"}, Page: 1, PageSize: 24})
		want := []string{"tag-abc"}
		if !equalStrings(got, want) {
			t.Fatalf("three tags: got %v want %v", got, want)
		}
	})

	t.Run("no work has every tag", func(t *testing.T) {
		got := ids(t, ComicListOptions{Tags: []string{"热血", "恋爱", "悬疑", "日常"}, Page: 1, PageSize: 24})
		if len(got) != 0 {
			t.Fatalf("expected no match, got %v", got)
		}
	})

	t.Run("duplicate tag names do not break the count", func(t *testing.T) {
		got := ids(t, ComicListOptions{Tags: []string{"热血", "热血", " 恋爱 "}, Page: 1, PageSize: 24})
		want := []string{"tag-ab", "tag-abc"}
		if !equalStrings(got, want) {
			t.Fatalf("duplicate tags: got %v want %v", got, want)
		}
	})

	t.Run("logical shelf uses intersection too", func(t *testing.T) {
		result, err := GetAllComicsShelfSafe(ComicListOptions{
			SeriesView: true,
			Tags:       []string{"热血", "恋爱"},
			Page:       1,
			PageSize:   24,
		})
		if err != nil {
			t.Fatal(err)
		}
		got := make([]string, 0, len(result.Comics))
		for _, c := range result.Comics {
			got = append(got, c.ID)
		}
		sort.Strings(got)
		want := []string{"tag-ab", "tag-abc"}
		if !equalStrings(got, want) {
			t.Fatalf("shelf: got %v want %v", got, want)
		}
	})
}

func equalStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
