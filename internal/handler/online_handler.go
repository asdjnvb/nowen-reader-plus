package handler

import (
	"fmt"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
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
	meta, _ := store.LoadOnlineMeta(id)
	book := bookFromOnlineMeta(instanceID, bookRef, meta)
	fromCache := book != nil
	pageCount := 0
	sourceName := instanceID
	if meta != nil && meta.InstanceName != "" {
		sourceName = meta.InstanceName
	} else if instance, _, iErr := source.DefaultManager.Resolve(instanceID); iErr == nil {
		sourceName = instance.Name
	}
	if fromCache {
		// A cached snapshot is enough to register the shadow Comic row. Never
		// touch the upstream site just to open a book that is already cached.
		pageCount = meta.ChapterCount
	} else {
		fetched, err := source.DefaultManager.Detail(c.Request.Context(), instanceID, bookRef)
		if err != nil {
			sourceError(c, err)
			return false
		}
		book = fetched
		if manifest, mErr := source.DefaultManager.Manifest(c.Request.Context(), instanceID, bookRef); mErr == nil {
			pageCount = len(manifest.Items)
		}
	}
	if book.Type == "" {
		book.Type = "comic"
	}
	// Never register a URL or the site's own name as the shadow row's title.
	// Some sources fall back to either when their title rule misses, and both
	// read as a real title on the shelf. Prefer the cached snapshot, which was
	// filled from the search result that resolved the actual book name.
	storedTitle := source.TrimTitleNoise(book.Title)
	displayTitle := storedTitle
	if !source.PlausibleBookTitle(storedTitle) || source.LooksLikeSiteName(storedTitle, sourceName) {
		if meta != nil && source.PlausibleBookTitle(meta.Title) && !source.LooksLikeSiteName(meta.Title, sourceName) {
			storedTitle = source.TrimTitleNoise(meta.Title)
			displayTitle = storedTitle
		} else {
			// Nothing trustworthy is known. Leave the row's title untouched so
			// the next successful fetch can fill it in, and show a neutral
			// placeholder instead of the site name.
			storedTitle = ""
			displayTitle = "未命名作品"
		}
	}
	book.Title = displayTitle
	filename := storedTitle
	if len([]rune(filename)) > 120 {
		filename = string([]rune(filename)[:120])
	}
	if err := store.UpsertOnlineComic(id, storedTitle, filename, book.Author, book.Description,
		book.CoverURL, book.Type, sourceName, pageCount); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to register online book"})
		return false
	}
	if pageCount > 0 {
		_ = store.UpdateOnlineComicDetails(id, storedTitle, book.Author, book.Description, book.CoverURL, pageCount)
	}
	if fromCache {
		// Keep the original cachedAt and mirrored cover; opening a book must
		// not turn into a write + upstream image request.
		return true
	}
	// First visit with no snapshot: mirror the cover once so later visits work
	// even when the upstream site disappears.
	fresh := store.OnlineMeta{
		InstanceID:   instanceID,
		InstanceName: sourceName,
		Ref:          bookRef,
		Title:        storedTitle,
		Author:       book.Author,
		Description:  book.Description,
		CoverURL:     book.CoverURL,
		Type:         book.Type,
		ChapterCount: pageCount,
		CachedAt:     time.Now().Format(time.RFC3339),
	}
	if fresh.CoverURL != "" && !store.HasOnlineCover(id) {
		if data, _, err := source.DefaultManager.Image(c.Request.Context(), instanceID, fresh.CoverURL, ""); err == nil && len(data) > 0 {
			if _, saveErr := store.SaveOnlineCover(id, data); saveErr == nil {
				fresh.CoverCached = true
			}
		}
	}
	fresh.CoverCached = store.HasOnlineCover(id)
	_ = store.SaveOnlineMeta(id, fresh)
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
	Cached      bool   `json:"cached,omitempty"`
}

// serveOnlinePages answers /api/comics/:id/pages for virtual IDs.
func serveOnlinePages(c *gin.Context, id string) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	meta, _ := store.LoadOnlineMeta(id)
	book := bookFromOnlineMeta(instanceID, bookRef, meta)
	if book == nil {
		fetched, err := source.DefaultManager.Detail(c.Request.Context(), instanceID, bookRef)
		if err != nil {
			sourceError(c, err)
			return true
		}
		book = fetched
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
	if meta != nil && meta.InstanceName != "" {
		sourceName = meta.InstanceName
	} else if instance, _, iErr := source.DefaultManager.Resolve(instanceID); iErr == nil {
		sourceName = instance.Name
	}
	_ = store.UpsertOnlineComic(id, book.Title, book.Title, book.Author, book.Description,
		book.CoverURL, book.Type, sourceName, len(manifest.Items))
	cachedChapters, _ := store.CachedChapterIndexes(id)
	pages := make([]onlinePageInfo, len(manifest.Items))
	for i, item := range manifest.Items {
		name := item.Title
		if name == "" {
			name = item.ID
		}
		if name == "" {
			name = fmt.Sprintf("%d", i+1)
		}
		pi := onlinePageInfo{Index: i, Name: name, Title: item.Title, Cached: cachedChapters[i]}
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

// cachedChapterResponse renders a cached chapter body into the same payload
// the live fetch path returns, so the reader cannot tell the difference.
func cachedChapterResponse(instanceID string, payload *store.OnlineChapterPayload) gin.H {
	title := payload.Title
	if title == "" {
		title = "正文"
	}
	if len(payload.Images) > 0 {
		var builder strings.Builder
		for _, image := range payload.Images {
			builder.WriteString(`<img src="`)
			builder.WriteString(onlineProxyURL(instanceID, image, ""))
			builder.WriteString(`" style="max-width:100%;height:auto" />`)
		}
		return gin.H{"content": builder.String(), "title": title, "mimeType": "text/html", "cached": true}
	}
	mimeType := payload.MediaType
	if !strings.Contains(strings.ToLower(mimeType), "html") {
		mimeType = "text/plain"
	}
	// Chapters cached before the body cleaner existed still carry the duplicate
	// heading, so clean on the way out as well as on the way in.
	body := source.CleanChapterBody(payload.Text, payload.Title)
	return gin.H{"content": body, "title": title, "mimeType": mimeType, "cached": true}
}

// serveOnlineChapter answers /api/comics/:id/chapter/:index for virtual IDs.
func serveOnlineChapter(c *gin.Context, id string, chapterIndex int) bool {
	instanceID, bookRef, ok := onlineAccess(c, id)
	if !ok {
		return true
	}
	reload := c.Query("reload") != ""
	if reload {
		// "重新加载本章": drop the cached copy and fetch upstream again.
		_ = store.DeleteOnlineChapter(id, chapterIndex)
		c.Header("Cache-Control", "no-store")
	} else if payload, hit := store.LoadOnlineChapter(id, chapterIndex); hit {
		c.JSON(http.StatusOK, cachedChapterResponse(instanceID, payload))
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
	var content *source.Content
	if reload {
		content, err = source.DefaultManager.RefreshContent(c.Request.Context(), instanceID, bookRef, item.Ref)
	} else {
		content, err = source.DefaultManager.Content(c.Request.Context(), instanceID, bookRef, item.Ref)
	}
	if err != nil || content == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Chapter not found"})
		return true
	}
	title := item.Title
	if title == "" {
		title = item.ID
	}
	// Drop the body's own copy of the heading before it is mirrored, so the
	// reader shows the chapter title exactly once.
	if len(content.Images) == 0 {
		content.Text = source.CleanChapterBody(content.Text, title)
	}
	// Mirror the freshly read chapter so the next visit is a local read.
	_ = store.SaveOnlineChapter(id, chapterIndex, store.OnlineChapterPayload{
		Title: title, Text: content.Text, Images: content.Images, MediaType: content.MediaType,
	})

	// Warm the following chapters in the background; this never delays the
	// current page render.
	source.StartAroundCache(id, instanceID, bookRef, chapterIndex, len(manifest.Items), source.DefaultManager)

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
		// 源站也没有封面：用书名/作者绘制默认封面。
		// 不写入 online-covers 镜像，否则以后源站有封面了也会被这张占位图挡住。
		if data, mimeType, ok := renderOnlineDefaultCover(c, id); ok {
			c.Header("Cache-Control", "public, max-age=3600")
			c.Data(http.StatusOK, mimeType, data)
			return true
		}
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

// renderOnlineDefaultCover 为没有封面的在线书绘制「书名 + 作者」默认封面。
// 返回的图不落盘：在线书的封面以源站为准，占位图只在源站确实没有封面时临时生成。
func renderOnlineDefaultCover(c *gin.Context, id string) ([]byte, string, bool) {
	title, author := "", ""
	if comic, err := store.GetComicByID(id); err == nil && comic != nil {
		title = comic.Title
		author = comic.Author
	}
	if strings.TrimSpace(title) == "" {
		title = strings.TrimSpace(strings.TrimPrefix(id, "online:"))
	}
	if title == "" {
		return nil, "", false
	}
	data, err := archive.RenderTextCoverPNG(title, author, "", config.GetThumbnailWidth(), config.GetThumbnailHeight())
	if err != nil {
		log.Printf("[online] default cover render failed for %s: %v", id, err)
		return nil, "", false
	}
	return data, "image/png", true
}

// parseOnlineIndex validates a page/chapter index path parameter.
func parseOnlineIndex(raw string) (int, bool) {
	index, err := strconv.Atoi(raw)
	return index, err == nil && index >= 0
}
