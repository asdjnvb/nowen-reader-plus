package archive

import (
	"archive/zip"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func buildZip(t *testing.T, path string, entries map[string]string) {
	t.Helper()
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create zip: %v", err)
	}
	w := zip.NewWriter(f)
	for name, content := range entries {
		entry, err := w.Create(name)
		if err != nil {
			t.Fatalf("create entry %s: %v", name, err)
		}
		if _, err := entry.Write([]byte(content)); err != nil {
			t.Fatalf("write entry %s: %v", name, err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatalf("close zip writer: %v", err)
	}
	if err := f.Close(); err != nil {
		t.Fatalf("close zip: %v", err)
	}
}

func readZipEntryByName(t *testing.T, path, name string) string {
	t.Helper()
	r, err := zip.OpenReader(path)
	if err != nil {
		t.Fatalf("open zip: %v", err)
	}
	defer r.Close()
	for _, f := range r.File {
		if f.Name == name {
			data, err := readZipEntry(f)
			if err != nil {
				t.Fatalf("read %s: %v", name, err)
			}
			return string(data)
		}
	}
	return ""
}

func TestWriteComicInfoXMLKeepsExistingFields(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "vol1.cbz")
	buildZip(t, path, map[string]string{
		"001.jpg":         "image-bytes",
		"ComicInfo.xml":   `<ComicInfo><Title>旧标题</Title><Series>某系列</Series><Number>3</Number></ComicInfo>`,
	})
	year := 2021
	if err := WriteComicInfoXML(path, ComicInfoWrite{
		Title:  "新标题 & <测试>",
		Writer: "作者甲",
		Year:   year,
	}); err != nil {
		t.Fatalf("WriteComicInfoXML: %v", err)
	}

	content := readZipEntryByName(t, path, "ComicInfo.xml")
	if !strings.Contains(content, "新标题 &amp; &lt;测试&gt;") {
		t.Fatalf("标题未转义写入: %s", content)
	}
	if !strings.Contains(content, "<Series>某系列</Series>") || !strings.Contains(content, "<Number>3</Number>") {
		t.Fatalf("既有字段被覆盖: %s", content)
	}
	if !strings.Contains(content, "<Year>2021</Year>") {
		t.Fatalf("年份未写入: %s", content)
	}
	if got := readZipEntryByName(t, path, "001.jpg"); got != "image-bytes" {
		t.Fatalf("图片条目被破坏: %q", got)
	}
}

func TestWriteComicInfoXMLCreatesEntry(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "vol2.zip")
	buildZip(t, path, map[string]string{"001.jpg": "x"})
	if err := WriteComicInfoXML(path, ComicInfoWrite{Title: "全新标题", PageCount: 12}); err != nil {
		t.Fatalf("WriteComicInfoXML: %v", err)
	}
	content := readZipEntryByName(t, path, "ComicInfo.xml")
	if !strings.Contains(content, "<Title>全新标题</Title>") || !strings.Contains(content, "<PageCount>12</PageCount>") {
		t.Fatalf("生成的 ComicInfo.xml 不正确: %s", content)
	}
}

func TestWriteEpubOPFMetadata(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "book.epub")
	opf := `<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>旧书名</dc:title>
    <dc:creator>旧作者</dc:creator>
    <dc:language>zh</dc:language>
  </metadata>
  <manifest><item id="c1" href="c1.xhtml"/></manifest>
</package>`
	buildZip(t, path, map[string]string{
		"mimetype":              "application/epub+zip",
		"META-INF/container.xml": `<container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`,
		"OEBPS/content.opf":     opf,
		"OEBPS/c1.xhtml":        "<html/>",
	})

	if err := WriteEpubOPFMetadata(path, EpubOPFMetadata{
		Title:     "新书名",
		Author:    "新作者",
		Publisher: "某出版社",
		Date:      "2024",
	}); err != nil {
		t.Fatalf("WriteEpubOPFMetadata: %v", err)
	}

	content := readZipEntryByName(t, path, "OEBPS/content.opf")
	if !strings.Contains(content, "<dc:title>新书名</dc:title>") {
		t.Fatalf("书名未更新: %s", content)
	}
	if !strings.Contains(content, "<dc:creator>新作者</dc:creator>") {
		t.Fatalf("作者未更新: %s", content)
	}
	if !strings.Contains(content, "<dc:publisher>某出版社</dc:publisher>") {
		t.Fatalf("出版社未插入: %s", content)
	}
	if !strings.Contains(content, `<item id="c1" href="c1.xhtml"/>`) {
		t.Fatalf("manifest 被破坏: %s", content)
	}
	if got := readZipEntryByName(t, path, "OEBPS/c1.xhtml"); got != "<html/>" {
		t.Fatalf("内容条目被破坏: %q", got)
	}
}
