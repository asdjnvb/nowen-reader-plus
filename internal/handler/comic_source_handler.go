package handler

import (
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/comicsource"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ComicSourceHandler 提供内置漫画源（哔咔 / 禁漫）的独立搜索与下载接口。
// 与 /api/sources（Legado 在线书源）完全分离，不共享搜索入口与书源实例。
type ComicSourceHandler struct{}

func NewComicSourceHandler() *ComicSourceHandler {
	service.RecoverComicDownloadJobs()
	return &ComicSourceHandler{}
}

type comicSourceItem struct {
	Source       string   `json:"source"`
	ID           string   `json:"id"`
	Title        string   `json:"title"`
	Author       string   `json:"author,omitempty"`
	Description  string   `json:"description,omitempty"`
	Cover        string   `json:"cover,omitempty"` // 站内代取地址（/api/comic-sources/image?ref=...）
	CoverRef     string   `json:"coverRef,omitempty"`
	Categories   []string `json:"categories,omitempty"`
	Tags         []string `json:"tags,omitempty"`
	PageCount    int      `json:"pageCount,omitempty"`
	EpisodeCount int      `json:"episodeCount,omitempty"`
	Finished     bool     `json:"finished,omitempty"`
}

func toComicSourceItem(book comicsource.Book) comicSourceItem {
	ref := ""
	cover := ""
	if strings.TrimSpace(book.CoverURL) != "" {
		ref = service.EncodeComicImageRef(book.SourceID, book.CoverURL)
		if ref != "" {
			cover = "/api/comic-sources/image?ref=" + url.QueryEscape(ref)
		}
	}
	return comicSourceItem{
		Source:       book.SourceID,
		ID:           book.ID,
		Title:        book.Title,
		Author:       book.Author,
		Description:  book.Description,
		Cover:        cover,
		CoverRef:     ref,
		Categories:   book.Categories,
		Tags:         book.Tags,
		PageCount:    book.PageCount,
		EpisodeCount: book.EpisodeCount,
		Finished:     book.Finished,
	}
}

// Search 搜索内置漫画源：GET /api/comic-sources/search?q=&source=all|bika|jm&page=1
func (h *ComicSourceHandler) Search(c *gin.Context) {
	query := strings.TrimSpace(c.Query("q"))
	source := strings.TrimSpace(c.DefaultQuery("source", "all"))
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	if query == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请输入搜索关键词"})
		return
	}
	books, errs, err := service.SearchComicSource(c.Request.Context(), source, query, page)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error(), "errors": errs})
		return
	}
	items := make([]comicSourceItem, 0, len(books))
	for _, book := range books {
		items = append(items, toComicSourceItem(book))
	}
	c.JSON(http.StatusOK, gin.H{
		"results": items,
		"errors":  errs,
		"source":  source,
		"page":    page,
	})
}

// Detail 获取单本漫画详情：GET /api/comic-sources/detail?source=&id=
func (h *ComicSourceHandler) Detail(c *gin.Context) {
	source := strings.TrimSpace(c.Query("source"))
	id := strings.TrimSpace(c.Query("id"))
	if source == "" || id == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "source 与 id 不能为空"})
		return
	}
	book, err := service.DetailComicSource(c.Request.Context(), source, id)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"comic": toComicSourceItem(*book)})
}

// Image 代取封面/页图：GET /api/comic-sources/image?ref=...
func (h *ComicSourceHandler) Image(c *gin.Context) {
	source, rawURL, err := service.DecodeComicImageRef(c.Query("ref"))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	data, mediaType, err := service.FetchComicSourceImage(c.Request.Context(), source, rawURL)
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": err.Error()})
		return
	}
	if len(data) == 0 {
		c.JSON(http.StatusBadGateway, gin.H{"error": "图片内容为空"})
		return
	}
	if strings.TrimSpace(mediaType) == "" {
		mediaType = http.DetectContentType(data)
	}
	c.Header("Cache-Control", "private, max-age=3600")
	c.Data(http.StatusOK, mediaType, data)
}

// Download 创建下载任务：POST /api/comic-sources/download
// body: {"source":"bika|jm","id":"作品ID","libraryId":"目标漫画书库ID"}
func (h *ComicSourceHandler) Download(c *gin.Context) {
	user := middleware.GetCurrentUser(c)
	if user == nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "Unauthorized"})
		return
	}
	var payload struct {
		Source    string `json:"source"`
		ID        string `json:"id"`
		LibraryID string `json:"libraryId"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求参数无效"})
		return
	}
	if strings.TrimSpace(payload.Source) == "" || strings.TrimSpace(payload.ID) == "" || strings.TrimSpace(payload.LibraryID) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "source / id / libraryId 均为必填"})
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
	job, err := service.StartComicDownload(payload.Source, payload.ID, payload.LibraryID)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// Jobs 列出下载任务：GET /api/comic-sources/jobs?limit=50
func (h *ComicSourceHandler) Jobs(c *gin.Context) {
	limit, _ := strconv.Atoi(c.DefaultQuery("limit", "50"))
	jobs, err := service.ListComicDownloadJobStatuses(limit)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"jobs": jobs})
}

// Job 查看单个任务：GET /api/comic-sources/jobs/:id
func (h *ComicSourceHandler) Job(c *gin.Context) {
	job := service.ComicDownloadJobStatus(c.Param("id"))
	if job == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// CancelJob 取消任务：POST /api/comic-sources/jobs/:id/cancel
func (h *ComicSourceHandler) CancelJob(c *gin.Context) {
	cancelled := service.CancelComicDownload(c.Param("id"))
	if !cancelled {
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在或已结束"})
		return
	}
	// 立即返回当前快照（状态可能稍后才变为 cancelled）。
	c.JSON(http.StatusOK, gin.H{"cancelled": true, "job": service.ComicDownloadJobStatus(c.Param("id"))})
}

// RetryJob 继续下载失败/已取消的任务（有暂存页时断点续传）：POST /api/comic-sources/jobs/:id/retry
func (h *ComicSourceHandler) RetryJob(c *gin.Context) {
	job, err := service.RetryComicDownload(c.Param("id"))
	if err != nil {
		status := http.StatusBadRequest
		if strings.Contains(err.Error(), "不存在") {
			status = http.StatusNotFound
		}
		c.JSON(status, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// DeleteJob 删除任务记录并清理暂存文件（进行中的任务会先取消）：DELETE /api/comic-sources/jobs/:id
func (h *ComicSourceHandler) DeleteJob(c *gin.Context) {
	if err := service.DeleteComicDownloadJob(c.Param("id")); err != nil {
		status := http.StatusBadRequest
		if strings.Contains(err.Error(), "不存在") {
			status = http.StatusNotFound
		}
		c.JSON(status, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}
