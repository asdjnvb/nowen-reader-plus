package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// StartOnlineImport 把在线书合并成 TXT / EPUB 写进指定书库，再走常规扫描入库。
// 写文件属于管理动作，要求对目标书库有 manage 权限。
func (h *SourceHandler) StartOnlineImport(c *gin.Context) {
	id := c.Param("id")
	user := middleware.GetCurrentUser(c)
	if user == nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "Unauthorized"})
		return
	}
	var payload struct {
		LibraryID string `json:"libraryId"`
		Format    string `json:"format"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil || payload.LibraryID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "libraryId is required"})
		return
	}
	canManage, permissionErr := store.UserCanManageLibrary(user.ID, payload.LibraryID)
	if permissionErr != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to check library permission"})
		return
	}
	if !canManage {
		c.JSON(http.StatusForbidden, gin.H{"error": "Forbidden: no manage permission for this library"})
		return
	}

	job, err := service.StartOnlineImport(id, service.OnlineImportOptions{
		LibraryID: payload.LibraryID,
		Format:    payload.Format,
	}, h.manager)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// OnlineImportStatus 返回导入进度，供前端轮询。
func (h *SourceHandler) OnlineImportStatus(c *gin.Context) {
	id := c.Param("id")
	job := service.OnlineImportStatus(id)
	if job == nil {
		c.JSON(http.StatusOK, gin.H{"job": nil})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// CancelOnlineImport 中止正在运行的导入任务。
func (h *SourceHandler) CancelOnlineImport(c *gin.Context) {
	id := c.Param("id")
	cancelled := service.CancelOnlineImport(id)
	c.JSON(http.StatusOK, gin.H{"cancelled": cancelled})
}
