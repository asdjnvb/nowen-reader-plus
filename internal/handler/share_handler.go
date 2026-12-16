package handler

import (
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ShareHandler 只读分享：
//   - 公开的 /api/share/:token/* 只能读取该 token 绑定的那一本作品（信息/封面/页面/章节/EPUB 资源），
//     无需登录、不可访问站内其他任何内容，也没有写操作。
//   - /api/comics/:id/share* 供详情页创建/查看/撤销自己可见作品的分享链接。
//   - /api/shares* 供「设置 → 分享管理」管理员集中管理。
type ShareHandler struct{}

func NewShareHandler() *ShareHandler {
	return &ShareHandler{}
}

// ============================================================
// 公开只读接口（无鉴权，仅凭 token）
// ============================================================

const (
	shareNotFoundMsg = "分享链接不存在或已被删除"
	shareDisabledMsg = "分享链接已停用"
	shareExpiredMsg  = "分享链接已过期"
)

// shareInactiveStatus 判断分享当前是否不可访问；可访问时返回 0。
func shareInactiveStatus(share *store.ComicShare, now time.Time) (status int, code, msg string) {
	if share == nil {
		return http.StatusNotFound, "not_found", shareNotFoundMsg
	}
	if !share.Enabled {
		return http.StatusGone, "disabled", shareDisabledMsg
	}
	if share.ExpiresAt != nil && !share.ExpiresAt.After(now) {
		return http.StatusGone, "expired", shareExpiredMsg
	}
	return 0, "", ""
}

// resolveShareComic 按 token 解析出有效分享与对应作品；失败时已写好响应。
func resolveShareComic(c *gin.Context) (*store.ComicShare, *store.ComicListItem, bool) {
	token := strings.TrimSpace(c.Param("token"))
	if token == "" || len(token) > 128 {
		c.JSON(http.StatusNotFound, gin.H{"error": shareNotFoundMsg, "code": "not_found"})
		return nil, nil, false
	}
	share, err := store.GetComicShare(token)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return nil, nil, false
	}
	if status, code, msg := shareInactiveStatus(share, time.Now().UTC()); status != 0 {
		c.JSON(status, gin.H{"error": msg, "code": code})
		return nil, nil, false
	}
	comic, err := store.GetComicByID(share.ComicID)
	if err != nil || comic == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "作品不存在或已被删除", "code": "comic_missing"})
		return nil, nil, false
	}
	return share, comic, true
}

type sharePageItem struct {
	Index int    `json:"index"`
	Title string `json:"title,omitempty"`
	URL   string `json:"url"`
}

// PublicInfo — GET /api/share/:token
// 返回该分享的基本信息与页面/章节列表（只读）。
func (h *ShareHandler) PublicInfo(c *gin.Context) {
	share, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	pagesResult, err := service.GetComicPagesEx(comic.ID)
	if err != nil || pagesResult == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "作品内容不可用", "code": "content_unavailable"})
		return
	}
	items := make([]sharePageItem, 0, len(pagesResult.Entries))
	for i := range pagesResult.Entries {
		item := sharePageItem{Index: i}
		if pagesResult.IsNovel {
			item.URL = config.JoinBasePath("/api/share/" + share.ID + "/chapter/" + strconv.Itoa(i))
			if i < len(pagesResult.ChapterTitles) {
				item.Title = pagesResult.ChapterTitles[i]
			}
			if item.Title == "" {
				item.Title = "第 " + strconv.Itoa(i+1) + " 章"
			}
		} else {
			item.URL = config.JoinBasePath("/api/share/" + share.ID + "/page/" + strconv.Itoa(i))
		}
		items = append(items, item)
	}
	share.ComicTitle = comic.Title
	_ = store.RecordComicShareView(share.ID)
	downloadURL := ""
	if share.AllowDownload {
		downloadURL = config.JoinBasePath("/api/share/" + share.ID + "/download")
	}
	c.JSON(http.StatusOK, gin.H{
		"readOnly":      true,
		"token":         share.ID,
		"comicId":       comic.ID,
		"title":         comic.Title,
		"author":        comic.Author,
		"description":   comic.Description,
		"coverUrl":      config.JoinBasePath("/api/share/" + share.ID + "/cover"),
		"isNovel":       pagesResult.IsNovel,
		"isPdf":         pagesResult.IsPdf,
		"totalPages":    len(items),
		"pages":         items,
		"allowDownload": share.AllowDownload,
		"downloadUrl":   downloadURL,
		"createdAt":     share.CreatedAt,
		"expiresAt":     share.ExpiresAt,
	})
}

// PublicCover — GET /api/share/:token/cover
func (h *ShareHandler) PublicCover(c *gin.Context) {
	_, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	data, mimeType, _, err := service.GetComicThumbnail(comic.ID)
	if err != nil || len(data) == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "封面不可用"})
		return
	}
	c.Header("Content-Type", mimeType)
	c.Header("Cache-Control", "private, max-age=300")
	c.Data(http.StatusOK, mimeType, data)
}

// PublicPageImage — GET /api/share/:token/page/:pageIndex
func (h *ShareHandler) PublicPageImage(c *gin.Context) {
	_, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	pageIndex, err := strconv.Atoi(c.Param("pageIndex"))
	if err != nil || pageIndex < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid page index"})
		return
	}
	serveComicPageImage(c, comic.ID, pageIndex)
}

// PublicChapter — GET /api/share/:token/chapter/:chapterIndex
func (h *ShareHandler) PublicChapter(c *gin.Context) {
	share, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	chapterIndex, err := strconv.Atoi(c.Param("chapterIndex"))
	if err != nil || chapterIndex < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid chapter index"})
		return
	}
	chapter, err := service.GetResolvedChapterContent(comic.ID, chapterIndex)
	if err != nil || chapter == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "章节不存在"})
		return
	}
	content := chapter.Content
	// EPUB 章节内嵌图片等资源原本指向 /api/comics/<id>/epub-resource/，
	// 分享页没有登录态，改为走该分享自己的只读资源地址。
	if strings.Contains(content, "/epub-resource/") {
		content = strings.ReplaceAll(
			content,
			config.JoinBasePath("/api/comics/"+comic.ID+"/epub-resource/"),
			config.JoinBasePath("/api/share/"+share.ID+"/resource/"),
		)
	}
	c.JSON(http.StatusOK, gin.H{
		"content":  content,
		"title":    chapter.Title,
		"mimeType": chapter.MimeType,
	})
}

// PublicDownload — GET /api/share/:token/download?format=auto|cbz|epub|txt|original
// 仅当该分享开启了「允许下载」时才提供原文件下载。
func (h *ShareHandler) PublicDownload(c *gin.Context) {
	share, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	if !share.AllowDownload {
		c.JSON(http.StatusForbidden, gin.H{"error": "该分享未允许下载", "code": "download_disabled"})
		return
	}
	plan, err := service.BuildComicExport(comic.ID, c.Query("format"))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if plan.Temp {
		defer plan.Cleanup()
	}
	writeExportPlan(c, plan)
}

// PublicResource — GET /api/share/:token/resource/*resourcePath
// 仅服务该分享对应作品的 EPUB/MOBI 内嵌资源。
func (h *ShareHandler) PublicResource(c *gin.Context) {
	_, comic, ok := resolveShareComic(c)
	if !ok {
		return
	}
	resourcePath := c.Param("resourcePath")
	resourcePath = strings.TrimPrefix(resourcePath, "/")
	if resourcePath == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "No resource path provided"})
		return
	}
	result, err := service.GetEpubResource(comic.ID, resourcePath)
	if err != nil || result == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Resource not found"})
		return
	}
	c.Header("Content-Type", result.MimeType)
	c.Header("Cache-Control", "private, max-age=3600")
	c.Data(http.StatusOK, result.MimeType, result.Data)
}

// ============================================================
// 详情页：对某本作品创建/查看/撤销分享（登录 + 可访问该作品）
// ============================================================

// Create — POST /api/comics/:id/share  body: { expiresInDays?: number, allowDownload?: boolean }
func (h *ShareHandler) Create(c *gin.Context) {
	comicID := c.Param("id")
	if source.IsVirtualID(comicID) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "在线书源暂不支持分享"})
		return
	}
	comic, err := store.GetComicByID(comicID)
	if err != nil || comic == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Comic not found"})
		return
	}
	if err := checkComicAccess(c, comicID); err != nil {
		return
	}
	var body struct {
		ExpiresInDays int  `json:"expiresInDays"`
		AllowDownload bool `json:"allowDownload"`
	}
	if err := c.ShouldBindJSON(&body); err != nil && err != io.EOF {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}
	if body.ExpiresInDays < 0 || body.ExpiresInDays > 3650 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "有效期需在 0~3650 天之间（0 表示永久）"})
		return
	}
	var expiresAt *time.Time
	if body.ExpiresInDays > 0 {
		t := time.Now().UTC().Add(time.Duration(body.ExpiresInDays) * 24 * time.Hour)
		expiresAt = &t
	}
	share, err := store.CreateComicShare(comicID, getUserID(c), body.AllowDownload, expiresAt)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建分享失败"})
		return
	}
	share.ComicTitle = comic.Title
	share.ComicAuthor = comic.Author
	c.JSON(http.StatusCreated, gin.H{"share": share})
}

// ListForComic — GET /api/comics/:id/share
func (h *ShareHandler) ListForComic(c *gin.Context) {
	comicID := c.Param("id")
	if err := checkComicAccess(c, comicID); err != nil {
		return
	}
	list, err := store.ListComicSharesByComic(comicID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"shares": list})
}

// DeleteForComic — DELETE /api/comics/:id/share          撤销该作品的全部分享
// DeleteForComic — DELETE /api/comics/:id/share/:shareId 撤销单条（需属于该作品）
func (h *ShareHandler) DeleteForComic(c *gin.Context) {
	comicID := c.Param("id")
	if err := checkComicAccess(c, comicID); err != nil {
		return
	}
	if shareID := strings.TrimSpace(c.Param("shareId")); shareID != "" {
		share, err := store.GetComicShare(shareID)
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
			return
		}
		if share == nil || share.ComicID != comicID {
			c.JSON(http.StatusNotFound, gin.H{"error": "分享不存在"})
			return
		}
		if _, err := store.DeleteComicShare(shareID); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "删除分享失败"})
			return
		}
		c.JSON(http.StatusOK, gin.H{"deleted": 1})
		return
	}
	n, err := store.DeleteComicSharesByComic(comicID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除分享失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": n})
}

// ============================================================
// 设置页：分享管理（管理员）
// ============================================================

// AdminList — GET /api/shares
func (h *ShareHandler) AdminList(c *gin.Context) {
	limit := 500
	if v, err := strconv.Atoi(c.Query("limit")); err == nil && v > 0 && v <= 1000 {
		limit = v
	}
	list, err := store.ListAllComicShares(limit)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享列表失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"shares": list, "total": len(list)})
}

// AdminUpdate — PUT /api/shares/:shareId  body: { enabled?, allowDownload?, expiresInDays? }
// expiresInDays: 0 = 永久有效，>0 = 从当前时间起 N 天，缺省不改。
func (h *ShareHandler) AdminUpdate(c *gin.Context) {
	id := c.Param("shareId")
	share, err := store.GetComicShare(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return
	}
	if share == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "分享不存在"})
		return
	}
	var body struct {
		Enabled       *bool `json:"enabled"`
		AllowDownload *bool `json:"allowDownload"`
		ExpiresInDays *int  `json:"expiresInDays"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}
	enabled := share.Enabled
	if body.Enabled != nil {
		enabled = *body.Enabled
	}
	allowDownload := share.AllowDownload
	if body.AllowDownload != nil {
		allowDownload = *body.AllowDownload
	}
	expiresAt := share.ExpiresAt
	if body.ExpiresInDays != nil {
		d := *body.ExpiresInDays
		if d < 0 || d > 3650 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "有效期需在 0~3650 天之间（0 表示永久）"})
			return
		}
		if d == 0 {
			expiresAt = nil
		} else {
			t := time.Now().UTC().Add(time.Duration(d) * 24 * time.Hour)
			expiresAt = &t
		}
	}
	if _, err := store.UpdateComicShare(id, enabled, allowDownload, expiresAt); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "更新分享失败"})
		return
	}
	updated, err := store.GetComicShare(id)
	if err != nil || updated == nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"share": updated})
}

// AdminDelete — DELETE /api/shares/:shareId
func (h *ShareHandler) AdminDelete(c *gin.Context) {
	id := c.Param("shareId")
	ok, err := store.DeleteComicShare(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除分享失败"})
		return
	}
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "分享不存在"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}
