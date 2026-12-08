package service

import (
	"archive/zip"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSanitizeExportName(t *testing.T) {
	cases := map[string]string{
		" 书名: 第一卷/上 ": "书名_ 第一卷_上",
		"a<b>c|d":     "a_b_c_d",
		"正常标题":        "正常标题",
	}
	for input, want := range cases {
		if got := sanitizeExportName(input); got != want {
			t.Errorf("sanitizeExportName(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestBuildEPUBFromTxt(t *testing.T) {
	dir := t.TempDir()
	txtPath := filepath.Join(dir, "book.txt")
	content := "第一章 开始\n这是第一段。\n\n这是第二段。\n\n第二章 继续\n第二章正文。\n"
	if err := os.WriteFile(txtPath, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}

	meta := newEPUBMeta("测试书", "作者")
	meta.publisher = "测试出版社"
	meta.description = "一本用于测试的书"
	meta.year = "2020"
	meta.subjects = []string{"标签A", "标签B", "标签A", " "}
	// 只要文件头能认出是 jpeg，够 ThumbnailMimeType 判断格式。
	meta.cover = []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01}

	epubPath, err := buildEPUBFromTxt(txtPath, meta)
	if err != nil {
		t.Fatalf("buildEPUBFromTxt: %v", err)
	}
	defer os.Remove(epubPath)

	reader, err := zip.OpenReader(epubPath)
	if err != nil {
		t.Fatalf("open epub: %v", err)
	}
	defer reader.Close()

	names := make([]string, 0, len(reader.File))
	for _, f := range reader.File {
		names = append(names, f.Name)
	}
	joined := strings.Join(names, ",")
	for _, required := range []string{"mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/toc.ncx"} {
		if !strings.Contains(joined, required) {
			t.Errorf("epub 缺少 %s，实际条目: %s", required, joined)
		}
	}
	if names[0] != "mimetype" {
		t.Errorf("mimetype 必须是第一个条目，实际是 %s", names[0])
	}
	if reader.File[0].Method != zip.Store {
		t.Errorf("mimetype 必须不压缩，实际 method=%d", reader.File[0].Method)
	}

	chapterCount := 0
	for _, name := range names {
		if strings.HasPrefix(name, "OEBPS/chapter-") {
			chapterCount++
		}
	}
	if chapterCount == 0 {
		t.Fatal("没有生成任何章节 xhtml")
	}

	// EPUB3 的 nav 文档、封面页与 cover-image 属性
	for _, required := range []string{"OEBPS/nav.xhtml", "OEBPS/cover.xhtml", "OEBPS/cover.jpg"} {
		if !strings.Contains(joined, required) {
			t.Errorf("epub 缺少 %s，实际条目: %s", required, joined)
		}
	}

	opf := readZipEntry(t, reader, "OEBPS/content.opf")
	for _, want := range []string{
		"<dc:title>测试书</dc:title>",
		"<dc:creator id=\"creator\">作者</dc:creator>",
		"<dc:publisher>测试出版社</dc:publisher>",
		"<dc:description>一本用于测试的书</dc:description>",
		"<dc:date>2020</dc:date>",
		`<dc:subject>标签A</dc:subject>`,
		`<dc:subject>标签B</dc:subject>`,
		`properties="cover-image"`,
		`properties="nav"`,
		`<meta name="cover" content="cover-image"/>`,
	} {
		if !strings.Contains(opf, want) {
			t.Errorf("OPF 缺少 %s，实际:\n%s", want, opf)
		}
	}
	if strings.Count(opf, "标签A") != 1 {
		t.Errorf("重复标签应该只写一次，实际出现 %d 次", strings.Count(opf, "标签A"))
	}
	if strings.Contains(opf, "<dc:subject></dc:subject>") {
		t.Error("空标签不应写进 OPF")
	}
}

// readZipEntry 读出 EPUB 里的文本条目。
func readZipEntry(t *testing.T, reader *zip.ReadCloser, name string) string {
	t.Helper()
	for _, file := range reader.File {
		if file.Name != name {
			continue
		}
		handle, err := file.Open()
		if err != nil {
			t.Fatalf("open %s: %v", name, err)
		}
		defer handle.Close()
		data, err := io.ReadAll(handle)
		if err != nil {
			t.Fatalf("read %s: %v", name, err)
		}
		return string(data)
	}
	t.Fatalf("epub 里没有 %s", name)
	return ""
}

func TestBuildCBZFromDir(t *testing.T) {
	dir := t.TempDir()
	bookDir := filepath.Join(dir, "comic")
	if err := os.MkdirAll(bookDir, 0o755); err != nil {
		t.Fatal(err)
	}
	files := map[string]string{
		"001.jpg":  "first",
		"002.jpg":  "second",
		"note.txt": "should be skipped",
	}
	for name, body := range files {
		if err := os.WriteFile(filepath.Join(bookDir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	cbzPath, err := buildCBZFromDir(bookDir)
	if err != nil {
		t.Fatalf("buildCBZFromDir: %v", err)
	}
	defer os.Remove(cbzPath)

	reader, err := zip.OpenReader(cbzPath)
	if err != nil {
		t.Fatalf("open cbz: %v", err)
	}
	defer reader.Close()

	got := map[string]bool{}
	for _, f := range reader.File {
		got[f.Name] = true
	}
	if !got["001.jpg"] || !got["002.jpg"] {
		t.Errorf(" CBZ 缺少图片条目: %v", got)
	}
	if got["note.txt"] {
		t.Errorf("CBZ 不应包含非图片文件: %v", got)
	}
}
