package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// PublisherHandler 管理「原作」（Comic.publisher）。
type PublisherHandler struct{}

func NewPublisherHandler() *PublisherHandler {
	return &PublisherHandler{}
}

// GET /api/publishers — 列出所有原作及作品数
func (h *PublisherHandler) ListPublishers(c *gin.Context) {
	items, err := store.GetAllPublishers()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch publishers"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"publishers": items})
}

// PUT /api/publishers/rename — 重命名（或合并）原作
func (h *PublisherHandler) RenamePublisher(c *gin.Context) {
	var body struct {
		OldName string `json:"oldName"`
		NewName string `json:"newName"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.OldName == "" || body.NewName == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "oldName and newName required"})
		return
	}
	if err := store.RenamePublisher(body.OldName, body.NewName); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to rename publisher"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// DELETE /api/publishers — 删除原作（清空名下作品的 publisher）
func (h *PublisherHandler) DeletePublisher(c *gin.Context) {
	var body struct {
		Name string `json:"name"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.Name == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "name required"})
		return
	}
	if err := store.DeletePublisher(body.Name); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to delete publisher"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// POST /api/publishers/merge — 合并多个原作
func (h *PublisherHandler) MergePublishers(c *gin.Context) {
	var body struct {
		SourceNames []string `json:"sourceNames"`
		TargetName  string   `json:"targetName"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.SourceNames) == 0 || body.TargetName == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "sourceNames and targetName required"})
		return
	}
	if err := store.MergePublishers(body.SourceNames, body.TargetName); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to merge publishers"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}
