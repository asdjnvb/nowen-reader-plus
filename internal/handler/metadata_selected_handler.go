package handler

import (
	"encoding/json"
	"fmt"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func (h *MetadataHandler) BatchSelected(c *gin.Context) {
	var body struct {
		ComicIDs    []string `json:"comicIds"`
		Lang        string   `json:"lang"`
		UpdateTitle bool     `json:"updateTitle"`
		SkipCover   bool     `json:"skipCover"` // P2-A: 不替换封面
		Sources     []string `json:"sources"`   // 参与搜索的数据源；留空用默认公开源
		WriteBack   *bool    `json:"writeBack"` // 成功后写回原文件；未传时默认开启
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.ComicIDs) == 0 {
		c.JSON(400, gin.H{"error": "comicIds array required"})
		return
	}
	if body.Lang == "" {
		body.Lang = "en"
	}
	writeBack := true
	if body.WriteBack != nil {
		writeBack = *body.WriteBack
	}

	// 获取所有选中漫画的信息（含标题，用于智能搜索）
	type comicItem struct {
		ID       string
		Filename string
		Title    string
	}
	var comics []comicItem
	for _, id := range body.ComicIDs {
		detail, err := store.GetComicByID(id)
		if err != nil || detail == nil {
			continue
		}
		comics = append(comics, comicItem{ID: detail.ID, Filename: detail.Filename, Title: detail.Title})
	}

	total := len(comics)
	if total == 0 {
		c.JSON(400, gin.H{"error": "No valid comics found"})
		return
	}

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

	opts := service.BatchScrapeOptions{
		Lang:        body.Lang,
		Sources:     body.Sources,
		UpdateTitle: body.UpdateTitle,
		SkipCover:   body.SkipCover,
		WriteBack:   writeBack,
	}

	success := 0
	review := 0
	failed := 0

	for i, comic := range comics {
		outcome := service.ScrapeOne(comic.ID, comic.Title, comic.Filename, opts)
		sendSSE(scrapeProgressEvent(i+1, total, comic.ID, comic.Filename, outcome))

		switch outcome.Status {
		case "success":
			success++
		case "review":
			review++
		default:
			failed++
		}
	}

	sendSSE(gin.H{
		"type":    "complete",
		"total":   total,
		"success": success,
		"review":  review,
		"failed":  failed,
	})
}

// POST /api/metadata/clear — 清除选中项的元数据
func (h *MetadataHandler) ClearMetadata(c *gin.Context) {
	var body struct {
		ComicIDs []string `json:"comicIds"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.ComicIDs) == 0 {
		c.JSON(400, gin.H{"error": "comicIds array required"})
		return
	}

	cleared := 0
	for _, id := range body.ComicIDs {
		err := store.UpdateComicFields(id, map[string]interface{}{
			"author":         "",
			"publisher":      "",
			"description":    "",
			"genre":          "",
			"language":       "",
			"metadataSource": "",
			"coverImageUrl":  "",
		})
		if err == nil {
			cleared++
		}
	}

	c.JSON(200, gin.H{"success": true, "cleared": cleared})
}

// POST /api/metadata/batch-rename — 批量重命名书籍标题
