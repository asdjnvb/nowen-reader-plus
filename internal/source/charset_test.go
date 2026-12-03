package source

import (
	"testing"

	"golang.org/x/text/encoding/simplifiedchinese"
)

func TestDecodeBodyConvertsGBK(t *testing.T) {
	plain := []byte("剑来 第一剑")
	encoded, err := simplifiedchinese.GBK.NewEncoder().Bytes(plain)
	if err != nil {
		t.Fatalf("encode gbk: %v", err)
	}
	page := append([]byte(`<html><head><meta charset="gbk"></head><body>`), encoded...)
	page = append(page, []byte(`</body></html>`)...)

	decoded := decodeBody("text/html", page)
	if !bytesContains(decoded, plain) {
		t.Fatalf("gbk body was not decoded: %q", string(decoded))
	}
}

func TestDecodeBodyReadsCharsetFromHeader(t *testing.T) {
	plain := []byte("第一章 风雪夜归人")
	encoded, err := simplifiedchinese.GBK.NewEncoder().Bytes(plain)
	if err != nil {
		t.Fatalf("encode gbk: %v", err)
	}
	decoded := decodeBody("text/html; charset=GBK", encoded)
	if !bytesContains(decoded, plain) {
		t.Fatalf("header charset was ignored: %q", string(decoded))
	}
}

func TestDecodeBodyLeavesUTF8AndBinaryAlone(t *testing.T) {
	utf8Body := []byte("已经是 UTF-8 的正文")
	if got := decodeBody("text/html; charset=utf-8", utf8Body); string(got) != string(utf8Body) {
		t.Fatalf("utf-8 body was modified: %q", string(got))
	}
	jpeg := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10}
	if got := decodeBody("image/jpeg", jpeg); string(got) != string(jpeg) {
		t.Fatal("binary payload was re-encoded")
	}
}

func bytesContains(haystack, needle []byte) bool {
	if len(needle) == 0 {
		return true
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if string(haystack[i:i+len(needle)]) == string(needle) {
			return true
		}
	}
	return false
}
