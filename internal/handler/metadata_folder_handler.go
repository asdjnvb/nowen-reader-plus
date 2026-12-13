package handler

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// GET /api/metadata/folder-tree — 文件夹树形结构（带元数据状态）
func (h *MetadataHandler) FolderTree(c *gin.Context) {
	tree, err := store.GetMetadataFolderTree()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get folder tree"})
		return
	}
	c.JSON(200, tree)
}

// POST /api/metadata/batch-folder — 按文件夹批量刮削
func (h *MetadataHandler) BatchFolder(c *gin.Context) {
	var body struct {
		FolderPath  string   `json:"folderPath"` // 文件夹路径前缀
		Mode        string   `json:"mode"`       // "standard"
		Scope       string   `json:"scope"`      // "missing" | "all"
		Lang        string   `json:"lang"`
		SkipCover   bool     `json:"skipCover"`
		UpdateTitle bool     `json:"updateTitle"`
		Sources     []string `json:"sources"`   // 参与搜索的数据源；留空用默认公开源
		WriteBack   *bool    `json:"writeBack"` // 成功后写回原文件；未传时默认开启
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.FolderPath == "" {
		c.JSON(400, gin.H{"error": "folderPath is required"})
		return
	}
	if body.Lang == "" {
		body.Lang = "en"
	}
	writeBack := true
	if body.WriteBack != nil {
		writeBack = *body.WriteBack
	}

	// 获取该文件夹下的所有漫画
	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	// 标记为「跳过元数据刮削」的书库不参与批量刮削。
	comicLibrary, _ := store.GetAllComicIDsAndLibraryIDs()
	skipLibraries, _ := store.GetScrapeSkippedLibraryIDs()

	var comics []store.ComicIDFilename
	for _, comic := range allComics {
		if skipLibraries[comicLibrary[comic.ID]] {
			continue
		}
		if !strings.HasPrefix(comic.Filename, body.FolderPath+"/") && comic.Filename != body.FolderPath {
			continue
		}
		if body.Scope == "missing" {
			detail, _ := store.GetComicByID(comic.ID)
			if detail != nil && detail.MetadataSource != "" {
				continue
			}
		}
		comics = append(comics, comic)
	}

	total := len(comics)
	if total == 0 {
		c.JSON(200, gin.H{"message": "No comics to scrape in this folder"})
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
		fmt.Fprintf(c.Writer, "data: %s\n\n", jsonData)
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
		sendSSE(gin.H{
			"type": "progress", "current": i + 1, "total": total,
			"comicId": comic.ID, "filename": comic.Filename,
			"status": "processing", "step": "searching",
		})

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
