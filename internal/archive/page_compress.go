package archive

import (
	"bytes"
	"fmt"
	"image"
	"image/jpeg"
	"log"
	"os/exec"
	"strconv"
	"strings"

	// 注册常见格式的解码器（Go 原生兜底与尺寸探测都要用）
	_ "image/gif"

	_ "golang.org/x/image/bmp"
	_ "golang.org/x/image/tiff"
	_ "golang.org/x/image/webp"

	xdraw "golang.org/x/image/draw"
)

// ============================================================
// 阅读页画质压缩
// ============================================================
//
// 与缩略图的 cover 裁剪不同，阅读页必须**等比缩放、绝不裁剪**：
// 裁掉边缘会破坏条漫与跨页的完整性。
//
// 编码优先级：cwebp → ffmpeg → Go 原生（只能出 JPEG）。
// 三层都失败时返回错误，由调用方回退到原图。

// CompressPageImage 把一张阅读页等比缩小到 maxWidth 以内并重新编码。
//
//   - maxWidth <= 0 或原图更窄时不做缩放，只做重新编码（体积主要靠 WebP 质量档省下来）。
//   - quality 取 1~100。
//
// 返回 (数据, MIME, 错误)。MIME 可能是 image/webp，也可能是兜底产生的 image/jpeg。
func CompressPageImage(imgData []byte, maxWidth, quality int) ([]byte, string, error) {
	return encodePageImage(imgData, maxWidth, quality)
}

// encodePageImage 是单次「缩放 + 重新编码」，压缩链路的最小单元。
func encodePageImage(imgData []byte, maxWidth, quality int) ([]byte, string, error) {
	if len(imgData) == 0 {
		return nil, "", fmt.Errorf("empty image data")
	}
	if quality <= 0 {
		quality = 75
	}
	if quality > 100 {
		quality = 100
	}

	cfg, _, err := image.DecodeConfig(bytes.NewReader(imgData))
	if err != nil {
		return nil, "", fmt.Errorf("decode image header: %w", err)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 {
		return nil, "", fmt.Errorf("invalid source dimensions: %dx%d", cfg.Width, cfg.Height)
	}

	targetW := cfg.Width
	if maxWidth > 0 && cfg.Width > maxWidth {
		targetW = maxWidth
	}

	var lastErr error

	if cwebp, lookErr := exec.LookPath("cwebp"); lookErr == nil {
		out, err := compressWithCwebp(cwebp, imgData, targetW, quality)
		if err == nil && len(out) > 0 {
			return out, "image/webp", nil
		}
		log.Printf("[page-compress] cwebp failed, falling back: %v", err)
		lastErr = err
	}

	if ffmpeg, lookErr := exec.LookPath("ffmpeg"); lookErr == nil {
		out, err := compressWithFfmpeg(ffmpeg, imgData, targetW, quality)
		if err == nil && len(out) > 0 {
			return out, "image/webp", nil
		}
		log.Printf("[page-compress] ffmpeg failed, falling back to Go native: %v", err)
		lastErr = err
	}

	out, err := compressGoNative(imgData, targetW, quality)
	if err == nil && len(out) > 0 {
		return out, "image/jpeg", nil
	}
	if lastErr != nil {
		return nil, "", fmt.Errorf("all encoders failed (last: %v, native: %v)", lastErr, err)
	}
	return nil, "", err
}

// compressWithCwebp 用 cwebp 等比缩放（高度传 0 表示按原比例自动计算）。
func compressWithCwebp(cwebpPath string, imgData []byte, width, quality int) ([]byte, error) {
	args := []string{
		"-quiet",
		"-mt",
		"-low_memory",
		"-resize", strconv.Itoa(width), "0",
		"-q", strconv.Itoa(quality),
		"-o", "-", "--", "-",
	}
	cmd := exec.Command(cwebpPath, args...)
	cmd.Stdin = bytes.NewReader(imgData)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("cwebp: %w (%s)", err, strings.TrimSpace(stderr.String()))
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("cwebp returned empty output")
	}
	return out, nil
}

// compressWithFfmpeg 用 ffmpeg 等比缩放并编码为 libwebp。
// -2 表示高度按比例取整到偶数，避免奇数高度导致编码失败。
func compressWithFfmpeg(ffmpegPath string, imgData []byte, width, quality int) ([]byte, error) {
	filter := fmt.Sprintf("scale=%d:-2", width)
	cmd := exec.Command(ffmpegPath, "-y", "-i", "pipe:0",
		"-vf", filter,
		"-c:v", "libwebp", "-quality", strconv.Itoa(quality),
		"-f", "webp", "pipe:1")
	cmd.Stdin = bytes.NewReader(imgData)

	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("ffmpeg: %w (%s)", err, strings.TrimSpace(stderr.String()))
	}
	if stdout.Len() == 0 {
		return nil, fmt.Errorf("ffmpeg returned empty output")
	}
	return stdout.Bytes(), nil
}

// compressGoNative 是没有外部编码器时的兜底：Go 标准库解码 + x/image 高质量缩放 + JPEG 编码。
// 标准库没有 WebP 编码器，所以这一层只能出 JPEG，体积节省有限但仍比原图小。
func compressGoNative(imgData []byte, width, quality int) ([]byte, error) {
	src, _, err := image.Decode(bytes.NewReader(imgData))
	if err != nil {
		return nil, fmt.Errorf("decode image: %w", err)
	}
	bounds := src.Bounds()
	srcW, srcH := bounds.Dx(), bounds.Dy()
	if srcW <= 0 || srcH <= 0 {
		return nil, fmt.Errorf("invalid source dimensions: %dx%d", srcW, srcH)
	}

	dstW, dstH := srcW, srcH
	if width > 0 && width < srcW {
		dstW = width
		dstH = int(float64(srcH) * float64(width) / float64(srcW))
		if dstH < 1 {
			dstH = 1
		}
	}

	var buf bytes.Buffer
	if dstW == srcW && dstH == srcH {
		// 尺寸不变时直接重编码，省掉一次缩放。
		if err := jpeg.Encode(&buf, src, &jpeg.Options{Quality: quality}); err != nil {
			return nil, fmt.Errorf("encode jpeg: %w", err)
		}
		return buf.Bytes(), nil
	}

	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	xdraw.CatmullRom.Scale(dst, dst.Bounds(), src, bounds, xdraw.Src, nil)
	if err := jpeg.Encode(&buf, dst, &jpeg.Options{Quality: quality}); err != nil {
		return nil, fmt.Errorf("encode jpeg: %w", err)
	}
	return buf.Bytes(), nil
}

// ============================================================
// 目标体积模式
// ============================================================
//
// 「固定宽度 + 固定质量」只能给出一个大致体积，无法回答「这一页最多多少 KB」。
// 目标体积模式按一条**从清晰到省流**的阶梯逐档重编码，拿到第一个达标的结果就停：
//
//	1. 先在原定宽度上把质量降到软下限（45），尽量保住画面尺寸；
//	2. 还超标再逐步缩小宽度（0.85 → 0.72 → 0.60 → 0.50 → 0.40），质量同步降到硬下限；
//	3. 全部档位都不达标时，返回过程中体积最小的那一版（只要比原图小就有意义）。
//
// 阶梯最多 9 次编码，且结果会被上层缓存，所以只有首次访问有额外开销。

// 质量档的三条线：软下限（开始动宽度之前）、中间档、硬下限（绝不再低）。
const (
	pageCompressSoftQuality = 45
	pageCompressMidQuality  = 35
	pageCompressMinQuality  = 30
	// pageCompressMinWidth 是缩小宽度的地板，避免把条漫压成无法阅读的小图。
	pageCompressMinWidth = 320
)

type pageCompressStep struct {
	widthFactor float64
	quality     int
}

// CompressPageImageToTarget 把阅读页压到 targetBytes 以内（尽力而为）。
//
//   - targetBytes <= 0 时退化为普通的固定宽度/质量压缩。
//   - 返回的是**第一个达标**的档位；都不达标时返回体积最小的一版。
//   - 返回值仍需由调用方确认「比原图小」，否则应回退原图。
func CompressPageImageToTarget(imgData []byte, targetBytes int64, maxWidth, quality int) ([]byte, string, error) {
	if len(imgData) == 0 {
		return nil, "", fmt.Errorf("empty image data")
	}
	if targetBytes <= 0 {
		return encodePageImage(imgData, maxWidth, quality)
	}

	cfg, _, err := image.DecodeConfig(bytes.NewReader(imgData))
	if err != nil {
		return nil, "", fmt.Errorf("decode image header: %w", err)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 {
		return nil, "", fmt.Errorf("invalid source dimensions: %dx%d", cfg.Width, cfg.Height)
	}

	q0 := quality
	if q0 <= 0 {
		q0 = 75
	}
	if q0 > 100 {
		q0 = 100
	}

	// 起始宽度：不超过原图，也不超过配置的最大宽度，且绝不放大。
	baseW := cfg.Width
	if maxWidth > 0 && maxWidth < baseW {
		baseW = maxWidth
	}

	soft := min(q0, pageCompressSoftQuality)
	mid := min(q0, pageCompressMidQuality)
	hard := min(q0, pageCompressMinQuality)

	steps := []pageCompressStep{
		{1.00, q0},
		{1.00, max(soft, q0-10)},
		{1.00, soft},
		{0.85, soft},
		{0.85, mid},
		{0.72, mid},
		{0.60, mid},
		{0.50, hard},
		{0.40, hard},
	}

	var best []byte
	var bestMime string
	tried := make(map[[2]int]bool, len(steps))

	for _, step := range steps {
		w := int(float64(baseW)*step.widthFactor + 0.5)
		if w < pageCompressMinWidth {
			w = pageCompressMinWidth
		}
		if w > cfg.Width {
			w = cfg.Width
		}
		q := step.quality
		if q < pageCompressMinQuality {
			q = pageCompressMinQuality
		}

		key := [2]int{w, q}
		if tried[key] {
			continue
		}
		tried[key] = true

		out, mime, encErr := encodePageImage(imgData, w, q)
		if encErr != nil || len(out) == 0 {
			continue
		}
		if best == nil || len(out) < len(best) {
			best, bestMime = out, mime
		}
		if int64(len(out)) <= targetBytes {
			return out, mime, nil
		}
	}

	if best == nil {
		return nil, "", fmt.Errorf("all encoders failed in target-size mode")
	}
	return best, bestMime, nil
}
