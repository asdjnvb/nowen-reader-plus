package handler

import (
	"errors"
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// MoveToLibrary 把单本漫画转移到目标书库（二期：同盘移动，跨盘自动复制校验回退；
// 冲突策略 fail 默认 / rename 自动加后缀）。磁盘文件移动 + 单事务身份迁移，
// 阅读进度、书签、标签、分类、分享、偏好等全部保留；系列内卷须走系列转移。
// POST /api/comics/:id/move-to-library
// body: {"targetLibraryId":"目标书库ID","conflictStrategy":"fail|rename"}
func (h *ComicHandler) MoveToLibrary(c *gin.Context) {
	comicID := c.Param("id")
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

	// 源书库管理权限已由 RequireComicManagePermission 校验；这里再校验目标书库管理权限。
	if uid := getUserID(c); uid != "" {
		ok, err := store.UserCanManageLibrary(uid, targetLibraryID)
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to check target library permission"})
			return
		}
		if !ok {
			c.JSON(http.StatusForbidden, gin.H{"error": "没有目标书库的管理权限"})
			return
		}
	}

	result, err := service.MoveComicToLibraryWithStrategy(comicID, targetLibraryID, body.ConflictStrategy)
	if err != nil {
		writeMoveError(c, err)
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"success":      true,
		"id":           result.ID,
		"oldId":        result.OldID,
		"libraryId":    result.LibraryID,
		"filename":     result.Filename,
		"relativePath": result.RelativePath,
		"isFolder":     result.IsFolder,
	})
}

// MoveComicsToLibrary 批量转移书库（整批原子）。
// 支持漫画 ID 与书架系列虚拟 ID（series-<id>，自动展开为系列全部卷）；
// 系列内卷必须整部一起转移。冲突策略：fail / skip / rename。
// POST /api/comics/move-to-library
// body: {"comicIds":["..."],"targetLibraryId":"...","conflictStrategy":"fail|skip|rename"}
// （同时兼容字段名 ids）
func (h *ComicHandler) MoveComicsToLibrary(c *gin.Context) {
	var body struct {
		ComicIDs         []string `json:"comicIds"`
		IDs              []string `json:"ids"`
		TargetLibraryID  string   `json:"targetLibraryId"`
		ConflictStrategy string   `json:"conflictStrategy"`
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
	ids := make([]string, 0, len(body.ComicIDs)+len(body.IDs))
	ids = append(ids, body.ComicIDs...)
	ids = append(ids, body.IDs...)
	if len(ids) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请选择要转移的漫画"})
		return
	}

	uid := getUserID(c)
	if uid != "" {
		ok, err := store.UserCanManageLibrary(uid, targetLibraryID)
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to check target library permission"})
			return
		}
		if !ok {
			c.JSON(http.StatusForbidden, gin.H{"error": "没有目标书库的管理权限"})
			return
		}
		// 逐项校验源书库管理权限（系列虚拟 ID 按其所属书库校验）。
		for _, raw := range ids {
			id := strings.TrimSpace(raw)
			if id == "" {
				continue
			}
			var sourceLibID string
			if strings.HasPrefix(id, "series-") {
				seriesID := strings.TrimPrefix(id, "series-")
				libID, err := store.SeriesLibraryID(seriesID)
				if err == nil {
					sourceLibID = libID
				}
			} else {
				comic, err := store.GetComicByID(id)
				if err == nil && comic != nil {
					sourceLibID = comic.LibraryID
				}
			}
			if sourceLibID == "" {
				continue
			}
			canManage, err := store.UserCanManageLibrary(uid, sourceLibID)
			if err != nil {
				c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to check comic library permission"})
				return
			}
			if !canManage {
				c.JSON(http.StatusForbidden, gin.H{"error": "没有部分所选漫画所属书库的管理权限"})
				return
			}
		}
	}

	result, err := service.MoveComicsToLibrary(ids, targetLibraryID, body.ConflictStrategy)
	if err != nil {
		writeMoveError(c, err)
		return
	}
	moved := result.Moved
	if moved == nil {
		moved = []service.MoveComicToLibraryResult{}
	}
	skipped := result.Skipped
	if skipped == nil {
		skipped = []service.SkippedMoveItem{}
	}
	c.JSON(http.StatusOK, gin.H{
		"success":         true,
		"targetLibraryId": result.TargetLibraryID,
		"moved":           moved,
		"skipped":         skipped,
		"count":           len(moved),
		"skippedCount":    len(skipped),
	})
}

// writeMoveError 统一输出书库转移错误（RenameFileError 携带状态码）。
func writeMoveError(c *gin.Context, err error) {
	var moveErr *service.RenameFileError
	if errors.As(err, &moveErr) {
		c.JSON(moveErr.Status, gin.H{"error": moveErr.Message})
		return
	}
	c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
}
