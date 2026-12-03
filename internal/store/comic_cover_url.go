package store

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
)

// onlineComicIDPrefix mirrors source.VirtualIDPrefix. The store package does not
// import the source package to avoid a dependency cycle, so the prefix is
// duplicated here as a constant.
const onlineComicIDPrefix = "online:"

// BuildOnlineCoverURL routes an online book cover through the source image
// proxy so hotlink protection and the source's Referer policy keep working.
// It falls back to the regular thumbnail endpoint when the information needed
// for the proxy is missing.
func BuildOnlineCoverURL(comicID, rawCoverURL string) string {
	cover := strings.TrimSpace(rawCoverURL)
	trimmed := strings.TrimSpace(comicID)
	rest := ""
	if strings.HasPrefix(trimmed, onlineComicIDPrefix) {
		rest = strings.TrimPrefix(trimmed, onlineComicIDPrefix)
	}
	instanceID := ""
	if idx := strings.Index(rest, ":"); idx > 0 {
		instanceID = rest[:idx]
	}
	if instanceID == "" || cover == "" {
		return BuildComicCoverURL(comicID)
	}
	return config.JoinBasePath(fmt.Sprintf(
		"/api/sources/instances/%s/image?url=%s",
		url.PathEscape(instanceID), url.QueryEscape(cover),
	))
}

// applyCoverURL fills CoverURL for a list/detail row. Online books have no local
// file behind /api/comics/:id/thumbnail, so their stored external cover is
// proxied through the owning source instead.
func (c *ComicListItem) applyCoverURL() {
	if strings.HasPrefix(c.ID, onlineComicIDPrefix) && strings.TrimSpace(c.CoverImageURL) != "" {
		c.CoverURL = BuildOnlineCoverURL(c.ID, c.CoverImageURL)
		return
	}
	c.CoverURL = BuildComicCoverURL(c.ID)
}

// BuildComicCoverURL 构造漫画缩略图 URL。
//
// 实现说明：
//   - 当 thumbnail 缓存文件存在时，附带其 ModTime 作为查询参数（?v=<unix>），
//     这样用户在卷详情页"使用内页作为封面"覆盖缓存文件后，URL 会自动变化，
//     从而绕过浏览器/Service Worker 缓存，避免封面已更新但列表页仍显示旧占位图的问题。
//   - 当文件不存在或 stat 失败时，返回不带版本号的基础 URL，由 thumbnail 接口按需生成。
func BuildComicCoverURL(comicID string) string {
	base := config.JoinBasePath(fmt.Sprintf("/api/comics/%s/thumbnail", comicID))
	tw := config.GetThumbnailWidth()
	th := config.GetThumbnailHeight()
	cacheName := fmt.Sprintf("%s_%dx%d.webp", comicID, tw, th)
	cachePath := filepath.Join(config.GetThumbnailsDir(), cacheName)
	if info, err := os.Stat(cachePath); err == nil {
		return fmt.Sprintf("%s?v=%d", base, info.ModTime().Unix())
	}
	return base
}

// BuildGroupCoverURL 构造合集封面缩略图 URL。
// 复用 /api/comics/ 端点，ID 前缀为 "group_" 以区分漫画缩略图。
func BuildGroupCoverURL(groupID int) string {
	coverID := fmt.Sprintf("group_%d", groupID)
	base := config.JoinBasePath(fmt.Sprintf("/api/comics/%s/thumbnail", coverID))
	tw := config.GetThumbnailWidth()
	th := config.GetThumbnailHeight()
	cacheName := fmt.Sprintf("group_%d_%dx%d.webp", groupID, tw, th)
	cachePath := filepath.Join(config.GetThumbnailsDir(), cacheName)
	if info, err := os.Stat(cachePath); err == nil {
		return fmt.Sprintf("%s?v=%d", base, info.ModTime().Unix())
	}
	return base
}

func BuildSeriesCoverURL(seriesID string) string {
	coverID := "series_" + seriesID
	base := config.JoinBasePath(fmt.Sprintf("/api/comics/%s/thumbnail", coverID))
	cachePath := filepath.Join(config.GetThumbnailsDir(), archive.SeriesCoverCacheName(seriesID))
	if info, err := os.Stat(cachePath); err == nil {
		return fmt.Sprintf("%s?v=%d", base, info.ModTime().Unix())
	}
	return base
}
