package service

import (
	"os"
	"strings"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func TestOnlineImportHeading(t *testing.T) {
	cases := []struct {
		title string
		index int
		want  string
	}{
		{"第一章 重生", 0, "第一章 重生"},
		{"Chapter 12", 11, "Chapter 12"},
		{"12", 3, "12"},
		{"序章 雨夜", 0, "第1章 序章 雨夜"},
		{"", 4, "第5章"},
		{"  多行\n标题  ", 1, "第2章 多行 标题"},
	}
	for _, item := range cases {
		if got := onlineImportHeading(item.title, item.index); got != item.want {
			t.Fatalf("章节标题生成错误: title=%q index=%d got=%q want=%q", item.title, item.index, got, item.want)
		}
	}
	// 超长标题要截断，否则本地分章规则（≤80 字）认不出来。
	long := strings.Repeat("长", 200)
	if got := []rune(onlineImportHeading(long, 0)); len(got) > 70 {
		t.Fatalf("超长标题未截断: %d 字", len(got))
	}
}

func TestOnlineImportTargetPathAvoidsCollision(t *testing.T) {
	root := t.TempDir()
	abs, rel, err := onlineImportTargetPath(root, "测试/书名", OnlineImportFormatTXT)
	if err != nil {
		t.Fatalf("生成目标路径失败: %v", err)
	}
	if rel != "测试_书名.txt" {
		t.Fatalf("文件名清洗错误: %q", rel)
	}
	if err := os.WriteFile(abs, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}

	abs2, rel2, err := onlineImportTargetPath(root, "测试/书名", OnlineImportFormatTXT)
	if err != nil {
		t.Fatalf("生成目标路径失败: %v", err)
	}
	if rel2 != "测试_书名 (2).txt" || abs2 == abs {
		t.Fatalf("同名文件未自动加序号: %q", rel2)
	}
}

// 导入产物必须能被本地扫描器和 TXT 分章规则正常识别。
func TestOnlineImportWriteFileAndIndex(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	lib := &model.Library{
		Name: "在线导入测试", Type: "novel", Layout: "standard",
		RootPath: root, Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(lib); err != nil {
		t.Fatal(err)
	}

	chapters := []onlineImportChapter{
		{heading: "第1章 起风", body: "第一段。\n第二段。"},
		{heading: "第2章 落雨", body: "正文二。"},
	}
	target, rel, err := onlineImportTargetPath(root, "导入测试", OnlineImportFormatTXT)
	if err != nil {
		t.Fatal(err)
	}
	if err := writeOnlineImportFile(target, OnlineImportFormatTXT, chapters, newEPUBMeta("导入测试", "某作者")); err != nil {
		t.Fatalf("写 TXT 失败: %v", err)
	}

	// 章节标题必须能被本地分章规则识别出来。
	reader, err := archive.NewReader(target)
	if err != nil {
		t.Fatalf("打开 TXT 失败: %v", err)
	}
	defer reader.Close()
	titles := archive.GetTxtChapterTitles(reader)
	if len(titles) != 2 || !strings.Contains(titles[0], "起风") || !strings.Contains(titles[1], "落雨") {
		t.Fatalf("分章识别错误: %+v", titles)
	}

	if _, _, err := SyncLibraryByID(lib.ID); err != nil {
		t.Fatalf("入库扫描失败: %v", err)
	}
	comicID := store.PathToID(lib.ID, rel)
	comic, err := store.GetComicByID(comicID)
	if err != nil || comic == nil {
		t.Fatalf("扫描后未找到作品: %v", err)
	}
	if comic.LibraryID != lib.ID {
		t.Fatalf("作品未归入目标书库: %q", comic.LibraryID)
	}

	applyImportedOnlineMetadata(comicID, "导入测试", "某作者", "在线简介", []string{"玄幻"}, 0)
	comic, err = store.GetComicByID(comicID)
	if err != nil || comic == nil {
		t.Fatal(err)
	}
	if comic.Author != "某作者" || comic.Description != "在线简介" {
		t.Fatalf("元数据未回填: author=%q description=%q", comic.Author, comic.Description)
	}
	if comic.MetadataSource != "online_import" {
		t.Fatalf("元数据来源错误: %q", comic.MetadataSource)
	}
}

func TestStartOnlineImportRejectsInvalidTargets(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}

	calibre := &model.Library{
		Name: "Calibre", Type: "novel", Layout: "calibre",
		RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(calibre); err != nil {
		t.Fatal(err)
	}
	if _, err := StartOnlineImport("online:inst:ref", OnlineImportOptions{LibraryID: calibre.ID, Format: "txt"}, nil); err == nil {
		t.Fatal("Calibre 布局应被拒绝")
	}

	locked := &model.Library{
		Name: "锁定库", Type: "novel", Layout: "standard",
		RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(locked); err != nil {
		t.Fatal(err)
	}
	if _, err := store.DB().Exec(`UPDATE "Library" SET "locked" = 1 WHERE "id" = ?`, locked.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := StartOnlineImport("online:inst:ref", OnlineImportOptions{LibraryID: locked.ID, Format: "txt"}, nil); err == nil {
		t.Fatal("锁定书库应被拒绝")
	}

	comicLib := &model.Library{
		Name: "漫画库", Type: "comic", Layout: "standard",
		RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(comicLib); err != nil {
		t.Fatal(err)
	}
	if _, err := StartOnlineImport("online:inst:ref", OnlineImportOptions{LibraryID: comicLib.ID, Format: "txt"}, nil); err == nil {
		t.Fatal("漫画书库应被拒绝")
	}

	if _, err := StartOnlineImport("not-an-online-id", OnlineImportOptions{LibraryID: locked.ID}, nil); err == nil {
		t.Fatal("非法在线书籍 ID 应被拒绝")
	}
	if _, err := StartOnlineImport("online:inst:ref", OnlineImportOptions{LibraryID: "missing"}, nil); err == nil {
		t.Fatal("不存在的书库应被拒绝")
	}
}
