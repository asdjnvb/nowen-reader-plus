package handler

import (
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
)

// RenameFile 修改本地漫画/小说的文件名（仅文件名，不含目录）。
// 磁盘改名并迁移数据库身份（漫画 ID 由相对路径推导，改名后 ID 会变化），
// 阅读进度、书签、标签、分享与缓存全部保留。
// POST /api/comics/:id/rename-file  body: {"filename": "新文件名（文件须保留原扩展名）"}
func (h *ComicHandler) RenameFile(c *gin.Context) {
	comicID := c.Param("id")
	var body struct {
		Filename string `json:"filename"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	result, err := service.RenameComicFile(comicID, body.Filename)
	if err != nil {
		var renameErr *service.RenameFileError
		if errors.As(err, &renameErr) {
			c.JSON(renameErr.Status, gin.H{"error": renameErr.Message})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"success":      true,
		"id":           result.ID,
		"oldId":        result.OldID,
		"filename":     result.Filename,
		"relativePath": result.RelativePath,
		"isFolder":     result.IsFolder,
	})
}
