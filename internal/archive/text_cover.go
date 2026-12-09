package archive

import (
	"bytes"
	_ "embed"
	"fmt"
	"hash/crc32"
	"hash/fnv"
	"image"
	"image/color"
	"image/png"
	"math"
	"strings"
	"sync"
	"unicode"

	"golang.org/x/image/font"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/font/sfnt"
	"golang.org/x/image/math/fixed"
)

// NotoSansSC-Cover.ttf 是 Noto Sans SC 的子集（ASCII + GB2312 全量 + Big5 常用字 +
// 中日文标点/假名），字重 wght=500，约 3.1MB。用于在没有封面时绘制「书名 + 作者」占位图，
// 通过 go:embed 打进二进制，运行期不依赖系统字体，跨 Windows/Linux/NAS 表现一致。
//
//go:embed assets/fonts/NotoSansSC-Cover.ttf
var coverFontData []byte

var (
	coverFontOnce sync.Once
	coverFont     *opentype.Font
	coverFontErr  error
)

// TextCoverMeta 是绘制文字封面所需的书目信息。
// 为零值时标题回退到文件名，作者行省略。
type TextCoverMeta struct {
	Title  string
	Author string
}

func loadCoverFont() (*opentype.Font, error) {
	coverFontOnce.Do(func() {
		coverFont, coverFontErr = opentype.Parse(coverFontData)
	})
	return coverFont, coverFontErr
}

// coverPalette 是一组深色渐变配色，按书目哈希稳定选取，避免整屏占位封面同色。
type coverPalette struct {
	top      color.RGBA
	bottom   color.RGBA
	accent   color.RGBA
	onAccent color.RGBA
}

var coverPalettes = []coverPalette{
	// 靛蓝
	{color.RGBA{30, 42, 74, 255}, color.RGBA{14, 20, 36, 255}, color.RGBA{129, 161, 226, 255}, color.RGBA{232, 238, 250, 255}},
	// 松绿
	{color.RGBA{18, 58, 58, 255}, color.RGBA{8, 25, 28, 255}, color.RGBA{110, 200, 184, 255}, color.RGBA{232, 250, 246, 255}},
	// 紫檀
	{color.RGBA{58, 31, 53, 255}, color.RGBA{26, 13, 24, 255}, color.RGBA{206, 140, 190, 255}, color.RGBA{250, 236, 246, 255}},
	// 酒红
	{color.RGBA{61, 27, 36, 255}, color.RGBA{26, 11, 16, 255}, color.RGBA{219, 138, 148, 255}, color.RGBA{252, 238, 240, 255}},
	// 墨林
	{color.RGBA{27, 51, 38, 255}, color.RGBA{11, 26, 18, 255}, color.RGBA{134, 190, 141, 255}, color.RGBA{235, 248, 237, 255}},
	// 深洋
	{color.RGBA{20, 48, 74, 255}, color.RGBA{8, 20, 31, 255}, color.RGBA{118, 176, 216, 255}, color.RGBA{232, 243, 250, 255}},
	// 咖啡
	{color.RGBA{51, 38, 26, 255}, color.RGBA{23, 16, 9, 255}, color.RGBA{203, 170, 128, 255}, color.RGBA{250, 242, 231, 255}},
	// 石墨
	{color.RGBA{35, 42, 51, 255}, color.RGBA{16, 20, 26, 255}, color.RGBA{150, 166, 184, 255}, color.RGBA{238, 242, 246, 255}},
}

func pickCoverPalette(seed string) coverPalette {
	h := fnv.New32a()
	_, _ = h.Write([]byte(seed))
	return coverPalettes[int(h.Sum32())%len(coverPalettes)]
}

// RenderTextCoverPNG 绘制一张默认封面（书名 + 作者 + 格式角标），返回 PNG 字节。
// format 为空时省略角标。标题为空会返回错误，调用方应先回退到文件名。
func RenderTextCoverPNG(title, author, format string, width, height int) ([]byte, error) {
	title = normalizeCoverText(title)
	author = normalizeCoverText(author)
	if title == "" {
		return nil, fmt.Errorf("text cover: empty title")
	}
	if width <= 0 || height <= 0 {
		return nil, fmt.Errorf("text cover: invalid size %dx%d", width, height)
	}

	otf, err := loadCoverFont()
	if err != nil {
		return nil, fmt.Errorf("text cover: load font: %w", err)
	}

	canvas := image.NewRGBA(image.Rect(0, 0, width, height))
	pal := pickCoverPalette(title + "|" + author)
	drawCoverBackground(canvas, pal)

	pad := width / 10
	contentW := width - pad*2
	if contentW < 60 {
		contentW = width - 8
		pad = 4
	}

	// 标题：从大到小试字号，直到能塞进 maxTitleLines 行。
	maxTitleLines := 4
	if height >= 700 {
		maxTitleLines = 5
	}
	titleFace, titleLines, titleSize, err := fitTitle(otf, title, contentW, maxTitleLines, width)
	if err != nil {
		return nil, err
	}
	defer titleFace.Close()

	titleLineH := float64(titleSize) * 1.28
	titleH := float64(len(titleLines)) * titleLineH

	authorSize := math.Max(15, float64(titleSize)*0.44)
	if authorSize > 26 {
		authorSize = 26
	}
	var authorFace font.Face
	var authorW fixed.Int26_6
	if author != "" {
		authorFace, err = newCoverFace(otf, authorSize)
		if err != nil {
			return nil, fmt.Errorf("text cover: author face: %w", err)
		}
		defer authorFace.Close()
		authorW = font.MeasureString(authorFace, author)
	}

	ruleGap := 18.0
	ruleH := 3.0
	authorH := 0.0
	if author != "" {
		authorH = authorSize * 1.4
	}

	totalH := titleH + ruleGap*2 + ruleH + authorH
	top := (float64(height) - totalH) / 2
	if top < float64(pad) {
		top = float64(pad)
	}

	// 左上角弱光，避免大块纯色显得死板。
	drawCoverGlow(canvas, width, height)

	// 标题逐行居中绘制。
	y := top
	for _, line := range titleLines {
		lineW := font.MeasureString(titleFace, line)
		x := (fixed.I(width) - lineW) / 2
		baseline := y + float64(titleFace.Metrics().Ascent)/64
		d := font.Drawer{
			Dst:  canvas,
			Src:  image.NewUniform(color.RGBA{240, 244, 250, 255}),
			Face: titleFace,
			Dot:  fixed.Point26_6{X: x, Y: fixed.Int26_6(baseline * 64)},
		}
		d.DrawString(line)
		y += titleLineH
	}

	// 装饰短线
	y += ruleGap
	ruleW := 44.0
	drawRect(canvas, int((float64(width)-ruleW)/2), int(y), int(ruleW), int(ruleH), withAlpha(pal.accent, 200))
	y += ruleH + ruleGap

	// 作者
	if author != "" && authorFace != nil {
		x := (fixed.I(width) - authorW) / 2
		baseline := y + float64(authorFace.Metrics().Ascent)/64
		d := font.Drawer{
			Dst:  canvas,
			Src:  image.NewUniform(color.RGBA{203, 213, 225, 255}),
			Face: authorFace,
			Dot:  fixed.Point26_6{X: x, Y: fixed.Int26_6(baseline * 64)},
		}
		d.DrawString(author)
	}

	drawFormatBadge(canvas, pal, format, width, height, pad)

	var buf bytes.Buffer
	if err := png.Encode(&buf, canvas); err != nil {
		return nil, fmt.Errorf("text cover: encode png: %w", err)
	}
	return buf.Bytes(), nil
}

func newCoverFace(otf *opentype.Font, size float64) (font.Face, error) {
	return opentype.NewFace(otf, &opentype.FaceOptions{
		Size:    size,
		DPI:     72,
		Hinting: font.HintingFull,
	})
}

// fitTitle 反复缩小字号直到标题能塞进 maxLines 行且不超宽。
func fitTitle(otf *opentype.Font, title string, maxW int, maxLines int, canvasW int) (font.Face, []string, float64, error) {
	start := float64(canvasW) * 0.115
	if start > 46 {
		start = 46
	}
	if start < 26 {
		start = 26
	}
	minSize := 18.0

	for size := start; size >= minSize; size -= 2 {
		face, err := newCoverFace(otf, size)
		if err != nil {
			return nil, nil, 0, fmt.Errorf("text cover: title face: %w", err)
		}
		lines := wrapCoverText(face, title, float64(maxW))
		if len(lines) <= maxLines && widestLine(face, lines) <= float64(maxW) {
			return face, lines, size, nil
		}
		_ = face.Close()
	}

	face, err := newCoverFace(otf, minSize)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("text cover: title face: %w", err)
	}
	lines := wrapCoverText(face, title, float64(maxW))
	if len(lines) > maxLines {
		lines = append(append([]string{}, lines[:maxLines]...))
		lines[maxLines-1] = ellipsize(face, lines[maxLines-1], float64(maxW))
	}
	return face, lines, minSize, nil
}

func widestLine(face font.Face, lines []string) float64 {
	w := 0.0
	for _, l := range lines {
		if lw := float64(font.MeasureString(face, l)) / 64; lw > w {
			w = lw
		}
	}
	return w
}

func ellipsize(face font.Face, line string, maxW float64) string {
	const tail = "…"
	for len(line) > 0 {
		if float64(font.MeasureString(face, line+tail))/64 <= maxW {
			return line + tail
		}
		r := []rune(line)
		line = string(r[:len(r)-1])
	}
	return tail
}

// wrapCoverText 按可用宽度折行：拉丁词优先在空格处断，CJK 逐字断。
// 逐字测宽不做 kerning，对占位封面足够。
func wrapCoverText(face font.Face, text string, maxW float64) []string {
	var lines []string
	for _, para := range strings.Split(text, "\n") {
		para = strings.TrimSpace(para)
		if para == "" {
			continue
		}
		var cur []rune
		curW := 0.0
		flush := func() {
			if len(cur) > 0 {
				lines = append(lines, strings.TrimSpace(string(cur)))
				cur = cur[:0]
				curW = 0
			}
		}
		for _, r := range para {
			rw := float64(font.MeasureString(face, string(r))) / 64
			if curW+rw > maxW && len(cur) > 0 {
				// 拉丁词回退到上一个空格，避免把单词劈开。
				if idx := lastSpaceRune(cur); idx >= 0 && !isCJK(r) {
					head := strings.TrimSpace(string(cur[:idx]))
					tailStr := strings.TrimSpace(string(cur[idx+1:]))
					if head != "" {
						lines = append(lines, head)
					}
					cur = []rune(tailStr)
					curW = float64(font.MeasureString(face, tailStr)) / 64
				} else {
					flush()
				}
			}
			cur = append(cur, r)
			curW += rw
		}
		flush()
	}
	if len(lines) == 0 {
		lines = []string{text}
	}
	return lines
}

func lastSpaceRune(rs []rune) int {
	for i := len(rs) - 1; i >= 0; i-- {
		if rs[i] == ' ' {
			return i
		}
	}
	return -1
}

func isCJK(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r) ||
		r >= 0x3000 && r <= 0x303F || r >= 0xFF00 && r <= 0xFFEF
}

// normalizeCoverText 去掉控制字符与 emoji 变体选择符（字体里没有对应字形，
// 留着只会渲染成豆腐块），并把连续空白压成一个空格。
func normalizeCoverText(s string) string {
	var b strings.Builder
	lastSpace := false
	for _, r := range s {
		if r == 0xFE0F || r == 0x200B || r == 0x200D || r == 0xFEFF {
			continue
		}
		if unicode.IsControl(r) && r != '\n' {
			continue
		}
		if unicode.IsSpace(r) {
			if r == '\n' {
				b.WriteRune('\n')
				lastSpace = true
				continue
			}
			if !lastSpace {
				b.WriteRune(' ')
				lastSpace = true
			}
			continue
		}
		b.WriteRune(r)
		lastSpace = false
	}
	return strings.TrimSpace(b.String())
}

func drawCoverBackground(dst *image.RGBA, pal coverPalette) {
	w := dst.Bounds().Dx()
	h := dst.Bounds().Dy()
	for y := 0; y < h; y++ {
		t := float64(y) / float64(h)
		// 非线性渐变，上半部变化慢，底部更快变暗。
		t = math.Pow(t, 0.85)
		r := lerpU8(pal.top.R, pal.bottom.R, t)
		g := lerpU8(pal.top.G, pal.bottom.G, t)
		b := lerpU8(pal.top.B, pal.bottom.B, t)
		for x := 0; x < w; x++ {
			dst.Set(x, y, color.RGBA{R: r, G: g, B: b, A: 255})
		}
	}
	// 内描边，让封面在列表里更立体。
	drawBorder(dst, w, h, color.RGBA{255, 255, 255, 16})
}

// drawCoverGlow 在左上角叠加一层极淡的圆形高光。
func drawCoverGlow(dst *image.RGBA, w, h int) {
	cx := float64(w) * 0.22
	cy := float64(h) * 0.16
	radius := float64(w) * 0.62
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			dx := float64(x) - cx
			dy := float64(y) - cy
			d := math.Sqrt(dx*dx+dy*dy) / radius
			if d >= 1 {
				continue
			}
			a := (1 - d) * (1 - d) * 20
			if a < 1 {
				continue
			}
			blendPixel(dst, x, y, color.RGBA{255, 255, 255, uint8(a)})
		}
	}
}

func drawFormatBadge(dst *image.RGBA, pal coverPalette, format string, w, h, pad int) {
	format = strings.ToUpper(strings.TrimSpace(format))
	if format == "" {
		return
	}
	otf, err := loadCoverFont()
	if err != nil {
		return
	}
	size := 14.0
	face, err := newCoverFace(otf, size)
	if err != nil {
		return
	}
	defer face.Close()

	textW := float64(font.MeasureString(face, format)) / 64
	bw := int(textW) + 22
	bh := 26
	x := pad
	y := h - pad - bh
	if y < 0 {
		return
	}
	drawRoundRect(dst, x, y, bw, bh, 7, withAlpha(color.RGBA{255, 255, 255, 255}, 20))
	drawRoundRectBorder(dst, x, y, bw, bh, 7, withAlpha(pal.accent, 90))

	baseline := float64(y) + (float64(bh)+size*0.72)/2
	dot := fixed.Point26_6{
		X: fixed.Int26_6((float64(x) + (float64(bw)-textW)/2) * 64),
		Y: fixed.Int26_6(baseline * 64),
	}
	d := font.Drawer{Dst: dst, Src: image.NewUniform(pal.accent), Face: face, Dot: dot}
	d.DrawString(format)
}

func lerpU8(a, b uint8, t float64) uint8 {
	v := float64(a) + (float64(b)-float64(a))*t
	if v < 0 {
		v = 0
	}
	if v > 255 {
		v = 255
	}
	return uint8(v)
}

func withAlpha(c color.RGBA, a uint8) color.RGBA {
	c.A = a
	return c
}

func blendPixel(dst *image.RGBA, x, y int, src color.RGBA) {
	if !(image.Point{X: x, Y: y}).In(dst.Bounds()) {
		return
	}
	d := dst.RGBAAt(x, y)
	sa := float64(src.A) / 255
	dst.SetRGBA(x, y, color.RGBA{
		R: uint8(float64(src.R)*sa + float64(d.R)*(1-sa)),
		G: uint8(float64(src.G)*sa + float64(d.G)*(1-sa)),
		B: uint8(float64(src.B)*sa + float64(d.B)*(1-sa)),
		A: 255,
	})
}

func drawRect(dst *image.RGBA, x, y, w, h int, c color.RGBA) {
	for yy := y; yy < y+h; yy++ {
		for xx := x; xx < x+w; xx++ {
			blendPixel(dst, xx, yy, c)
		}
	}
}

func drawBorder(dst *image.RGBA, w, h int, c color.RGBA) {
	drawRect(dst, 0, 0, w, 1, c)
	drawRect(dst, 0, h-1, w, 1, c)
	drawRect(dst, 0, 0, 1, h, c)
	drawRect(dst, w-1, 0, 1, h, c)
}

func drawRoundRect(dst *image.RGBA, x, y, w, h, r int, c color.RGBA) {
	if r*2 > w {
		r = w / 2
	}
	if r*2 > h {
		r = h / 2
	}
	drawRect(dst, x+r, y, w-2*r, h, c)
	drawRect(dst, x, y+r, r, h-2*r, c)
	drawRect(dst, x+w-r, y+r, r, h-2*r, c)
	for dy := 0; dy < r; dy++ {
		for dx := 0; dx < r; dx++ {
			dd := math.Hypot(float64(r-dx)-0.5, float64(r-dy)-0.5)
			if dd <= float64(r) {
				blendPixel(dst, x+r-dx-1, y+r-dy-1, c)
				blendPixel(dst, x+w-r+dx, y+r-dy-1, c)
				blendPixel(dst, x+r-dx-1, y+h-r+dy, c)
				blendPixel(dst, x+w-r+dx, y+h-r+dy, c)
			}
		}
	}
}

func drawRoundRectBorder(dst *image.RGBA, x, y, w, h, r int, c color.RGBA) {
	if r*2 > w {
		r = w / 2
	}
	if r*2 > h {
		r = h / 2
	}
	drawRect(dst, x+r, y, w-2*r, 1, c)
	drawRect(dst, x+r, y+h-1, w-2*r, 1, c)
	drawRect(dst, x, y+r, 1, h-2*r, c)
	drawRect(dst, x+w-1, y+r, 1, h-2*r, c)
	for dy := 0; dy < r; dy++ {
		for dx := 0; dx < r; dx++ {
			dd := math.Hypot(float64(r-dx)-0.5, float64(r-dy)-0.5)
			if dd <= float64(r) && dd > float64(r)-1.2 {
				blendPixel(dst, x+r-dx-1, y+r-dy-1, c)
				blendPixel(dst, x+w-r+dx, y+r-dy-1, c)
				blendPixel(dst, x+r-dx-1, y+h-r+dy, c)
				blendPixel(dst, x+w-r+dx, y+h-r+dy, c)
			}
		}
	}
}

// GlyphSupported 报告字体子集是否包含该字符（供测试与调试使用）。
func GlyphSupported(r rune) bool {
	otf, err := loadCoverFont()
	if err != nil {
		return false
	}
	var buf sfnt.Buffer
	gi, err := otf.GlyphIndex(&buf, r)
	return err == nil && gi != 0
}

// textCoverTag 写进 PNG 的 tEXt 块，用来区分「新版带书名封面」和旧版占位图，
// 让升级后旧缓存能被识别并重建。
const textCoverTag = "nowen-text-cover-v2"

var pngMagic = []byte{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a}

// tagTextCoverPNG 在 IHDR 之后插入一个 tEXt 块，记录版本标记。
// PNG 的 tEXt 是未压缩的键值对，因此可以直接按字节搜索，
// 不需要完整解码图片就能判断版本。
func tagTextCoverPNG(data []byte, title, author string) []byte {
	if len(data) < 8 || !bytes.Equal(data[:8], pngMagic) {
		return data
	}
	// IHDR 固定为第一个块：8 字节签名 + 4 长度 + 4 类型 + 13 数据 + 4 CRC = 33
	const ihdrEnd = 8 + 4 + 4 + 13 + 4
	if len(data) < ihdrEnd {
		return data
	}
	payload := []byte("Software\x00" + textCoverTag + "|" + sanitizeTagText(title) + "|" + sanitizeTagText(author))

	chunk := make([]byte, 0, 4+4+len(payload)+4)
	length := uint32(len(payload))
	chunk = append(chunk, byte(length>>24), byte(length>>16), byte(length>>8), byte(length))
	chunk = append(chunk, 't', 'E', 'X', 't')
	chunk = append(chunk, payload...)
	crc := crc32.ChecksumIEEE(append([]byte{'t', 'E', 'X', 't'}, payload...))
	chunk = append(chunk, byte(crc>>24), byte(crc>>16), byte(crc>>8), byte(crc))

	out := make([]byte, 0, len(data)+len(chunk))
	out = append(out, data[:ihdrEnd]...)
	out = append(out, chunk...)
	out = append(out, data[ihdrEnd:]...)
	return out
}

// sanitizeTagText 去掉 tEXt 不允许的字符（NUL 与换行），并把长度限制在合理范围。
func sanitizeTagText(s string) string {
	s = strings.ReplaceAll(s, "\x00", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) > 120 {
		r = r[:120]
	}
	return string(r)
}

// hasTextCoverTag 判断 PNG 是否由新版渲染器生成。
func hasTextCoverTag(data []byte) bool {
	return bytes.Contains(data, []byte(textCoverTag))
}

// isTextCoverImage 判断缓存是否是文字封面。
// 本项目所有真实封面都会经过 resizeToWebP（输出 WebP 或 JPEG），
// 只有文字封面用 PNG 编码，因此 PNG 即代表生成出来的占位封面。
func isTextCoverImage(data []byte) bool {
	return len(data) >= 8 && bytes.Equal(data[:8], pngMagic)
}
