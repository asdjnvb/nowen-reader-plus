package store

import "testing"

func facetNames(items []FacetItem) map[string]int {
	out := make(map[string]int, len(items))
	for _, item := range items {
		out[item.Name] = item.Count
	}
	return out
}

func seedFacetFixture(t *testing.T) {
	t.Helper()
	setupTestDB(t)

	if _, err := db.Exec(`INSERT INTO "Category" ("name", "slug") VALUES ('漫画', 'comic'), ('小说', 'novel')`); err != nil {
		t.Fatalf("insert categories failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "publisher") VALUES
		('c-1', '1.cbz', '一', 'comic', 'lib-1', '集英社'),
		('c-2', '2.cbz', '二', 'comic', 'lib-1', '讲谈社'),
		('c-3', '3.cbz', '三', 'comic', 'lib-1', ''),
		('n-1', '4.epub', '四', 'novel', 'lib-1', '角川')`); err != nil {
		t.Fatalf("insert comics failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "ComicCategory" ("comicId", "categoryId")
		SELECT 'c-1', "id" FROM "Category" WHERE "slug" = 'comic'
		UNION ALL SELECT 'c-3', "id" FROM "Category" WHERE "slug" = 'comic'
		UNION ALL SELECT 'n-1', "id" FROM "Category" WHERE "slug" = 'novel'`); err != nil {
		t.Fatalf("insert comic categories failed: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO "Tag" ("name") VALUES ('Action'), ('Fantasy'), ('Romance')`); err != nil {
		t.Fatalf("insert tags failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "ComicTag" ("comicId", "tagId")
		SELECT 'c-1', "id" FROM "Tag" WHERE "name" = 'Action'
		UNION ALL SELECT 'c-1', "id" FROM "Tag" WHERE "name" = 'Fantasy'
		UNION ALL SELECT 'c-2', "id" FROM "Tag" WHERE "name" = 'Fantasy'
		UNION ALL SELECT 'c-2', "id" FROM "Tag" WHERE "name" = 'Romance'
		UNION ALL SELECT 'n-1', "id" FROM "Tag" WHERE "name" = 'Romance'`); err != nil {
		t.Fatalf("insert comic tags failed: %v", err)
	}
}

func TestLibraryFacetsUnfiltered(t *testing.T) {
	seedFacetFixture(t)

	facets, err := GetLibraryFacets(ComicListOptions{})
	if err != nil {
		t.Fatalf("GetLibraryFacets failed: %v", err)
	}

	tags := facetNames(facets.Tags)
	for name, want := range map[string]int{"Action": 1, "Fantasy": 2, "Romance": 2} {
		if tags[name] != want {
			t.Fatalf("tag %q count = %d, want %d (all=%v)", name, tags[name], want, tags)
		}
	}

	pubs := facetNames(facets.Publishers)
	if len(pubs) != 3 {
		t.Fatalf("publishers = %v, want 3 non-empty values", pubs)
	}
	if _, ok := pubs[""]; ok {
		t.Fatal("blank publisher must not become a facet option")
	}
	if pubs["集英社"] != 1 || pubs["角川"] != 1 {
		t.Fatalf("publisher counts wrong: %v", pubs)
	}
}

func TestLibraryFacetsNarrowsByCategory(t *testing.T) {
	seedFacetFixture(t)

	facets, err := GetLibraryFacets(ComicListOptions{Category: "comic"})
	if err != nil {
		t.Fatalf("GetLibraryFacets failed: %v", err)
	}

	tags := facetNames(facets.Tags)
	// c-2（Fantasy/Romance）不属于「漫画」分类，所以 Romance 不该出现在该分类的标签候选里。
	if _, ok := tags["Romance"]; ok {
		t.Fatalf("tag of an unrelated comic must be excluded, got %v", tags)
	}
	if len(tags) != 2 || tags["Action"] != 1 || tags["Fantasy"] != 1 {
		t.Fatalf("comic category tags = %v, want Action/Fantasy only", tags)
	}

	pubs := facetNames(facets.Publishers)
	if _, ok := pubs["角川"]; ok {
		t.Fatalf("novel-only publisher must be excluded, got %v", pubs)
	}
	if _, ok := pubs["讲谈社"]; ok {
		t.Fatalf("publisher of an unclassified comic must be excluded, got %v", pubs)
	}
	if len(pubs) != 1 || pubs["集英社"] != 1 {
		t.Fatalf("comic category publishers = %v, want only 集英社", pubs)
	}
}

func TestLibraryFacetsExcludesOwnDimension(t *testing.T) {
	seedFacetFixture(t)

	// 选中一个标签后，标签维度的候选值不应被自身收窄（否则无法替换成别的标签），
	// 但原作维度必须跟着收窄。
	facets, err := GetLibraryFacets(ComicListOptions{Tags: []string{"Action"}})
	if err != nil {
		t.Fatalf("GetLibraryFacets failed: %v", err)
	}

	tags := facetNames(facets.Tags)
	if len(tags) != 3 {
		t.Fatalf("tag options must ignore selected tags, got %v", tags)
	}

	pubs := facetNames(facets.Publishers)
	if len(pubs) != 1 || pubs["集英社"] != 1 {
		t.Fatalf("publisher options must follow selected tags, got %v", pubs)
	}

	// 选中原作后同理：原作候选值不被自身收窄，标签候选值跟着收窄。
	facets, err = GetLibraryFacets(ComicListOptions{Publisher: "讲谈社"})
	if err != nil {
		t.Fatalf("GetLibraryFacets failed: %v", err)
	}
	pubs = facetNames(facets.Publishers)
	if len(pubs) != 3 {
		t.Fatalf("publisher options must ignore selected publisher, got %v", pubs)
	}
	tags = facetNames(facets.Tags)
	if len(tags) != 2 || tags["Fantasy"] != 1 || tags["Romance"] != 1 {
		t.Fatalf("tag options must follow selected publisher, got %v", tags)
	}
}
