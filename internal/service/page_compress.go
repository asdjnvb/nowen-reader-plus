package service

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/nowen-reader/nowen-reader/internal/archive"
)

// ============================================================
// 阅读页画质压缩（按需生成 + 磁盘缓存）
// ============================================================

// PageCompressOptions 描述一次页面压缩请求的期望参数。
// 零值表示「不压缩」，直接返回原图。
type PageCompressOptions struct {
	Enabled        bool
	ThresholdBytes int64 // 单页原始体积超过该值才压缩
	MaxWidth       int   // 压缩后的最大宽度（像素）
	Quality        int   // 1~100
	// TargetBytes > 0 时启用「目标体积」模式：逐档降质/降宽直到体积达标。
	// 0 表示沿用固定宽度 + 固定质量的老行为。
	TargetBytes int64
}

// PageCompressResult 是一次页面请求的最终结论。
type PageCompressResult struct {
	File           *PageFile
	Compressed     bool  // 本次是否返回了压缩版
	OriginalSize   int64 // 原图体积（字节）
	CompressedSize int64 // 实际返回体积（字节）
}

// compressCacheDir 返回压缩变体的缓存目录。
// 与原图缓存目录同级但分开，避免和原图的页索引互相干扰，
// 并且能被「按作品清缓存」的整体删除一并回收。
func compressCacheDir(readerDir string) string {
	return readerDir + "-c"
}

// GetPageFileCompressed 返回某页的（可能是压缩版的）缓存文件。
//
// 规则：
//   - 未启用、原图体积未超过阈值、或显式要求原图时，直接返回原图；
//   - 压缩失败、或压缩后反而更大时，回退到原图，绝不让用户拿到更差的图；
//   - 压缩结果按「阈值 + 最大宽度 + 质量」签名落盘，参数变了自动重新生成。
func GetPageFileCompressed(comicID string, page int, opts PageCompressOptions) (*PageCompressResult, error) {
	original, err := GetPageFile(comicID, page)
	if err != nil {
		return nil, err
	}
	result := &PageCompressResult{File: original, OriginalSize: original.Size, CompressedSize: original.Size}

	if !opts.Enabled || opts.ThresholdBytes <= 0 || original.Size <= opts.ThresholdBytes {
		return result, nil
	}
	// 目标体积模式下，原图本身已经达标就不必再压一次。
	if opts.TargetBytes > 0 && original.Size <= opts.TargetBytes {
		return result, nil
	}

	fp, _, err := FindComicFilePath(comicID)
	if err != nil {
		return result, nil
	}
	info, err := os.Stat(fp)
	if err != nil {
		return result, nil
	}

	dir := compressCacheDir(readerCacheDir(comicID, fp, info))
	// 压缩结果到底是 WebP 还是兜底的 JPEG，取决于机器上有没有 cwebp / ffmpeg，
	// 所以查找时两种扩展名都要试，写入时按实际编码选扩展名。
	path := ""
	for _, ext := range []string{".webp", ".jpg"} {
		candidate := filepath.Join(dir, compressVariantName(page, opts, ext))
		if describeCachedVariant(candidate) != nil {
			path = candidate
			break
		}
	}

	if file := describeCachedVariant(path); file != nil {
		// 压缩版必须真的更小才有意义。
		if file.Size < original.Size {
			result.File = file
			result.Compressed = true
			result.CompressedSize = file.Size
			return result, nil
		}
		_ = os.Remove(path)
	}

	// 并发去重的 key 必须指定到具体页与参数，不能用可能为空的 path。
	key := fmt.Sprintf("compress|%s|%d|%d|%d|%d", dir, page, opts.MaxWidth, opts.Quality, opts.TargetBytes)
	call, owner := reservePageFile(key)
	if !owner {
		<-call.done
		if call.err == nil && call.file != nil && call.file.Size < original.Size {
			result.File = call.file
			result.Compressed = true
			result.CompressedSize = call.file.Size
		}
		return result, nil
	}
	var variant *PageFile
	defer func() { finishPageFile(key, call, variant, err) }()

	// 外部编码器很吃 CPU，并发度与页面解压共用同一组槽位，避免压垮机器。
	pageExtractSlots <- struct{}{}
	defer func() { <-pageExtractSlots }()

	if file := describeCachedVariant(path); file != nil && file.Size < original.Size {
		variant = file
		result.File = file
		result.Compressed = true
		result.CompressedSize = file.Size
		return result, nil
	}

	data, readErr := os.ReadFile(original.Path)
	if readErr != nil {
		// 读不出原图就照常返回原图路径，交给 handler 走正常错误流程。
		return result, nil
	}

	var out []byte
	var mime string
	var compErr error
	if opts.TargetBytes > 0 {
		out, mime, compErr = archive.CompressPageImageToTarget(data, opts.TargetBytes, opts.MaxWidth, opts.Quality)
	} else {
		out, mime, compErr = archive.CompressPageImage(data, opts.MaxWidth, opts.Quality)
	}
	if compErr != nil || len(out) == 0 || int64(len(out)) >= original.Size {
		return result, nil
	}
	if mime == "" {
		mime = archive.ThumbnailMimeType(out)
	}

	if err = os.MkdirAll(dir, 0755); err != nil {
		return result, nil
	}
	// 扩展名必须与实际编码一致，否则 Content-Type 会跟实际字节对不上。
	path = filepath.Join(dir, compressVariantName(page, opts, imageExtension(mime)))
	tmp, err := os.CreateTemp(dir, ".cz-*.tmp")
	if err != nil {
		return result, nil
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if _, err = tmp.Write(out); err != nil {
		tmp.Close()
		return result, nil
	}
	if err = tmp.Close(); err != nil {
		return result, nil
	}
	if err = os.Rename(tmpName, path); err != nil {
		return result, nil
	}

	file, err := describePageFile(path)
	if err != nil {
		return result, nil
	}
	// describePageFile 按扩展名推断 MIME，这里以实际编码为准。
	file.MimeType = mime
	variant = file
	result.File = file
	result.Compressed = true
	result.CompressedSize = file.Size
	return result, nil
}

// compressVariantName 生成压缩变体的缓存文件名。
//
// 目标体积模式必须和固定模式分开命名：两者参数不同却可能算出同一个
// 「宽度 + 质量」，混用会让某一方命中另一方的缓存。
func compressVariantName(page int, opts PageCompressOptions, ext string) string {
	if opts.TargetBytes > 0 {
		return fmt.Sprintf("%d-t%d-%d-%d%s", page, opts.TargetBytes/1024, opts.MaxWidth, opts.Quality, ext)
	}
	return fmt.Sprintf("%d-%d-%d%s", page, opts.MaxWidth, opts.Quality, ext)
}

// describeCachedVariant 读取一个已存在的压缩变体，不存在时返回 nil。
//
// MIME 一律从实际字节探测，不信扩展名：
// 旧版本留下的缓存文件可能是“JPEG 字节 + .webp 名字”，
// 按扩展名给 Content-Type 会误导浏览器。
func describeCachedVariant(path string) *PageFile {
	if path == "" {
		return nil
	}
	if _, err := os.Stat(path); err != nil {
		return nil
	}
	file, err := describePageFile(path)
	if err != nil {
		return nil
	}
	if mime := sniffImageMime(path); mime != "" {
		file.MimeType = mime
	}
	return file
}

// sniffImageMime 读文件头部字节判断实际图像类型。
func sniffImageMime(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	head := make([]byte, 512)
	n, _ := f.Read(head)
	if n <= 0 {
		return ""
	}
	return archive.ThumbnailMimeType(head[:n])
}
