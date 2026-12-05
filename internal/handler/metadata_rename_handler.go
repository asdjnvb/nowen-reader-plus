package handler

import (
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// POST /api/metadata/batch-rename — 批量重命名
func (h *MetadataHandler) BatchRename(c *gin.Context) {
	var body struct {
		Items []struct {
			ComicID  string `json:"comicId"`
			NewTitle string `json:"newTitle"`
		} `json:"items"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.Items) == 0 {
		c.JSON(400, gin.H{"error": "items array required"})
		return
	}

	success := 0
	failed := 0
	var results []gin.H

	for _, item := range body.Items {
		newTitle := strings.TrimSpace(item.NewTitle)
		if newTitle == "" {
			failed++
			results = append(results, gin.H{"comicId": item.ComicID, "status": "skipped", "message": "empty title"})
			continue
		}

		err := store.UpdateComicFields(item.ComicID, map[string]interface{}{
			"title": newTitle,
		})
		if err != nil {
			failed++
			results = append(results, gin.H{"comicId": item.ComicID, "status": "failed", "message": err.Error()})
		} else {
			success++
			results = append(results, gin.H{"comicId": item.ComicID, "status": "success", "newTitle": newTitle})
		}
	}

	c.JSON(200, gin.H{
		"success": success,
		"failed":  failed,
		"total":   len(body.Items),
		"results": results,
	})
}
