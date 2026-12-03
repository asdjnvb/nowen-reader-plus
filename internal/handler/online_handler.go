package handler

import (
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// Online books are exposed as virtual comics so the existing /reader/:id and
// /novel/:id views, the reading-activity endpoints and the bookmark tables can
// be reused without a second reading stack.

func onlineAccess(c *gin.Context, id string) (instanceID, bookRef string, ok bool) {
	instanceID, bookRef, valid := source.ParseVirtualID(id)
	if !valid {
		return "", "", false
	}
	if _, _, err := source.DefaultManager.Resolve(instanceID); err != nil {
		sourceError(c, err)
		return "", "", false
	}
	return instanceID, bookRef, true
}

// ensureOnlineComic upserts the shadow Comic row needed by progress/bookmark
// foreign keys. It is safe to call on every detail request (idempotent).
func ensureOnlineComic(c *gin.Context, id string) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return false
	}
	book, err := source.DefaultManager.Detail(c.Request.Context(), instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return false
	}
	pageCount := 0
	if manifest, mErr := source.DefaultManager.Manifest(c.Request.Context(), instanceID, bookRef); mErr == nil {
		pageCount = len(manifest.Items)
	}
	if book.Type == "" {
		book.Type = "comic"
	}
	if book.Title == "" {
		book.Title = bookRef
	}
	sourceName := instanceID
	if instance, _, iErr := source.DefaultManager.Resolve(instanceID); iErr == nil {
		sourceName = instance.Name
	}
	filename := book.Title
	if len([]rune(filename)) > 120 {
		filename = string([]rune(filename)[:120])
	}
	if err := store.UpsertOnlineComic(id, book.Title, filename, book.Author, book.Description,
		book.CoverURL, book.Type, sourceName, pageCount); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to register online book"})
		return false
	}
	if pageCount > 0 {
		_ = store.UpdateOnlineComicDetails(id, book.Title, book.Author, book.Description, book.CoverURL, pageCount)
	}
	// Keep the offline snapshot fresh without re-downloading the cover on every
	// visit: a missing mirror is filled once, then reused from disk.
	meta := store.OnlineMeta{
		InstanceID:   instanceID,
		InstanceName: sourceName,
		Ref:          bookRef,
		Title:        book.Title,
		Author:       book.Author,
		Description:  book.Description,
		CoverURL:     book.CoverURL,
		Type:         book.Type,
		ChapterCount: pageCount,
		CachedAt:     time.Now().Format(time.RFC3339),
	}
	if meta.CoverURL != "" && !store.HasOnlineCover(id) {
		if data, _, err := source.DefaultManager.Image(c.Request.Context(), instanceID, meta.CoverURL, ""); err == nil && len(data) > 0 {
			if _, saveErr := store.SaveOnlineCover(id, data); saveErr == nil {
				meta.CoverCached = true
			}
		}
	}
	meta.CoverCached = store.HasOnlineCover(id)
	_ = store.SaveOnlineMeta(id, meta)
	return true
}

func onlineProxyURL(instanceID, rawURL, referer string) string {
	params := url.Values{}
	params.Set("url", rawURL)
	if referer != "" {
		params.Set("referer", referer)
	}
	return fmt.Sprintf("/api/sources/instances/%s/image?%s", instanceID, params.Encode())
}

type onlinePageInfo struct {
	Index       int    `json:"index"`
	Name        string `json:"name"`
	URL         string `json:"url"`
	Title       string `json:"title,omitempty"`
	Level       *int   `json:"level,omitempty"`
	ParentIndex *int   `json:"parentIndex,omitempty"`
	HasChildren bool   `json:"hasChildren,omitempty"`
}

// serveOnlinePages answers /api/comics/:id/pages for virtual IDs.
func serveOnlinePages(c *gin.Context, id string) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	book, err := source.DefaultManager.Detail(c.Request.Context(), instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return true
	}
	manifest, err := source.DefaultManager.Manifest(c.Request.Context(), instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return true
	}
	isNovel := book.Type == "novel"
	// The reader loads pages and detail in parallel; register the shadow row
	// here as well so bookmark/state endpoints never race ahead of detail.
	sourceName := instanceID
	if instance, _, iErr := source.DefaultManager.Resolve(instanceID); iErr == nil {
		sourceName = instance.Name
	}
	_ = store.UpsertOnlineComic(id, book.Title, book.Title, book.Author, book.Description,
		book.CoverURL, book.Type, sourceName, len(manifest.Items))
	pages := make([]onlinePageInfo, len(manifest.Items))
	for i, item := range manifest.Items {
		name := item.Title
		if name == "" {
			name = item.ID
		}
		if name == "" {
			name = fmt.Sprintf("%d", i+1)
		}
		pi := onlinePageInfo{Index: i, Name: name, Title: item.Title}
		if isNovel {
			pi.URL = fmt.Sprintf("/api/comics/%s/chapter/%d", id, i)
			level := 0
			pi.Level = &level
		} else {
			pi.URL = fmt.Sprintf("/api/comics/%s/page/%d", id, i)
		}
		pages[i] = pi
	}
	c.JSON(http.StatusOK, gin.H{
		"comicId":    id,
		"title":      book.Title,
		"totalPages": len(pages),
		"pages":      pages,
		"isNovel":    isNovel,
		"isPdf":      false,
	})
	return true
}

// onlineImages flattens the images of the first n manifest items, which lets a
// reader page index map onto providers that group several images per entry.
func onlineImages(c *gin.Context, instanceID, bookRef string, manifest *source.Manifest, pageIndex int) ([]string, bool) {
	var images []string
	for i, item := range manifest.Items {
		content, err := source.DefaultManager.Content(c.Request.Context(), instanceID, bookRef, item.Ref)
		if err != nil || content == nil {
			continue
		}
		images = append(images, content.Images...)
		if len(images) > pageIndex {
			break
		}
		if i > pageIndex+8 {
			break
		}
	}
	if pageIndex < 0 || pageIndex >= len(images) {
		return nil, false
	}
	return images[pageIndex : pageIndex+1], true
}

// serveOnlinePageImage answers /api/comics/:id/page/:index for virtual IDs.
func serveOnlinePageImage(c *gin.Context, id string, pageIndex int) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	manifest, err := source.DefaultManager.Manifest(c.Request.Context(), instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return true
	}
	images, found := onlineImages(c, instanceID, bookRef, manifest, pageIndex)
	if !found || len(images) == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "Page not found"})
		return true
	}
	data, mediaType, err := source.DefaultManager.Image(c.Request.Context(), instanceID, images[0], "")
	if err != nil {
		sourceError(c, err)
		return true
	}
	c.Header("Content-Type", mediaType)
	c.Header("Cache-Control", "public, max-age=3600")
	c.Data(http.StatusOK, mediaType, data)
	return true
}

// serveOnlineChapter answers /api/comics/:id/chapter/:index for virtual IDs.
func serveOnlineChapter(c *gin.Context, id string, chapterIndex int) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	manifest, err := source.DefaultManager.Manifest(c.Request.Context(), instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return true
	}
	if chapterIndex < 0 || chapterIndex >= len(manifest.Items) {
		c.JSON(http.StatusNotFound, gin.H{"error": "Chapter not found"})
		return true
	}
	item := manifest.Items[chapterIndex]
	content, err := source.DefaultManager.Content(c.Request.Context(), instanceID, bookRef, item.Ref)
	if err != nil || content == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Chapter not found"})
		return true
	}
	title := item.Title
	if title == "" {
		title = item.ID
	}
	mimeType := content.MediaType
	if len(content.Images) > 0 {
		var builder strings.Builder
		for _, image := range content.Images {
			builder.WriteString(`<img src="`)
			builder.WriteString(onlineProxyURL(instanceID, image, ""))
			builder.WriteString(`" style="max-width:100%;height:auto" />`)
		}
		c.JSON(http.StatusOK, gin.H{"content": builder.String(), "title": title, "mimeType": "text/html"})
		return true
	}
	if !strings.Contains(strings.ToLower(mimeType), "html") {
		mimeType = "text/plain"
	}
	c.JSON(http.StatusOK, gin.H{"content": content.Text, "title": title, "mimeType": mimeType})
	return true
}

// serveOnlineThumbnail proxies the source cover through the existing cover URL.
// A mirrored copy on disk always wins so the shelf renders offline.
func serveOnlineThumbnail(c *gin.Context, id string) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	if data, mediaType, found := store.LoadOnlineCover(id); found {
		c.Header("Cache-Control", "public, max-age=86400")
		c.Data(http.StatusOK, mediaType, data)
		return true
	}
	rawURL := ""
	if comic, err := store.GetComicByID(id); err == nil && comic != nil {
		rawURL = comic.CoverImageURL
	}
	if rawURL == "" {
		book, err := source.DefaultManager.Detail(c.Request.Context(), instanceID, bookRef)
		if err == nil && book != nil {
			rawURL = book.CoverURL
		}
	}
	if rawURL == "" {
		c.JSON(http.StatusNotFound, gin.H{"error": "Cover unavailable"})
		return true
	}
	data, mediaType, err := source.DefaultManager.Image(c.Request.Context(), instanceID, rawURL, "")
	if err != nil {
		sourceError(c, err)
		return true
	}
	// Mirror on first success so later requests never touch the source.
	_, _ = store.SaveOnlineCover(id, data)
	c.Header("Cache-Control", "public, max-age=86400")
	c.Data(http.StatusOK, mediaType, data)
	return true
}

// parseOnlineIndex validates a page/chapter index path parameter.
func parseOnlineIndex(raw string) (int, bool) {
	index, err := strconv.Atoi(raw)
	return index, err == nil && index >= 0
}
