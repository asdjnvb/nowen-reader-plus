package archive

import (
	"bytes"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestRenderTextCoverPNGBasic(t *testing.T) {
	data, err := RenderTextCoverPNG("大奉打更人", "卖报小郎君", "TXT", 400, 560)
	if err != nil {
		t.Fatalf("render: %v", err)
	}
	if len(data) < 1000 {
		t.Fatalf("cover too small: %d bytes", len(data))
	}
	if !isTextCoverImage(data) {
		t.Fatal("rendered cover is not a PNG")
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode png: %v", err)
	}
	if b := img.Bounds(); b.Dx() != 400 || b.Dy() != 560 {
		t.Fatalf("size = %dx%d, want 400x560", b.Dx(), b.Dy())
	}
}

func TestRenderTextCoverPNGDrawsText(t *testing.T) {
	// 有字 vs 无字：同样配色下，带书名的图必须有明显不同的像素分布，
	// 否则说明文字根本没画上去。
	withText, err := RenderTextCoverPNG("凡人修仙传", "忘语", "", 400, 560)
	if err != nil {
		t.Fatalf("render with text: %v", err)
	}
	// 用同一配色 seed 的纯背景近似对比：直接比较中间区域亮度分布。
	img, err := png.Decode(bytes.NewReader(withText))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	bright := 0
	b := img.Bounds()
	for y := b.Min.Y + b.Dy()/3; y < b.Min.Y+b.Dy()*2/3; y++ {
		for x := b.Min.X + b.Dx()/5; x < b.Max.X-b.Dx()/5; x++ {
			r, g, bb, _ := img.At(x, y).RGBA()
			if r>>8 > 200 && g>>8 > 200 && bb>>8 > 200 {
				bright++
			}
		}
	}
	if bright < 200 {
		t.Fatalf("expected light text pixels in the middle, got %d", bright)
	}
}

func TestRenderTextCoverEmptyTitleFallsBack(t *testing.T) {
	if _, err := RenderTextCoverPNG("", "", "", 400, 560); err == nil {
		t.Fatal("expected error for empty title")
	}
}

func TestRenderTextCoverLongTitleWraps(t *testing.T) {
	long := "你拿C级魅魔当自慰时的施法素材这件事我会替你保密的这是一个非常长的标题用来验证自动换行不会溢出画布"
	data, err := RenderTextCoverPNG(long, "Naitou2", "CBZ", 400, 560)
	if err != nil {
		t.Fatalf("render long: %v", err)
	}
	if len(data) == 0 {
		t.Fatal("empty render")
	}
}

func TestTagTextCoverPNG(t *testing.T) {
	data, err := RenderTextCoverPNG("赘婿", "愤怒的香蕉", "TXT", 400, 560)
	if err != nil {
		t.Fatalf("render: %v", err)
	}
	if hasTextCoverTag(data) {
		t.Fatal("fresh render should not carry the tag yet")
	}
	tagged := tagTextCoverPNG(data, "赘婿", "愤怒的香蕉")
	if !hasTextCoverTag(tagged) {
		t.Fatal("tagged cover lost the version tag")
	}
	if !bytes.Equal(tagged[:8], pngMagic) {
		t.Fatal("tagged cover is no longer a PNG")
	}
	if _, err := png.Decode(bytes.NewReader(tagged)); err != nil {
		t.Fatalf("tagged PNG must still decode: %v", err)
	}
}

func TestGenerateTextCoverUsesMeta(t *testing.T) {
	dir := t.TempDir()
	cache := filepath.Join(dir, "cover.png")
	out, mime, err := generateTextCover("book.txt", "comic1", dir, cache, TextCoverMeta{Title: "第三重人格", Author: "常舒欣"})
	if err != nil {
		t.Fatalf("generateTextCover: %v", err)
	}
	if mime != "image/png" {
		t.Fatalf("mime = %q, want image/png", mime)
	}
	if !hasTextCoverTag(out) {
		t.Fatal("generateTextCover output should be tagged")
	}
	if !bytes.Contains(out, []byte("第三重人格")) {
		t.Fatal("title should be embedded in the PNG tEXt chunk")
	}
	onDisk, err := os.ReadFile(cache)
	if err != nil {
		t.Fatalf("read cache: %v", err)
	}
	if !bytes.Equal(onDisk, out) {
		t.Fatal("cache file differs from returned bytes")
	}
}

func TestGlyphSupportedChinese(t *testing.T) {
	for _, r := range "大奉打更凡人修仙赘婿常舒欣" {
		if !GlyphSupported(r) {
			t.Fatalf("glyph %q missing from embedded font subset", r)
		}
	}
}
