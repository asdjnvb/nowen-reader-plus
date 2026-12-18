package handler

import (
	"database/sql"
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// MoveToLibrary 把整个系列（全部卷 + 系列记录）转移到目标书库。
// 系列 ID 保持不变，卷 ID 随书库变化；任一卷失败则整部回滚。
// POST /api/series/:id/move-to-library
// body: {"targetLibraryId":"目标书库ID"}
func (h *SeriesHandler) MoveToLibrary(c *gin.Context) {
	seriesID := strings.TrimSpace(c.Param("id"))
	if seriesID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "series id is required"})
		return
	}
	var body struct {
		TargetLibraryID  string `json:"targetLibraryId"`
		ConflictStrategy string `json:"conflictStrategy"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}
	targetLibraryID := strings.TrimSpace(body.TargetLibraryID)
	if targetLibraryID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "目标书库不能为空"})
		return
	}

	user := middleware.GetCurrentUser(c)
	if user == nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "Unauthorized"})
		return
	}
	sourceLibraryID, err := store.SeriesLibraryID(seriesID)
	if err == sql.ErrNoRows {
		c.JSON(http.StatusNotFound, gin.H{"error": "系列不存在"})
		return
	}
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load comic series"})
		return
	}
	if ok, err := store.UserCanManageLibrary(user.ID, sourceLibraryID); err != nil || !ok {
		c.JSON(http.StatusForbidden, gin.H{"error": "没有该系列所属书库的管理权限"})
		return
	}
	if ok, err := store.UserCanManageLibrary(user.ID, targetLibraryID); err != nil || !ok {
		c.JSON(http.StatusForbidden, gin.H{"error": "没有目标书库的管理权限"})
		return
	}

	result, err := service.MoveSeriesToLibrary(seriesID, targetLibraryID, body.ConflictStrategy)
	if err != nil {
		writeMoveError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"success":          true,
		"seriesId":         result.SeriesID,
		"libraryId":        result.LibraryID,
		"rootRelativePath": result.RootRelativePath,
		"coverComicId":     result.CoverComicID,
		"moved":            result.Moved,
		"count":            len(result.Moved),
	})
}
