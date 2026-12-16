package handler

import (
	"errors"
	"io"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ShareHandler 只读分享：
//   - 公开的 /api/share/:token/* 只能读取该 token 绑定的目标（单本作品或一个系列），
//     无需登录、不可访问站内其他任何内容，也没有写操作。
//   - /api/comics/:id/share* 与 /api/series/:id/share* 供详情页创建/查看/撤销分享链接。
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

var errShareContentUnavailable = errors.New("share content unavailable")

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

// resolveActiveShare 按 token 读取并校验分享记录（不含目标加载）。
func resolveActiveShare(c *gin.Context) (*store.ComicShare, bool) {
	token := strings.TrimSpace(c.Param("token"))
	if token == "" || len(token) > 128 {
		c.JSON(http.StatusNotFound, gin.H{"error": shareNotFoundMsg, "code": "not_found"})
		return nil, false
	}
	share, err := store.GetComicShare(token)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return nil, false
	}
	if status, code, msg := shareInactiveStatus(share, time.Now().UTC()); status != 0 {
		c.JSON(status, gin.H{"error": msg, "code": code})
		return nil, false
	}
	return share, true
}

// shareComicTarget 返回单本分享绑定的作品；系列分享调用单本接口按不存在处理。
func shareComicTarget(c *gin.Context, share *store.ComicShare) (*store.ComicListItem, bool) {
	if share.SeriesID != "" {
		c.JSON(http.StatusNotFound, gin.H{"error": "该分享不是单本作品", "code": "not_found"})
		return nil, false
	}
	comic, err := store.GetComicByID(share.ComicID)
	if err != nil || comic == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "作品不存在或已被删除", "code": "comic_missing"})
		return nil, false
	}
	return comic, true
}

// resolveShareComic 按 token 解析出有效分享与对应作品；失败时已写好响应。
func resolveShareComic(c *gin.Context) (*store.ComicShare, *store.ComicListItem, bool) {
	share, ok := resolveActiveShare(c)
	if !ok {
		return nil, nil, false
	}
	comic, ok := shareComicTarget(c, share)
	if !ok {
		return nil, nil, false
	}
	return share, comic, true
}

// resolveShareSeries 按 token 解析出有效分享与对应系列（公开只读，userID 传空）。
func resolveShareSeries(c *gin.Context) (*store.ComicShare, *store.SeriesDetail, bool) {
	share, ok := resolveActiveShare(c)
	if !ok {
		return nil, nil, false
	}
	if share.SeriesID == "" {
		c.JSON(http.StatusNotFound, gin.H{"error": "该分享不是系列作品", "code": "not_found"})
		return nil, nil, false
	}
	detail, err := store.GetSeriesDetail(share.SeriesID, "")
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取系列失败"})
		return nil, nil, false
	}
	if detail == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "系列不存在或已被删除", "code": "series_missing"})
		return nil, nil, false
	}
	return share, detail, true
}

// flattenSeriesItems 把系列（分季 + 未分季）展开为阅读单元列表。
// 顺序与原数据库 sortIndex 一致，与系列页「全部」列表相同。
func flattenSeriesItems(detail *store.SeriesDetail) []store.SeriesItemDetail {
	if detail == nil {
		return nil
	}
	store.SortSeriesDetail(detail)
	items := make([]store.SeriesItemDetail, 0, len(detail.Unsectioned))
	for i := range detail.Sections {
		items = append(items, detail.Sections[i].Items...)
	}
	items = append(items, detail.Unsectioned...)
	sort.SliceStable(items, func(i, j int) bool { return items[i].SortIndex < items[j].SortIndex })
	return items
}

func isNovelShareComic(comic *store.ComicListItem) bool {
	if comic == nil {
		return false
	}
	switch strings.ToLower(strings.TrimSpace(comic.ComicType)) {
	case "comic":
		return false
	case "novel":
		return true
	}
	lower := strings.ToLower(comic.Filename)
	for _, ext := range []string{".txt", ".epub", ".mobi", ".azw3"} {
		if strings.HasSuffix(lower, ext) {
			return true
		}
	}
	return false
}

type sharePageItem struct {
	Index int    `json:"index"`
	Title string `json:"title,omitempty"`
	URL   string `json:"url"`
}

// seriesShareItemBrief 系列分享页里的单个阅读单元。
type seriesShareItemBrief struct {
	Index        int    `json:"index"`
	Title        string `json:"title"`
	DisplayLabel string `json:"displayLabel,omitempty"`
	CoverURL     string `json:"coverUrl"`
	IsNovel      bool   `json:"isNovel"`
	IsPdf        bool   `json:"isPdf"`
	PageCount    int    `json:"pageCount"`
	DownloadURL  string `json:"downloadUrl,omitempty"`
}

// buildShareComicPayload 生成单本只读阅读接口的响应（单本分享与系列分享的某一卷共用）。
// baseURL 形如 <base>/api/share/<token> 或 <base>/api/share/<token>/item/<index>。
func buildShareComicPayload(share *store.ComicShare, comic *store.ComicListItem, baseURL string) (gin.H, error) {
	pagesResult, err := service.GetComicPagesEx(comic.ID)
	if err != nil || pagesResult == nil {
		return nil, errShareContentUnavailable
	}
	items := make([]sharePageItem, 0, len(pagesResult.Entries))
	for i := range pagesResult.Entries {
		item := sharePageItem{Index: i}
		if pagesResult.IsNovel {
			item.URL = baseURL + "/chapter/" + strconv.Itoa(i)
			if i < len(pagesResult.ChapterTitles) {
				item.Title = pagesResult.ChapterTitles[i]
			}
			if item.Title == "" {
				item.Title = "第 " + strconv.Itoa(i+1) + " 章"
			}
		} else {
			item.URL = baseURL + "/page/" + strconv.Itoa(i)
		}
		items = append(items, item)
	}
	downloadURL := ""
	if share.AllowDownload {
		downloadURL = baseURL + "/download"
	}
	return gin.H{
		"readOnly":      true,
		"targetType":    store.ShareTargetComic,
		"token":         share.ID,
		"comicId":       comic.ID,
		"title":         comic.Title,
		"author":        comic.Author,
		"description":   comic.Description,
		"coverUrl":      baseURL + "/cover",
		"chapterBase":   baseURL,
		"isNovel":       pagesResult.IsNovel,
		"isPdf":         pagesResult.IsPdf,
		"totalPages":    len(items),
		"pages":         items,
		"allowDownload": share.AllowDownload,
		"downloadUrl":   downloadURL,
		"createdAt":     share.CreatedAt,
		"expiresAt":     share.ExpiresAt,
	}, nil
}

// PublicInfo — GET /api/share/:token
// 单本分享返回作品信息与页面/章节列表；系列分享返回系列信息与阅读单元列表（均为只读）。
func (h *ShareHandler) PublicInfo(c *gin.Context) {
	share, ok := resolveActiveShare(c)
	if !ok {
		return
	}
	if share.SeriesID != "" {
		h.publicSeriesInfo(c, share)
		return
	}
	comic, ok := shareComicTarget(c, share)
	if !ok {
		return
	}
	baseURL := config.JoinBasePath("/api/share/" + share.ID)
	payload, err := buildShareComicPayload(share, comic, baseURL)
	if err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "作品内容不可用", "code": "content_unavailable"})
		return
	}
	_ = store.RecordComicShareView(share.ID)
	c.JSON(http.StatusOK, payload)
}

// publicSeriesInfo 系列分享的根信息：系列元数据 + 阅读单元列表。
func (h *ShareHandler) publicSeriesInfo(c *gin.Context, share *store.ComicShare) {
	detail, err := store.GetSeriesDetail(share.SeriesID, "")
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取系列失败"})
		return
	}
	if detail == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "系列不存在或已被删除", "code": "series_missing"})
		return
	}
	items := flattenSeriesItems(detail)
	baseURL := config.JoinBasePath("/api/share/" + share.ID)
	out := make([]seriesShareItemBrief, 0, len(items))
	for i := range items {
		it := &items[i]
		title := it.Comic.Title
		if title == "" {
			title = it.DisplayLabel
		}
		if title == "" {
			title = "第 " + strconv.Itoa(i+1) + " 卷"
		}
		brief := seriesShareItemBrief{
			Index:        i,
			Title:        title,
			DisplayLabel: it.DisplayLabel,
			CoverURL:     baseURL + "/item/" + strconv.Itoa(i) + "/cover",
			IsNovel:      isNovelShareComic(&it.Comic),
			IsPdf:        strings.EqualFold(it.Format, "PDF"),
			PageCount:    it.Comic.PageCount,
		}
		if share.AllowDownload {
			brief.DownloadURL = baseURL + "/item/" + strconv.Itoa(i) + "/download"
		}
		out = append(out, brief)
	}
	_ = store.RecordComicShareView(share.ID)
	c.JSON(http.StatusOK, gin.H{
		"readOnly":      true,
		"targetType":    store.ShareTargetSeries,
		"token":         share.ID,
		"seriesId":      share.SeriesID,
		"title":         detail.Series.Title,
		"author":        detail.Series.Author,
		"description":   detail.Series.Description,
		"coverUrl":      baseURL + "/cover",
		"totalItems":    len(out),
		"items":         out,
		"allowDownload": share.AllowDownload,
		"createdAt":     share.CreatedAt,
		"expiresAt":     share.ExpiresAt,
	})
}

// PublicCover — GET /api/share/:token/cover
func (h *ShareHandler) PublicCover(c *gin.Context) {
	share, ok := resolveActiveShare(c)
	if !ok {
		return
	}
	if share.SeriesID != "" {
		detail, err := store.GetSeriesDetail(share.SeriesID, "")
		if err != nil || detail == nil {
			c.JSON(http.StatusNotFound, gin.H{"error": "封面不可用"})
			return
		}
		serveShareSeriesCover(c, detail)
		return
	}
	comic, ok := shareComicTarget(c, share)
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

// serveShareSeriesCover 输出系列封面：优先系列自己的封面缓存，否则回退到封面卷缩略图。
func serveShareSeriesCover(c *gin.Context, detail *store.SeriesDetail) {
	if detail == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "封面不可用"})
		return
	}
	if cachePath, _, found := archive.ResolveSeriesCoverCachePath(detail.Series.ID); found {
		if data, err := os.ReadFile(cachePath); err == nil && len(data) > 0 {
			mimeType := http.DetectContentType(data)
			c.Header("Content-Type", mimeType)
			c.Header("Cache-Control", "private, max-age=300")
			c.Data(http.StatusOK, mimeType, data)
			return
		}
	}
	coverComicID := detail.Series.CoverComicID
	if coverComicID == "" {
		if items := flattenSeriesItems(detail); len(items) > 0 {
			coverComicID = items[0].Comic.ID
		}
	}
	if coverComicID == "" {
		c.JSON(http.StatusNotFound, gin.H{"error": "封面不可用"})
		return
	}
	data, mimeType, _, err := service.GetComicThumbnail(coverComicID)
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
// 系列分享：按阅读单元序号只读读取某一卷
// ============================================================

// shareSeriesItemAt 返回系列展开后指定序号的阅读单元。
func shareSeriesItemAt(detail *store.SeriesDetail, index int) (*store.SeriesItemDetail, bool) {
	items := flattenSeriesItems(detail)
	if index < 0 || index >= len(items) {
		return nil, false
	}
	return &items[index], true
}

func parseShareItemIndex(c *gin.Context) (int, bool) {
	idx, err := strconv.Atoi(c.Param("itemIndex"))
	if err != nil || idx < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid item index"})
		return 0, false
	}
	return idx, true
}

// PublicSeriesItem — GET /api/share/:token/item/:itemIndex
// 返回系列里某一卷的只读阅读信息（页面/章节列表），与单本分享的 PublicInfo 同形。
func (h *ShareHandler) PublicSeriesItem(c *gin.Context) {
	share, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	baseURL := config.JoinBasePath("/api/share/" + share.ID + "/item/" + strconv.Itoa(idx))
	payload, err := buildShareComicPayload(share, &item.Comic, baseURL)
	if err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "作品内容不可用", "code": "content_unavailable"})
		return
	}
	payload["itemIndex"] = idx
	if item.DisplayLabel != "" {
		payload["displayLabel"] = item.DisplayLabel
	}
	c.JSON(http.StatusOK, payload)
}

// PublicSeriesItemCover — GET /api/share/:token/item/:itemIndex/cover
func (h *ShareHandler) PublicSeriesItemCover(c *gin.Context) {
	_, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	data, mimeType, _, err := service.GetComicThumbnail(item.Comic.ID)
	if err != nil || len(data) == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "封面不可用"})
		return
	}
	c.Header("Content-Type", mimeType)
	c.Header("Cache-Control", "private, max-age=300")
	c.Data(http.StatusOK, mimeType, data)
}

// PublicSeriesItemPageImage — GET /api/share/:token/item/:itemIndex/page/:pageIndex
func (h *ShareHandler) PublicSeriesItemPageImage(c *gin.Context) {
	_, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	pageIndex, err := strconv.Atoi(c.Param("pageIndex"))
	if err != nil || pageIndex < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid page index"})
		return
	}
	serveComicPageImage(c, item.Comic.ID, pageIndex)
}

// PublicSeriesItemChapter — GET /api/share/:token/item/:itemIndex/chapter/:chapterIndex
func (h *ShareHandler) PublicSeriesItemChapter(c *gin.Context) {
	share, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	chapterIndex, err := strconv.Atoi(c.Param("chapterIndex"))
	if err != nil || chapterIndex < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid chapter index"})
		return
	}
	chapter, err := service.GetResolvedChapterContent(item.Comic.ID, chapterIndex)
	if err != nil || chapter == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "章节不存在"})
		return
	}
	content := chapter.Content
	if strings.Contains(content, "/epub-resource/") {
		content = strings.ReplaceAll(
			content,
			config.JoinBasePath("/api/comics/"+item.Comic.ID+"/epub-resource/"),
			config.JoinBasePath("/api/share/"+share.ID+"/item/"+strconv.Itoa(idx)+"/resource/"),
		)
	}
	c.JSON(http.StatusOK, gin.H{
		"content":  content,
		"title":    chapter.Title,
		"mimeType": chapter.MimeType,
	})
}

// PublicSeriesItemResource — GET /api/share/:token/item/:itemIndex/resource/*resourcePath
func (h *ShareHandler) PublicSeriesItemResource(c *gin.Context) {
	_, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	resourcePath := strings.TrimPrefix(c.Param("resourcePath"), "/")
	if resourcePath == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "No resource path provided"})
		return
	}
	result, err := service.GetEpubResource(item.Comic.ID, resourcePath)
	if err != nil || result == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Resource not found"})
		return
	}
	c.Header("Content-Type", result.MimeType)
	c.Header("Cache-Control", "private, max-age=3600")
	c.Data(http.StatusOK, result.MimeType, result.Data)
}

// PublicSeriesItemDownload — GET /api/share/:token/item/:itemIndex/download
// 仅当该系列分享开启了「允许下载」时，才可下载各卷原文件。
func (h *ShareHandler) PublicSeriesItemDownload(c *gin.Context) {
	share, detail, ok := resolveShareSeries(c)
	if !ok {
		return
	}
	idx, ok := parseShareItemIndex(c)
	if !ok {
		return
	}
	item, ok := shareSeriesItemAt(detail, idx)
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "阅读单元不存在", "code": "item_missing"})
		return
	}
	if !share.AllowDownload {
		c.JSON(http.StatusForbidden, gin.H{"error": "该分享未允许下载", "code": "download_disabled"})
		return
	}
	plan, err := service.BuildComicExport(item.Comic.ID, c.Query("format"))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if plan.Temp {
		defer plan.Cleanup()
	}
	writeExportPlan(c, plan)
}

// ============================================================
// 详情页：对某本作品创建/查看/撤销分享（登录 + 可访问该作品）
// ============================================================

type shareCreateBody struct {
	ExpiresInDays int  `json:"expiresInDays"`
	AllowDownload bool `json:"allowDownload"`
}

func bindShareCreateBody(c *gin.Context) (*shareCreateBody, bool) {
	var body shareCreateBody
	if err := c.ShouldBindJSON(&body); err != nil && err != io.EOF {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return nil, false
	}
	if body.ExpiresInDays < 0 || body.ExpiresInDays > 3650 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "有效期需在 0~3650 天之间（0 表示永久）"})
		return nil, false
	}
	return &body, true
}

func shareExpiryFromDays(days int) *time.Time {
	if days <= 0 {
		return nil
	}
	t := time.Now().UTC().Add(time.Duration(days) * 24 * time.Hour)
	return &t
}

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
	body, ok := bindShareCreateBody(c)
	if !ok {
		return
	}
	share, err := store.CreateComicShare(comicID, getUserID(c), body.AllowDownload, shareExpiryFromDays(body.ExpiresInDays))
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
// 系列页：对整个系列创建/查看/撤销分享（登录 + 可访问该书库）
// ============================================================

func seriesShareDetailWithAccess(c *gin.Context, seriesID string) (*store.SeriesDetail, bool) {
	detail, err := store.GetSeriesDetail(seriesID, getUserID(c))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load comic series"})
		return nil, false
	}
	if detail == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Comic series not found"})
		return nil, false
	}
	allowed, err := store.UserCanViewLibrary(getUserID(c), detail.Series.LibraryID)
	if err != nil || !allowed {
		c.JSON(http.StatusForbidden, gin.H{"error": "No access to this library"})
		return nil, false
	}
	return detail, true
}

// CreateSeries — POST /api/series/:id/share  body: { expiresInDays?: number, allowDownload?: boolean }
func (h *ShareHandler) CreateSeries(c *gin.Context) {
	seriesID := c.Param("id")
	detail, ok := seriesShareDetailWithAccess(c, seriesID)
	if !ok {
		return
	}
	body, ok := bindShareCreateBody(c)
	if !ok {
		return
	}
	share, err := store.CreateSeriesShare(seriesID, getUserID(c), body.AllowDownload, shareExpiryFromDays(body.ExpiresInDays))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建分享失败"})
		return
	}
	share.ComicTitle = detail.Series.Title
	share.ComicAuthor = detail.Series.Author
	c.JSON(http.StatusCreated, gin.H{"share": share})
}

// ListForSeries — GET /api/series/:id/share
func (h *ShareHandler) ListForSeries(c *gin.Context) {
	seriesID := c.Param("id")
	if _, ok := seriesShareDetailWithAccess(c, seriesID); !ok {
		return
	}
	list, err := store.ListComicSharesBySeries(seriesID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"shares": list})
}

// DeleteForSeries — DELETE /api/series/:id/share          撤销该系列的全部分享
// DeleteForSeries — DELETE /api/series/:id/share/:shareId 撤销单条（需属于该系列）
func (h *ShareHandler) DeleteForSeries(c *gin.Context) {
	seriesID := c.Param("id")
	if _, ok := seriesShareDetailWithAccess(c, seriesID); !ok {
		return
	}
	if shareID := strings.TrimSpace(c.Param("shareId")); shareID != "" {
		share, err := store.GetComicShare(shareID)
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "读取分享失败"})
			return
		}
		if share == nil || share.SeriesID != seriesID {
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
	n, err := store.DeleteComicSharesBySeries(seriesID)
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
		expiresAt = shareExpiryFromDays(d)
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
