package handler

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// TagHandler handles tag-related API endpoints.
type TagHandler struct{}

// NewTagHandler creates a new TagHandler.
func NewTagHandler() *TagHandler {
	return &TagHandler{}
}

// POST /api/tags/convert-script — 把库里已有标签批量转成目标字形（繁↔简）
//
// 请求体可选 {"mode":"t2s"}；缺省时使用站点配置里的「标签繁简」。
// 目标标签已存在时会自动合并，不会留下两个同名标签。
func (h *TagHandler) ConvertScript(c *gin.Context) {
	var body struct {
		Mode string `json:"mode"`
	}
	_ = c.ShouldBindJSON(&body)

	mode := strings.ToLower(strings.TrimSpace(body.Mode))
	if mode == "" {
		mode = config.GetTagScript()
	}
	if mode == "" || mode == "off" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "标签繁简转换未启用"})
		return
	}
	result, err := store.ConvertTagScript(mode)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "转换失败", "detail": err.Error()})
		return
	}
	c.JSON(http.StatusOK, result)
}

// GET /api/tags — List all tags
func (h *TagHandler) ListTags(c *gin.Context) {
	tags, err := store.GetAllTags()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch tags"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"tags": tags})
}

// PUT /api/tags/color — Update tag color
func (h *TagHandler) UpdateTagColor(c *gin.Context) {
	var body struct {
		Name  string `json:"name"`
		Color string `json:"color"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.Name == "" || body.Color == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "name and color required"})
		return
	}

	if err := store.UpdateTagColor(body.Name, body.Color); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update tag color"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// PUT /api/tags/rename — Rename (or merge) a tag
func (h *TagHandler) RenameTag(c *gin.Context) {
	var body struct {
		OldName string `json:"oldName"`
		NewName string `json:"newName"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.OldName == "" || body.NewName == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "oldName and newName required"})
		return
	}

	if err := store.RenameTag(body.OldName, body.NewName); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to rename tag"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// DELETE /api/tags — Delete a tag entirely (removes from all comics)
func (h *TagHandler) DeleteTag(c *gin.Context) {
	var body struct {
		Name string `json:"name"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.Name == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "name required"})
		return
	}

	if err := store.DeleteTag(body.Name); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to delete tag"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// POST /api/tags/merge — Merge multiple tags into one
func (h *TagHandler) MergeTags(c *gin.Context) {
	var body struct {
		SourceNames []string `json:"sourceNames"`
		TargetName  string   `json:"targetName"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.SourceNames) == 0 || body.TargetName == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "sourceNames and targetName required"})
		return
	}

	for _, src := range body.SourceNames {
		if src != body.TargetName {
			if err := store.RenameTag(src, body.TargetName); err != nil {
				c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to merge tags"})
				return
			}
		}
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}
