package handler

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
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
	capabilities := []string{}
	if provider, err := source.NewProvider(instance); err == nil {
		capabilities = provider.Descriptor().Capabilities
	}
	return gin.H{
		"id":           instance.ID,
		"name":         instance.Name,
		"provider":     instance.Provider,
		"baseUrl":      instance.BaseURL,
		"enabled":      instance.Enabled,
		"adult":        instance.Adult,
		"capabilities": capabilities,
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

type sourceBookResponse struct {
	source.Book
	InLibrary bool `json:"inLibrary"`
}

// enrichBooks adds each book's online-shelf membership so the source page can
// render "加入书库" vs "已在书库" without a second round trip.
func (h *SourceHandler) enrichBooks(instanceID string, books []source.Book) []sourceBookResponse {
	ids := make([]string, 0, len(books))
	for _, book := range books {
		if book.ID == "" {
			continue
		}
		ids = append(ids, source.VirtualID(instanceID, book.ID))
	}
	status, err := store.OnlineLibraryStatus(ids)
	if err != nil {
		status = map[string]bool{}
	}
	result := make([]sourceBookResponse, 0, len(books))
	for _, book := range books {
		result = append(result, sourceBookResponse{
			Book:      book,
			InLibrary: status[source.VirtualID(instanceID, book.ID)],
		})
	}
	return result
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
	c.JSON(http.StatusOK, gin.H{"books": h.enrichBooks(c.Param("id"), books)})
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

// ImportSources imports Legado book sources from pasted JSON, an uploaded
// file, or a subscription URL (admin only, enforced by the route group).
func (h *SourceHandler) ImportSources(c *gin.Context) {
	var payload struct {
		JSON         string `json:"json"`
		Subscription string `json:"subscription"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	var result source.ImportLegadoResult
	var err error
	switch {
	case strings.TrimSpace(payload.Subscription) != "":
		result, err = source.FetchLegadoSubscription(c.Request.Context(), strings.TrimSpace(payload.Subscription))
	case strings.TrimSpace(payload.JSON) != "":
		result, err = source.ImportLegadoJSON([]byte(payload.JSON))
	default:
		c.JSON(http.StatusBadRequest, gin.H{"error": "json or subscription is required"})
		return
	}
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

// UploadSources imports Legado book sources from a multipart .json file.
func (h *SourceHandler) UploadSources(c *gin.Context) {
	file, err := c.FormFile("file")
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "file is required"})
		return
	}
	if file.Size > 8<<20 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "file too large (max 8MB)"})
		return
	}
	opened, err := file.Open()
	if err != nil {
		sourceError(c, err)
		return
	}
	defer opened.Close()
	data := make([]byte, file.Size)
	if _, err := opened.Read(data); err != nil {
		sourceError(c, err)
		return
	}
	result, err := source.ImportLegadoJSON(data)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

// ExploreCategories lists a source's Legado discover categories.
func (h *SourceHandler) ExploreCategories(c *gin.Context) {
	categories, err := h.manager.ExploreCategories(c.Request.Context(), c.Param("id"))
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"categories": categories})
}

// Explore lists books in a discover category by index.
func (h *SourceHandler) Explore(c *gin.Context) {
	index, err := strconv.Atoi(c.Param("index"))
	if err != nil || index < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid category index"})
		return
	}
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	books, err := h.manager.Explore(c.Request.Context(), c.Param("id"), index, page)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"books": h.enrichBooks(c.Param("id"), books)})
}

// OnlineLibraryCount returns the number of online books on the dedicated shelf.
func (h *SourceHandler) OnlineLibraryCount(c *gin.Context) {
	count, err := store.CountOnlineLibraryComics()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to count online library"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"count": count})
}

// SetOnlineLibrary adds or removes an online book from the dedicated shelf.
// The client sends the search-result metadata so adding does not require a
// second upstream detail request (which may be slow or rate-limited).
func (h *SourceHandler) SetOnlineLibrary(c *gin.Context) {
	id := c.Param("id")
	instanceID, _, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	var payload struct {
		InLibrary   *bool  `json:"inLibrary"`
		Title       string `json:"title"`
		Author      string `json:"author"`
		Description string `json:"description"`
		CoverURL    string `json:"coverUrl"`
		Type        string `json:"type"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil || payload.InLibrary == nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "inLibrary is required"})
		return
	}
	if _, _, err := h.manager.Resolve(instanceID); err != nil {
		sourceError(c, err)
		return
	}

	if *payload.InLibrary {
		title := strings.TrimSpace(payload.Title)
		if title == "" {
			title = id
		}
		filename := title
		if runes := []rune(filename); len(runes) > 120 {
			filename = string(runes[:120])
		}
		bookType := strings.TrimSpace(payload.Type)
		if bookType == "" {
			bookType = "novel"
		}
		sourceName := instanceID
		if instance, _, err := h.manager.Resolve(instanceID); err == nil {
			sourceName = instance.Name
		}
		if err := store.UpsertOnlineComic(id, title, filename, payload.Author,
			payload.Description, payload.CoverURL, bookType, sourceName, 0); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to register online book"})
			return
		}
	}
	if err := store.SetOnlineComicInLibrary(id, *payload.InLibrary); err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Online book not found"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true, "inLibrary": *payload.InLibrary})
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
