package service

import (
	"fmt"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/archive"
)

// WriteMetadataToFile 把作品当前元数据反向写入原文件：
//   - .zip / .cbz：写入或更新 ComicInfo.xml（已存在时只替换已知字段，保留 Series/Number 等）
//   - .epub：更新 OPF 里的 dc:* 元数据（保留 manifest / spine / 未知标签）
//
// 其它格式返回错误，调用方据此给出「该格式不支持」的提示。
func WriteMetadataToFile(absPath string, meta ComicMetadata, pageCount int) error {
	ext := strings.ToLower(filepath.Ext(absPath))
	switch ext {
	case ".epub":
		date := ""
		if meta.Year != nil && *meta.Year > 0 {
			date = strconv.Itoa(*meta.Year)
		}
		return archive.WriteEpubOPFMetadata(absPath, archive.EpubOPFMetadata{
			Title:       meta.Title,
			Author:      meta.Author,
			Publisher:   meta.Publisher,
			Description: meta.Description,
			Language:    meta.Language,
			Date:        date,
			Genre:       meta.Genre,
		})
	case ".zip", ".cbz":
		year := 0
		if meta.Year != nil {
			year = *meta.Year
		}
		return archive.WriteComicInfoXML(absPath, archive.ComicInfoWrite{
			Title:       meta.Title,
			Writer:      meta.Author,
			Publisher:   meta.Publisher,
			Summary:     meta.Description,
			LanguageISO: meta.Language,
			Genre:       meta.Genre,
			Year:        year,
			PageCount:   pageCount,
		})
	}
	if ext == "" {
		ext = "无扩展名"
	}
	return fmt.Errorf("不支持把元数据写回 %s 文件（仅支持 zip / cbz / epub）", ext)
}
