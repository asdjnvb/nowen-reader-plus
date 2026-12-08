package handler

import (
	"net/http"
	"path/filepath"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// WriteMetadataBack 把数据库里的元数据反向写入原文件
// （zip/cbz 写 ComicInfo.xml，epub 写 OPF）。
// POST /api/comics/:id/metadata/write-back
func (h *ComicHandler) WriteMetadataBack(c *gin.Context) {
	comicID := c.Param("id")
	comic, err := store.GetComicByID(comicID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load comic"})
		return
	}
	if comic == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Comic not found"})
		return
	}

	canManage, _ := store.UserCanManageLibrary(getUserID(c), comic.LibraryID)
	if !canManage {
		c.JSON(http.StatusForbidden, gin.H{"error": "No permission to manage this comic"})
		return
	}
	if store.IsLibraryLocked(comic.LibraryID) {
		c.JSON(http.StatusForbidden, gin.H{"error": "书库已锁定，不会修改原文件"})
		return
	}

	resolved, err := service.NewFileResolver().ResolveContentPath(comicID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "解析文件路径失败: " + err.Error()})
		return
	}
	if resolved.IsFolder {
		c.JSON(http.StatusBadRequest, gin.H{"error": "图片文件夹漫画没有可写入的元数据文件"})
		return
	}
	if !service.EmbeddedMetadataWritable(resolved.AbsolutePath) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "仅 zip / cbz / epub 支持写回原文件"})
		return
	}

	meta := service.ComicMetadata{
		Title:       comic.Title,
		Author:      comic.Author,
		Publisher:   comic.Publisher,
		Description: comic.Description,
		Language:    comic.Language,
		Genre:       comic.Genre,
		Year:        comic.Year,
		Source:      "writeback",
	}
	if err := service.WriteMetadataToFile(resolved.AbsolutePath, meta, comic.PageCount); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "写入原文件失败: " + err.Error()})
		return
	}

	service.InvalidateAllCaches()
	c.JSON(http.StatusOK, gin.H{
		"success": true,
		"file":    filepath.Base(resolved.AbsolutePath),
	})
}
