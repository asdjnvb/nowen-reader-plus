package handler

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func (h *MetadataHandler) Batch(c *gin.Context) {
	var body struct {
		Mode        string `json:"mode"` // "all" or "missing"
		Lang        string `json:"lang"`
		UpdateTitle bool   `json:"updateTitle"` // 是否同时更新书名/漫画名
		SkipCover   bool   `json:"skipCover"`   // P2-A: 不替换封面
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		body.Mode = "all"
		body.Lang = "en"
	}
	if body.Lang == "" {
		body.Lang = "en"
	}

	// Get all comics
	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	// If mode=missing, filter to only those without metadata
	var comics []store.ComicIDFilename
	if body.Mode == "missing" {
		for _, comic := range allComics {
			detail, _ := store.GetComicByID(comic.ID)
			if detail != nil && detail.MetadataSource == "" {
				comics = append(comics, comic)
			}
		}
	} else {
		comics = allComics
	}

	total := len(comics)

	// SSE headers
	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")
	c.Writer.Flush()

	sendSSE := func(data interface{}) {
		jsonData, _ := json.Marshal(data)
		fmt.Fprintf(c.Writer, "data: %s\n\n", string(jsonData))
		c.Writer.Flush()
	}

	sendSSE(gin.H{"type": "start", "total": total})

	success := 0
	failed := 0

	for i, comic := range comics {
		progress := gin.H{
			"type":     "progress",
			"current":  i + 1,
			"total":    total,
			"comicId":  comic.ID,
			"filename": comic.Filename,
		}

		resolved, err := service.GlobalFileResolver.ResolveContentPath(comic.ID)
		if err != nil || resolved.AbsolutePath == "" {
			failed++
			continue
		}
		filePath := resolved.AbsolutePath

		isNovel := service.IsNovelFilename(comic.Filename)

		// 如果是文件夹漫画，跳过：优先尝试从 EPUB OPF 提取本地元数据
		if isNovel && filePath != "" {
			ext := strings.ToLower(filepath.Ext(comic.Filename))
			if ext == ".epub" {
				epubMeta, err := service.ExtractEpubMetadata(filePath)
				if err == nil && epubMeta != nil && epubMeta.Title != "" {
					_, err := service.ApplyMetadata(comic.ID, *epubMeta, body.Lang, body.UpdateTitle, service.ApplyOption{SkipCover: body.SkipCover})
					if err == nil {
						progress["status"] = "success"
						progress["source"] = "epub_opf"
						if body.UpdateTitle && epubMeta.Title != "" {
							progress["matchTitle"] = epubMeta.Title
						}
						sendSSE(progress)
						success++
						continue
					}
				}
			}
		}

		// 漫画文件：尝试从 ComicInfo.xml 提取
		if !isNovel && filePath != "" {
			comicInfo, _ := service.ExtractComicInfoFromArchive(filePath)
			if comicInfo != nil && comicInfo.Title != "" {
				_, err := service.ApplyMetadata(comic.ID, *comicInfo, body.Lang, body.UpdateTitle, service.ApplyOption{SkipCover: body.SkipCover})
				if err == nil {
					progress["status"] = "success"
					progress["source"] = "comicinfo"
					if body.UpdateTitle && comicInfo.Title != "" {
						progress["matchTitle"] = comicInfo.Title
					}
					sendSSE(progress)
					success++
					continue
				}
			}
		}

		// Online search fallback — 优先使用标题
		searchQuery := service.BuildSearchQuery(comic.Title, comic.Filename)
		if searchQuery == "" {
			progress["status"] = "skipped"
			progress["message"] = "No search query"
			sendSSE(progress)
			failed++
			continue
		}

		// 批量在线搜索限流：每次请求之间间隔 1.5 秒，避免触发外部 API 的 429
		time.Sleep(1500 * time.Millisecond)

		// 根据文件名自动判断内容类型
		batchContentType := "comic"
		if service.IsNovelFilename(comic.Filename) {
			batchContentType = "novel"
		}

		results := service.SearchMetadata(searchQuery, nil, body.Lang, batchContentType)
		if len(results) > 0 {
			_, err := service.ApplyMetadata(comic.ID, results[0], body.Lang, body.UpdateTitle, service.ApplyOption{SkipCover: body.SkipCover})
			if err == nil {
				progress["status"] = "success"
				progress["source"] = results[0].Source
				if body.UpdateTitle && results[0].Title != "" {
					progress["matchTitle"] = results[0].Title
				}
				sendSSE(progress)
				success++
				continue
			}
		}

		progress["status"] = "failed"
		progress["message"] = "No metadata found"
		sendSSE(progress)
		failed++
	}

	sendSSE(gin.H{
		"type":    "complete",
		"total":   total,
		"success": success,
		"failed":  failed,
	})
}

// POST /api/metadata/translate-batch — SSE stream（多引擎支持）
func (h *MetadataHandler) TranslateBatch(c *gin.Context) {
	var body struct {
		TargetLang string                  `json:"targetLang"`
		Engine     service.TranslateEngine `json:"engine"` // 可选，指定翻译引擎
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.TargetLang == "" {
		c.JSON(400, gin.H{"error": "targetLang is required"})
		return
	}

	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	total := len(allComics)

	// SSE headers
	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")
	c.Writer.Flush()

	sendSSE := func(data interface{}) {
		jsonData, _ := json.Marshal(data)
		fmt.Fprintf(c.Writer, "data: %s\n\n", string(jsonData))
		c.Writer.Flush()
	}

	sendSSE(gin.H{"type": "start", "total": total})

	translated := 0
	skipped := 0
	failed := 0
	// 已经是目标语言而无需处理的条目单独计数，方便前端解释"为什么没变"
	alreadyTarget := 0
	noEngine := 0

	percentOf := func(index int) int {
		if total <= 0 {
			return 100
		}
		value := (index + 1) * 100 / total
		if value > 100 {
			value = 100
		}
		return value
	}

	for i, comic := range allComics {
		percent := percentOf(i)
		label := comic.Title
		if label == "" {
			label = comic.Filename
		}

		detail, err := store.GetComicByID(comic.ID)
		if err != nil || detail == nil {
			sendSSE(gin.H{"type": "progress", "current": i + 1, "total": total, "percent": percent, "status": "skipped", "title": label, "reason": "not-found"})
			skipped++
			continue
		}

		// 构建待翻译字段
		fields := map[string]string{}
		if detail.Title != "" {
			fields["title"] = detail.Title
		}
		if detail.Description != "" {
			fields["description"] = detail.Description
		}
		if detail.Genre != "" {
			fields["genre"] = detail.Genre
		}

		if len(fields) == 0 {
			sendSSE(gin.H{"type": "progress", "current": i + 1, "total": total, "percent": percent, "status": "skipped", "title": label, "reason": "empty"})
			skipped++
			continue
		}

		// 使用多引擎翻译服务
		result, err := service.TranslateMetadataFieldsMultiEngine(fields, body.TargetLang, body.Engine)
		if err != nil {
			sendSSE(gin.H{
				"type": "progress", "current": i + 1, "total": total, "percent": percent,
				"status": "failed", "comicId": comic.ID, "title": label,
				"error": err.Error(),
			})
			failed++
			continue
		}

		if result == nil || len(result.Fields) == 0 {
			// 区分"本来就无需翻译"和"需要翻译但没引擎可用"，后者要让用户去配置
			if result != nil && result.Untranslated > 0 {
				noEngine++
				failed++
				sendSSE(gin.H{
					"type": "progress", "current": i + 1, "total": total, "percent": percent,
					"status": "failed", "comicId": comic.ID, "title": label,
					"reason": "engine-unavailable",
					"error": "没有可用的翻译引擎，请在设置-站点配置-翻译引擎中配置或启用在线引擎",
				})
				continue
			}
			alreadyTarget++
			skipped++
			sendSSE(gin.H{
				"type": "progress", "current": i + 1, "total": total, "percent": percent,
				"status": "skipped", "comicId": comic.ID, "title": label,
				"reason": "already-target-language",
			})
			continue
		}

		updates := map[string]interface{}{}
		for k, v := range result.Fields {
			// 结果与原文一致时不要写库，避免无意义的更新时间变化
			if v != "" && v != fields[k] {
				updates[k] = v
			}
		}

		if len(updates) > 0 {
			_ = store.UpdateComicFields(comic.ID, updates)
			translated++
			sendSSE(gin.H{
				"type": "progress", "current": i + 1, "total": total, "percent": percent,
				"status": "translated", "comicId": comic.ID, "title": label,
				"engine": string(result.Engine), "cached": result.Cached,
			})
		} else {
			alreadyTarget++
			skipped++
			sendSSE(gin.H{
				"type": "progress", "current": i + 1, "total": total, "percent": percent,
				"status": "skipped", "comicId": comic.ID, "title": label, "reason": "unchanged",
			})
		}
	}

	sendSSE(gin.H{
		"type":          "done",
		"total":         total,
		"translated":    translated,
		"skipped":       skipped,
		"failed":        failed,
		"alreadyTarget": alreadyTarget,
		"engineUnavailable": noEngine,
		"percent":       100,
	})
}

// GET /api/metadata/stats — 元数据统计概览
func (h *MetadataHandler) Stats(c *gin.Context) {
	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	total := len(allComics)
	withMeta := 0
	missing := 0

	for _, comic := range allComics {
		detail, _ := store.GetComicByID(comic.ID)
		if detail != nil && detail.MetadataSource != "" {
			withMeta++
		} else {
			missing++
		}
	}

	c.JSON(200, gin.H{
		"total":        total,
		"withMetadata": withMeta,
		"missing":      missing,
	})
}
