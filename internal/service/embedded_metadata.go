package service

import (
	"log"
	"path/filepath"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ReadEmbeddedMetadata 读取文件内嵌元数据：
//   - .epub 走 OPF（title / creator / publisher / description / language / subject / date）
//   - .zip / .cbz / .rar / .cbr / .7z / .cb7 走压缩包内的 ComicInfo.xml
//
// 其它格式（pdf、图片文件夹、txt 等）返回 nil。
func ReadEmbeddedMetadata(absPath string) *ComicMetadata {
	ext := strings.ToLower(filepath.Ext(absPath))
	switch ext {
	case ".epub":
		meta, err := ExtractEpubMetadata(absPath)
		if err != nil {
			log.Printf("[embedded-meta] 读取 epub 元数据失败 %s: %v", absPath, err)
			return nil
		}
		return meta
	case ".zip", ".cbz", ".rar", ".cbr", ".7z", ".cb7":
		meta, err := ExtractComicInfoFromArchive(absPath)
		if err != nil {
			log.Printf("[embedded-meta] 读取 ComicInfo 失败 %s: %v", absPath, err)
			return nil
		}
		return meta
	}
	return nil
}

// EmbeddedMetadataWritable 判断该文件格式是否支持把元数据写回原文件。
func EmbeddedMetadataWritable(absPath string) bool {
	switch strings.ToLower(filepath.Ext(absPath)) {
	case ".epub", ".zip", ".cbz":
		return true
	}
	return false
}

// applyEmbeddedMetadataToComic 把入库时读到的内嵌元数据写入刚创建的作品，
// 并把「类型」按标签系统的规则同步成标签（与手动改元数据的行为保持一致）。
func applyEmbeddedMetadataToComic(comicID string, meta *ComicMetadata) {
	if meta == nil || strings.TrimSpace(comicID) == "" {
		return
	}
	err := store.ApplyEmbeddedComicMetadata(comicID, store.EmbeddedComicMetadata{
		Title:       strings.TrimSpace(meta.Title),
		Author:      strings.TrimSpace(meta.Author),
		Publisher:   strings.TrimSpace(meta.Publisher),
		Description: strings.TrimSpace(meta.Description),
		Language:    strings.TrimSpace(meta.Language),
		Genre:       strings.TrimSpace(meta.Genre),
		Year:        meta.Year,
		Source:      meta.Source,
	})
	if err != nil {
		log.Printf("[embedded-meta] 写入内嵌元数据失败 %s: %v", comicID, err)
		return
	}

	names := splitMetadataGenreTokens(meta.Genre)
	if len(names) > 0 {
		if err := store.AddTagsToComic(comicID, names); err != nil {
			log.Printf("[embedded-meta] 同步类型标签失败 %s: %v", comicID, err)
		}
	}
}

// splitMetadataGenreTokens 拆分类型字符串（逗号 / 顿号 / 分号 / 竖线），去重去空。
func splitMetadataGenreTokens(value string) []string {
	if strings.TrimSpace(value) == "" {
		return nil
	}
	parts := strings.FieldsFunc(value, func(r rune) bool {
		switch r {
		case ',', '，', '、', ';', '；', '|', '/':
			return true
		}
		return false
	})
	seen := make(map[string]bool, len(parts))
	names := make([]string, 0, len(parts))
	for _, part := range parts {
		name := strings.TrimSpace(part)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		names = append(names, name)
	}
	return names
}
