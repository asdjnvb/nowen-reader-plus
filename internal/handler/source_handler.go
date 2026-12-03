package handler

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/source"
)

// SourceHandler exposes online book sources. All content calls go through the
// source.Manager so caching, adult gating and image host policy stay enforced.
type SourceHandler struct {
	manager *source.Manager
}

func NewSourceHandler() *SourceHandler {
	return &SourceHandler{manager: source.DefaultManager}
}

func sourceError(c *gin.Context, err error) {
	message := err.Error()
	status := http.StatusBadGateway
	switch {
	case strings.Contains(message, "not found"):
		status = http.StatusNotFound
	case strings.Contains(message, "disabled") || strings.Contains(message, "adult sources"):
		status = http.StatusForbidden
	case strings.Contains(message, "required") || strings.Contains(message, "unknown") ||
		strings.Contains(message, "invalid") || strings.Contains(message, "does not support"):
		status = http.StatusBadRequest
	}
	c.JSON(status, gin.H{"error": message})
}

func publicInstance(instance source.Instance) gin.H {
	return gin.H{
		"id":       instance.ID,
		"name":     instance.Name,
		"provider": instance.Provider,
		"baseUrl":  instance.BaseURL,
		"enabled":  instance.Enabled,
		"adult":    instance.Adult,
	}
}

// GET /api/sources — providers plus instances visible to the current user.
func (h *SourceHandler) List(c *gin.Context) {
	instances, err := source.ListInstances()
	if err != nil {
		sourceError(c, err)
		return
	}
	visible := make([]gin.H, 0, len(instances))
	for _, instance := range instances {
		if instance.Enabled {
			visible = append(visible, publicInstance(instance))
		}
	}
	c.JSON(http.StatusOK, gin.H{
		"providers": source.RegisteredProviders(),
		"instances": visible,
	})
}

func (h *SourceHandler) ListProviders(c *gin.Context) {
	c.JSON(http.StatusOK, gin.H{"providers": source.RegisteredProviders()})
}

func (h *SourceHandler) ListInstances(c *gin.Context) {
	instances, err := source.ListInstances()
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instances": instances})
}

func (h *SourceHandler) CreateInstance(c *gin.Context) {
	var payload source.Instance
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	user := middleware.GetCurrentUser(c)
	if user == nil && payload.ID != "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "id is assigned by the server"})
		return
	}
	payload.ID = ""
	instance, err := source.SaveInstance(payload)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instance": instance})
}

func (h *SourceHandler) UpdateInstance(c *gin.Context) {
	var payload source.Instance
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	payload.ID = c.Param("id")
	instance, err := source.SaveInstance(payload)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instance": instance})
}

func (h *SourceHandler) DeleteInstance(c *gin.Context) {
	if err := source.DeleteInstance(c.Param("id")); err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

func (h *SourceHandler) Search(c *gin.Context) {
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	books, err := h.manager.Search(c.Request.Context(), c.Param("id"), c.Query("q"), page)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"books": books})
}

func decodeRef(c *gin.Context, key string) (string, bool) {
	ref, err := source.DecodeRef(c.Param(key))
	if err != nil {
		sourceError(c, err)
		return "", false
	}
	return ref, true
}

func (h *SourceHandler) Detail(c *gin.Context) {
	ref, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	book, err := h.manager.Detail(c.Request.Context(), c.Param("id"), ref)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"book": book})
}

func (h *SourceHandler) Manifest(c *gin.Context) {
	ref, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	manifest, err := h.manager.Manifest(c.Request.Context(), c.Param("id"), ref)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, manifest)
}

func (h *SourceHandler) Content(c *gin.Context) {
	bookRef, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	itemRef, ok := decodeRef(c, "item")
	if !ok {
		return
	}
	content, err := h.manager.Content(c.Request.Context(), c.Param("id"), bookRef, itemRef)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, content)
}

func (h *SourceHandler) Image(c *gin.Context) {
	rawURL := c.Query("url")
	if rawURL == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "url is required"})
		return
	}
	data, mediaType, err := h.manager.Image(c.Request.Context(), c.Param("id"), rawURL, c.Query("referer"))
	if err != nil {
		sourceError(c, err)
		return
	}
	c.Header("Cache-Control", "public, max-age=86400")
	c.Data(http.StatusOK, mediaType, data)
}

func (h *SourceHandler) CacheStats(c *gin.Context) {
	c.JSON(http.StatusOK, h.manager.CacheStats())
}

func (h *SourceHandler) ClearCache(c *gin.Context) {
	if err := h.manager.ClearCache(); err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}
