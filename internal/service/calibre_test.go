package service

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

const testCalibreOPF = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0">
  <metadata>
    <dc:title>夜航西飞</dc:title>
    <dc:creator>某某作者</dc:creator>
    <dc:publisher>南海出版社</dc:publisher>
    <dc:language>zh</dc:language>
    <dc:date>2021-08-15</dc:date>
    <dc:subject>恋爱</dc:subject>
    <dc:subject>校园</dc:subject>
    <dc:description>一段关于飞行的故事</dc:description>
  </metadata>
</package>`

func setupCalibreFixture(t *testing.T) (root, work, comicPath, coverPath string) {
	t.Helper()
	root = t.TempDir()
	work = filepath.Join(root, "作者A", "夜航西飞 (2021)")
	if err := os.MkdirAll(work, 0o755); err != nil {
		t.Fatal(err)
	}
	comicPath = filepath.Join(work, "夜航西飞.cbz")
	coverPath = filepath.Join(work, "cover.jpg")
	for path, content := range map[string]string{
		filepath.Join(work, "metadata.opf"): testCalibreOPF,
		comicPath:                           "not-a-real-cbz",
		coverPath:                           "not-a-real-jpg",
	} {
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return root, work, comicPath, coverPath
}

func TestCalibreMetadataAndCover(t *testing.T) {
	_, _, comicPath, coverPath := setupCalibreFixture(t)

	meta := ReadCalibreMetadata(comicPath)
	if meta == nil {
		t.Fatal("未读取到 metadata.opf")
	}
	if meta.Title != "夜航西飞" || meta.Author != "某某作者" || meta.Publisher != "南海出版社" {
		t.Fatalf("OPF 基础字段解析错误: %+v", meta)
	}
	if meta.Year == nil || *meta.Year != 2021 {
		t.Fatalf("年份解析错误: %+v", meta.Year)
	}
	if meta.Genre != "恋爱, 校园" || meta.Description != "一段关于飞行的故事" {
		t.Fatalf("OPF 分类/简介解析错误: %+v", meta)
	}
	if got := FindCalibreCover(comicPath); got != coverPath {
		t.Fatalf("封面路径错误: got %q want %q", got, coverPath)
	}

	// 普通目录里恰好有 cover.jpg 时不应误用
	plainDir := t.TempDir()
	plainComic := filepath.Join(plainDir, "book.cbz")
	_ = os.WriteFile(plainComic, []byte("x"), 0o644)
	_ = os.WriteFile(filepath.Join(plainDir, "cover.jpg"), []byte("x"), 0o644)
	if got := FindCalibreCover(plainComic); got != "" {
		t.Fatalf("非 Calibre 目录不应使用 cover.jpg: %q", got)
	}
}

func TestWalkCalibreLibrary(t *testing.T) {
	root, work, _, _ := setupCalibreFixture(t)

	files, complete := walkCalibreLibrary("lib1", root, nil, nil, &store.PathIDIndex{})
	if !complete {
		t.Fatal("扫描未完成")
	}
	if len(files) != 1 {
		t.Fatalf("期望 1 条漫画记录，实际 %d 条", len(files))
	}
	if files[0].Title != "夜航西飞" {
		t.Fatalf("标题未取 OPF: %q", files[0].Title)
	}
	wantRel := filepath.ToSlash(filepath.Join("作者A", "夜航西飞 (2021)", "夜航西飞.cbz"))
	if files[0].Filename != wantRel {
		t.Fatalf("相对路径错误: got %q want %q", files[0].Filename, wantRel)
	}

	// 同一作品目录多文件时，标题追加卷名避免重名
	second := filepath.Join(work, "第02卷.cbz")
	if err := os.WriteFile(second, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	files, _ = walkCalibreLibrary("lib1", root, nil, nil, &store.PathIDIndex{})
	if len(files) != 2 {
		t.Fatalf("期望 2 条记录，实际 %d 条", len(files))
	}
	found := false
	for _, f := range files {
		if f.Title == "夜航西飞 - 第02卷" {
			found = true
		}
	}
	if !found {
		t.Fatalf("多文件标题未区分卷名: %+v", files)
	}
}

// Calibre 作品目录缺少 metadata.opf 时，入库必须回退到漫画包内元数据；
// 有 opf 时 opf 优先，不能被包内 ComicInfo.xml 覆盖。
func TestCalibreImportMetadataFallsBackToEmbedded(t *testing.T) {
	root := t.TempDir()
	work := filepath.Join(root, "作者B", "无OPF作品")
	if err := os.MkdirAll(work, 0o755); err != nil {
		t.Fatal(err)
	}
	writeTestZip(t, filepath.Join(work, "内嵌标题.cbz"), map[string]string{
		"001.jpg": "x",
		"ComicInfo.xml": `<ComicInfo>
			<Title>内嵌标题</Title>
			<Writer>内嵌作者</Writer>
			<Publisher>内嵌原作</Publisher>
			<Summary>内嵌简介</Summary>
			<Year>2019</Year>
		</ComicInfo>`,
	})

	files, complete := walkCalibreLibrary("lib1", root, nil, nil, &store.PathIDIndex{})
	if !complete || len(files) != 1 {
		t.Fatalf("Calibre 遍历结果异常: complete=%v files=%d", complete, len(files))
	}
	if files[0].Title != "无OPF作品" {
		t.Fatalf("无 opf 时标题应先取作品目录名: %q", files[0].Title)
	}

	items := []newComicRow{{
		ID: files[0].ID, Filename: files[0].Filename, Title: files[0].Title, FileSize: files[0].FileSize,
	}}
	meta := enrichNewImportsWithEmbeddedMetadata(items,
		map[string]string{files[0].ID: "lib1"},
		func(string) []string { return []string{root} })[files[0].ID]
	if meta == nil {
		t.Fatal("无 metadata.opf 时应回退到漫画内部元数据")
	}
	if meta.Author != "内嵌作者" || meta.Publisher != "内嵌原作" || meta.Description != "内嵌简介" {
		t.Fatalf("内嵌元数据字段未读到: %+v", meta)
	}
	if meta.Year == nil || *meta.Year != 2019 {
		t.Fatalf("内嵌年份未读到: %+v", meta.Year)
	}
	if items[0].Title != "内嵌标题" {
		t.Fatalf("无 opf 时标题应被内嵌元数据覆盖: %q", items[0].Title)
	}

	// 有 opf 时：opf 优先，包内元数据不得覆盖。
	if err := os.WriteFile(filepath.Join(work, "metadata.opf"), []byte(testCalibreOPF), 0o644); err != nil {
		t.Fatal(err)
	}
	files, _ = walkCalibreLibrary("lib1", root, nil, nil, &store.PathIDIndex{})
	items = []newComicRow{{
		ID: files[0].ID, Filename: files[0].Filename, Title: files[0].Title, FileSize: files[0].FileSize,
	}}
	meta = enrichNewImportsWithEmbeddedMetadata(items,
		map[string]string{files[0].ID: "lib1"},
		func(string) []string { return []string{root} })[files[0].ID]
	if meta == nil {
		t.Fatal("有 metadata.opf 时未读到元数据")
	}
	if meta.Source != "calibre_opf" || meta.Author != "某某作者" || meta.Publisher != "南海出版社" {
		t.Fatalf("opf 应优先于包内元数据: %+v", meta)
	}
	if items[0].Title != "夜航西飞" {
		t.Fatalf("opf 标题未生效: %q", items[0].Title)
	}

	// opf 存在但缺字段时：opf 的标题优先，空的作者/原作/简介由包内元数据补齐。
	partialOPF := `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0">
  <metadata>
    <dc:title>OPF标题</dc:title>
  </metadata>
</package>`
	if err := os.WriteFile(filepath.Join(work, "metadata.opf"), []byte(partialOPF), 0o644); err != nil {
		t.Fatal(err)
	}
	files, _ = walkCalibreLibrary("lib1", root, nil, nil, &store.PathIDIndex{})
	items = []newComicRow{{
		ID: files[0].ID, Filename: files[0].Filename, Title: files[0].Title, FileSize: files[0].FileSize,
	}}
	meta = enrichNewImportsWithEmbeddedMetadata(items,
		map[string]string{files[0].ID: "lib1"},
		func(string) []string { return []string{root} })[files[0].ID]
	if meta == nil {
		t.Fatal("opf 缺字段时未读到元数据")
	}
	if meta.Title != "OPF标题" {
		t.Fatalf("opf 标题应优先: %q", meta.Title)
	}
	if meta.Author != "内嵌作者" || meta.Publisher != "内嵌原作" || meta.Description != "内嵌简介" {
		t.Fatalf("opf 空字段未用包内元数据补齐: %+v", meta)
	}
	if meta.Year == nil || *meta.Year != 2019 {
		t.Fatalf("opf 缺年份时未用包内年份补齐: %+v", meta.Year)
	}
}

func TestCalibreLayoutSelection(t *testing.T) {
	root, _, _, _ := setupCalibreFixture(t)
	lib := model.Library{Layout: "calibre"}
	if !ShouldUseCalibreLayout(lib, root) {
		t.Fatal("显式 calibre 布局未生效")
	}
	lib = model.Library{Layout: "standard"}
	if ShouldUseCalibreLayout(lib, root) {
		t.Fatal("standard 布局不应自动切换")
	}
	lib = model.Library{Layout: "auto"}
	if ShouldUseCalibreLayout(lib, root) {
		t.Fatal("旧 auto 布局应回退为标准布局，不再自动识别")
	}
	lib = model.Library{Layout: ""}
	if ShouldUseCalibreLayout(lib, root) {
		t.Fatal("空布局应回退为标准布局")
	}
}

func TestCalibreLibraryKeepsComicsStandalone(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}

	calibreLib := &model.Library{
		Name: "Calibre", Type: "comic", Layout: "calibre",
		RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(calibreLib); err != nil {
		t.Fatal(err)
	}
	standardLib := &model.Library{
		Name: "Standard", Type: "comic", Layout: "standard",
		RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(standardLib); err != nil {
		t.Fatal(err)
	}

	exec := func(query string, args ...interface{}) {
		t.Helper()
		if _, err := store.DB().Exec(query, args...); err != nil {
			t.Fatal(err)
		}
	}
	// 两部漫画放在同一作品目录：标准库应折叠为系列，Calibre 库应各为独立作品。
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount") VALUES
		('c1','one.cbz','One',?,'作者A/作品一/one.cbz',10),
		('c2','two.cbz','Two',?,'作者A/作品一/two.cbz',10)`, calibreLib.ID, calibreLib.ID)
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount") VALUES
		('s1','one.cbz','One',?,'作者B/作品二/one.cbz',10),
		('s2','two.cbz','Two',?,'作者B/作品二/two.cbz',10)`, standardLib.ID, standardLib.ID)

	if err := EnsureComicSeriesFresh(); err != nil {
		t.Fatal(err)
	}
	countSeries := func(libraryID string) int {
		t.Helper()
		var n int
		if err := store.DB().QueryRow(`SELECT COUNT(*) FROM "ComicSeries" WHERE "libraryId" = ?`, libraryID).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	if got := countSeries(calibreLib.ID); got != 0 {
		t.Fatalf("Calibre 库不应生成系列，实际 %d 个", got)
	}
	if got := countSeries(standardLib.ID); got != 1 {
		t.Fatalf("标准库应保持文件夹系列，实际 %d 个", got)
	}

	// 即便历史库里残留人工锁定的系列，重建时也要清掉，保证每本漫画独立。
	exec(`INSERT INTO "ComicSeries" ("id","libraryId","rootRelativePath","title","sortTitle","manualLocked")
		VALUES ('legacy',?,'作者A/作品一','旧系列','',1)`, calibreLib.ID)
	exec(`UPDATE "ComicSeriesSourceRevision" SET "revision" = "revision" + 1 WHERE "id" = 1`)
	if err := EnsureComicSeriesFresh(); err != nil {
		t.Fatal(err)
	}
	var remaining int
	if err := store.DB().QueryRow(`SELECT COUNT(*) FROM "ComicSeries" WHERE "id" = 'legacy'`).Scan(&remaining); err != nil {
		t.Fatal(err)
	}
	if remaining != 0 {
		t.Fatal("Calibre 库残留人工锁定系列")
	}
}
