package handler

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// GET /api/library/facets — 书库筛选行的可选项（标签、原作）
//
// 查询参数与 /api/comics 一致：category、tags、publisher、contentType、
// readingStatus、favorites、uncategorized、untagged、libraryIds、directoryPath。
// 三个维度互相约束，但每个维度都不受自身已选值限制（标签可换、原作可换）。
func (h *ComicHandler) ListLibraryFacets(c *gin.Context) {
	scope, ok := resolveComicListScope(c)
	if !ok {
		return
	}
	contentType := c.Query("contentType")
	if contentType == "online" {
		// 在线书架不绑定文件书库，权限范围不适用（与列表接口保持一致）。
		scope = resolvedComicListScope{}
	}

	var tags []string
	for _, part := range strings.Split(c.Query("tags"), ",") {
		if name := strings.TrimSpace(part); name != "" {
			tags = append(tags, name)
		}
	}

	facets, err := store.GetLibraryFacets(store.ComicListOptions{
		Category:         c.Query("category"),
		ContentType:      contentType,
		Publisher:        c.Query("publisher"),
		Tags:             tags,
		ReadingStatus:    c.Query("readingStatus"),
		FavoritesOnly:    c.Query("favorites") == "true",
		Uncategorized:    c.Query("uncategorized") == "true",
		Untagged:         c.Query("untagged") == "true",
		UserID:           getUserID(c),
		FilterLibraryIDs: scope.FilterLibraryIDs,
		LibraryIDs:       scope.LibraryIDs,
		DirectoryPath:    scope.DirectoryPath,
	})
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to compute library facets"})
		return
	}

	c.Header("Cache-Control", "private, max-age=15, stale-while-revalidate=60")
	c.JSON(http.StatusOK, facets)
}
