package store

import "testing"

// insertTagFixture 建一条漫画 + 一条标签并建立关联，便于验证合并行为。
func insertTagFixture(t *testing.T, comicID, tagName string) {
	t.Helper()
	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "relativePath")
		VALUES (?, ?, ?, 'comic', 'lib-1', ?)`, comicID, comicID+".cbz", comicID, comicID+".cbz"); err != nil {
		t.Fatalf("insert comic failed: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO "Tag" ("name", "color") VALUES (?, '')`, tagName); err != nil {
		t.Fatalf("insert tag failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "ComicTag" ("comicId", "tagId")
		SELECT ?, "id" FROM "Tag" WHERE "name" = ?`, comicID, tagName); err != nil {
		t.Fatalf("link tag failed: %v", err)
	}
}

func TestConvertTagScriptMergesTraditionalIntoSimplified(t *testing.T) {
	setupTestDB(t)

	insertTagFixture(t, "c-tra", "歷史")
	insertTagFixture(t, "c-simp", "历史")

	res, err := ConvertTagScript("t2s")
	if err != nil {
		t.Fatalf("ConvertTagScript failed: %v", err)
	}
	if res.Renamed != 1 || res.Merged != 1 {
		t.Fatalf("expect renamed=1 merged=1, got %+v", res)
	}

	rows, err := db.Query(`SELECT "name" FROM "Tag" ORDER BY "name"`)
	if err != nil {
		t.Fatalf("query tags failed: %v", err)
	}
	defer rows.Close()
	var names []string
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			t.Fatalf("scan tag failed: %v", err)
		}
		names = append(names, n)
	}
	if len(names) != 1 || names[0] != "历史" {
		t.Fatalf("tags should merge into single 历史, got %v", names)
	}

	// 两本漫画都应指向合并后的标签。
	var links int
	if err := db.QueryRow(`SELECT COUNT(*) FROM "ComicTag"`).Scan(&links); err != nil {
		t.Fatalf("count links failed: %v", err)
	}
	if links != 2 {
		t.Fatalf("both comics should keep the tag, got %d links", links)
	}
}

func TestConvertTagScriptOffIsNoop(t *testing.T) {
	setupTestDB(t)
	insertTagFixture(t, "c-keeptra", "戀愛")

	res, err := ConvertTagScript("off")
	if err != nil {
		t.Fatalf("ConvertTagScript(off) failed: %v", err)
	}
	if res.Renamed != 0 {
		t.Fatalf("off mode should not rename, got %+v", res)
	}

	var name string
	if err := db.QueryRow(`SELECT "name" FROM "Tag"`).Scan(&name); err != nil {
		t.Fatalf("query tag failed: %v", err)
	}
	if name != "戀愛" {
		t.Fatalf("off mode should keep original tag, got %q", name)
	}
}

func TestConvertTagScriptConvertsGenreFields(t *testing.T) {
	setupTestDB(t)

	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "relativePath", "genre")
		VALUES ('c-genre', 'g.cbz', 'g', 'comic', 'lib-1', 'g.cbz', '純愛, 巨乳')`); err != nil {
		t.Fatalf("insert comic failed: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO "ComicGroup" ("name", "genre") VALUES ('合集', '調教, 長篇')`); err != nil {
		t.Fatalf("insert group failed: %v", err)
	}

	res, err := ConvertTagScript("t2s")
	if err != nil {
		t.Fatalf("ConvertTagScript failed: %v", err)
	}
	if res.Genres != 2 {
		t.Fatalf("expect genres=2 (comic + group), got %+v", res)
	}

	var comicGenre, groupGenre string
	if err := db.QueryRow(`SELECT "genre" FROM "Comic" WHERE "id" = 'c-genre'`).Scan(&comicGenre); err != nil {
		t.Fatalf("query comic genre failed: %v", err)
	}
	if err := db.QueryRow(`SELECT "genre" FROM "ComicGroup" WHERE "name" = '合集'`).Scan(&groupGenre); err != nil {
		t.Fatalf("query group genre failed: %v", err)
	}
	if comicGenre != "纯爱, 巨乳" {
		t.Fatalf("comic genre should be converted, got %q", comicGenre)
	}
	if groupGenre != "调教, 长篇" {
		t.Fatalf("group genre should be converted, got %q", groupGenre)
	}
}

func TestNormalizeTagScriptFollowsConfig(t *testing.T) {
	// 默认配置为 off，应原样返回（仅去掉首尾空白）。
	if got := NormalizeTagScript("  純愛, 巨乳 "); got != "純愛, 巨乳" {
		t.Fatalf("off mode should keep original text, got %q", got)
	}
}

func TestAddTagsToComicKeepsTagsWhenOff(t *testing.T) {
	setupTestDB(t)
	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "relativePath")
		VALUES ('c-add', 'a.cbz', 'a', 'comic', 'lib-1', 'a.cbz')`); err != nil {
		t.Fatalf("insert comic failed: %v", err)
	}
	// 站点配置默认 off，写入时应保持原字形。
	if err := AddTagsToComic("c-add", []string{"科幻", "戀愛"}); err != nil {
		t.Fatalf("AddTagsToComic failed: %v", err)
	}
	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM "Tag"`).Scan(&count); err != nil {
		t.Fatalf("count tags failed: %v", err)
	}
	if count != 2 {
		t.Fatalf("expect 2 tags, got %d", count)
	}
}
