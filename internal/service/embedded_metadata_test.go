package service

import (
	"archive/zip"
	"os"
	"path/filepath"
	"testing"
)

func writeTestZip(t *testing.T, path string, entries map[string]string) {
	t.Helper()
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create zip: %v", err)
	}
	w := zip.NewWriter(f)
	for name, content := range entries {
		entry, err := w.Create(name)
		if err != nil {
			t.Fatalf("create entry: %v", err)
		}
		if _, err := entry.Write([]byte(content)); err != nil {
			t.Fatalf("write entry: %v", err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatalf("close writer: %v", err)
	}
	f.Close()
}

func TestEnrichNewImportsWithEmbeddedMetadata(t *testing.T) {
	dir := t.TempDir()
	cbzPath := filepath.Join(dir, "vol1.cbz")
	writeTestZip(t, cbzPath, map[string]string{
		"001.jpg": "x",
		"ComicInfo.xml": `<ComicInfo>
			<Title>灰原同学想被吃掉</Title>
			<Writer>作者甲</Writer>
			<Publisher>某社</Publisher>
			<Summary>简介文本</Summary>
			<Year>2020</Year>
			<LanguageISO>zh</LanguageISO>
			<Genre>恋爱, 校园</Genre>
		</ComicInfo>`,
	})

	items := []newComicRow{
		{ID: "c1", Filename: "vol1.cbz", Title: "vol1", FileSize: 1},
	}
	libraryOf := map[string]string{"c1": "lib1"}
	rootsOf := func(libraryID string) []string { return []string{dir} }

	embedded := enrichNewImportsWithEmbeddedMetadata(items, libraryOf, rootsOf)
	if items[0].Title != "灰原同学想被吃掉" {
		t.Fatalf("标题未被元数据覆盖: %q", items[0].Title)
	}
	meta := embedded["c1"]
	if meta == nil {
		t.Fatal("未读到内嵌元数据")
	}
	if meta.Author != "作者甲" || meta.Publisher != "某社" || meta.Description != "简介文本" {
		t.Fatalf("元数据字段不完整: %+v", meta)
	}
	if meta.Year == nil || *meta.Year != 2020 {
		t.Fatalf("年份解析失败: %+v", meta.Year)
	}

	// 图片文件夹条目（以 / 结尾）不应触发读取
	folderItems := []newComicRow{{ID: "c2", Filename: "合集目录/", Title: "合集目录", FileSize: 1}}
	if got := enrichNewImportsWithEmbeddedMetadata(folderItems, map[string]string{"c2": "lib1"}, rootsOf); len(got) != 0 {
		t.Fatalf("图片文件夹不应读取元数据: %+v", got)
	}
}

// TestEnrichNewImportsWithEmbeddedMetadata_AppliesNamingRule 验证元数据标题同样运行署名命名规则。
func TestEnrichNewImportsWithEmbeddedMetadata_AppliesNamingRule(t *testing.T) {
	dir := t.TempDir()
	cbzPath := filepath.Join(dir, "vol2.cbz")
	writeTestZip(t, cbzPath, map[string]string{
		"001.jpg": "x",
		"ComicInfo.xml": `<ComicInfo>
			<Title>[50on! (愛上陸)] 夢見ル乙女 [中文] [無修正]</Title>
			<Writer>愛上陸</Writer>
		</ComicInfo>`,
	})

	items := []newComicRow{
		{ID: "c1", Filename: "vol2.cbz", Title: "vol2", FileSize: 1},
	}
	libraryOf := map[string]string{"c1": "lib1"}
	rootsOf := func(libraryID string) []string { return []string{dir} }

	embedded := enrichNewImportsWithEmbeddedMetadata(items, libraryOf, rootsOf)
	if embedded["c1"] == nil {
		t.Fatal("未读到内嵌元数据")
	}
	if items[0].Title != "夢見ル乙女" {
		t.Fatalf("元数据标题未应用署名规则: %q, want %q", items[0].Title, "夢見ル乙女")
	}
}

func TestReadEmbeddedMetadataIgnoresUnsupported(t *testing.T) {
	dir := t.TempDir()
	pdf := filepath.Join(dir, "a.pdf")
	if err := os.WriteFile(pdf, []byte("%PDF-1.4"), 0o644); err != nil {
		t.Fatal(err)
	}
	if meta := ReadEmbeddedMetadata(pdf); meta != nil {
		t.Fatalf("pdf 不应返回元数据: %+v", meta)
	}
	if EmbeddedMetadataWritable(pdf) {
		t.Fatal("pdf 不应支持写回")
	}
}
