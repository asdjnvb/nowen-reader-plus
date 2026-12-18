package archive

import (
	"archive/zip"
	"os"
	"path/filepath"
	"testing"
)

// 超过 20 位的数字段（长 ID / 时间戳）曾经导致 strings.Repeat 负数 panic，
// 这里保证自然排序键对任意长度数字都能安全生成。
func TestNaturalSortKeyHandlesLongNumberRuns(t *testing.T) {
	cases := []string{
		"123456789012345678901234567890.jpg",
		"Chapter 000000000000000000000001.jpg",
		"2026121903521312345678901234567890/page-1.png",
		"normal-2.jpg",
		"normal-10.jpg",
	}
	for _, input := range cases {
		if got := naturalSortKey(input); got == "" {
			t.Fatalf("naturalSortKey(%q) returned empty key", input)
		}
	}
	if !naturalLess("normal-2.jpg", "normal-10.jpg") {
		t.Fatalf("expected normal-2.jpg to sort before normal-10.jpg")
	}
}

// 真实打开含超长数字文件名的 CBZ，确认缩略图/页列表共用的 GetImageEntries 不再 panic。
func TestGetImageEntriesWithLongDigitEntryNames(t *testing.T) {
	cbzPath := filepath.Join(t.TempDir(), "long-digits.cbz")
	f, err := os.Create(cbzPath)
	if err != nil {
		t.Fatalf("create cbz: %v", err)
	}
	zw := zip.NewWriter(f)
	for _, name := range []string{
		"page-1.jpg",
		"123456789012345678901234567890.jpg",
		"page-2.jpg",
	} {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("create entry %s: %v", name, err)
		}
		if _, err := w.Write([]byte{0xff, 0xd8, 0xff, 0xd9}); err != nil {
			t.Fatalf("write entry %s: %v", name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("close zip writer: %v", err)
	}
	if err := f.Close(); err != nil {
		t.Fatalf("close file: %v", err)
	}

	reader, err := NewReader(cbzPath)
	if err != nil {
		t.Fatalf("open reader: %v", err)
	}
	defer reader.Close()

	images := GetImageEntries(reader)
	if len(images) != 3 {
		t.Fatalf("expected 3 images, got %d: %v", len(images), images)
	}
}
