package service

import (
	"encoding/base64"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

const maxCoverDownloadBytes = 20 << 20

// 合集封面下载去重：同一 groupID 同时只有一个下载任务，其余等待结果
var groupCoverDownload sync.Map  // groupID -> chan struct{}
var seriesCoverDownload sync.Map // seriesID -> chan struct{}

// ============================================================
// Apply metadata to comic
// ============================================================

// BuildRatingUpdates 构建外部评分的更新字段 map，避免在多处重复相同的逻辑。
// 如果 metadata 中没有评分信息，返回 nil。
func BuildRatingUpdates(meta ComicMetadata) map[string]interface{} {
	if meta.ExternalRating == nil {
		return nil
	}
	updates := map[string]interface{}{
		"externalRating":       *meta.ExternalRating,
		"externalRatingSource": meta.ExternalRatingSource,
	}
	if meta.ExternalRatingMax != nil {
		updates["externalRatingMax"] = *meta.ExternalRatingMax
	}
	if meta.ExternalRatingUpdatedAt != nil {
		updates["externalRatingUpdatedAt"] = *meta.ExternalRatingUpdatedAt
	} else {
		updates["externalRatingUpdatedAt"] = time.Now().UTC()
	}
	return updates
}

// NormalizeGenreScript 按站点「标签繁简」配置转换 genre 文本的字形。
//
// genre 与标签同源（都来自刮削），但它单独存在 Comic."genre" 里、不经过标签归一化，
// 所以这里补一层：繁体源刮削出的「純愛, 巨乳」会入库为「纯爱, 巨乳」，
// 与标签、类型筛选保持同一种写法。配置为 off 时不做任何改动。
func NormalizeGenreScript(genre string) string {
	return store.NormalizeTagScript(genre)
}

// ApplyMetadata updates comic fields in DB from metadata.
func ApplyMetadata(comicID string, meta ComicMetadata, lang string, overwrite bool, opts ...ApplyOption) (*store.ComicListItem, error) {
	// 解析可选参数
	opt := ApplyOption{}
	if len(opts) > 0 {
		opt = opts[0]
	}

	existing, err := store.GetComicByID(comicID)
	if err != nil || existing == nil {
		return nil, fmt.Errorf("comic not found: %s", comicID)
	}

	updates := map[string]interface{}{}

	shouldUpdate := func(current string) bool {
		return overwrite || current == ""
	}

	// 字段级勾选：opt.Fields 为空时保持旧行为（全写），非空时只写被勾选的字段。
	if meta.Title != "" && opt.FieldAllowed(FieldTitle) && shouldUpdate(existing.Title) {
		updates["title"] = meta.Title
	}
	if meta.Author != "" && opt.FieldAllowed(FieldAuthor) && shouldUpdate(existing.Author) {
		updates["author"] = meta.Author
	}
	if meta.Publisher != "" && opt.FieldAllowed(FieldPublisher) && shouldUpdate(existing.Publisher) {
		updates["publisher"] = meta.Publisher
	}
	if meta.Description != "" && opt.FieldAllowed(FieldDescription) && shouldUpdate(existing.Description) {
		updates["description"] = meta.Description
	}
	if meta.Language != "" && opt.FieldAllowed(FieldLanguage) && shouldUpdate(existing.Language) {
		updates["language"] = meta.Language
	}
	// genre 与标签同源，统一按「标签繁简」转换后再入库，避免详情的类型栏出现繁体。
	genreValue := NormalizeGenreScript(meta.Genre)
	if meta.Genre != "" && opt.FieldAllowed(FieldGenre) && shouldUpdate(existing.Genre) {
		updates["genre"] = genreValue
	}
	if meta.Year != nil && opt.FieldAllowed(FieldYear) {
		if overwrite || existing.Year == nil {
			updates["year"] = *meta.Year
		}
	}
	if meta.Source != "" && opt.FieldAllowed(FieldSource) {
		updates["metadataSource"] = meta.Source
	}
	// P2-A: 当 skipCover 为 true 时，跳过封面更新
	coverWanted := meta.CoverURL != "" && !opt.SkipCover && opt.FieldAllowed(FieldCover)
	if coverWanted {
		updates["coverImageUrl"] = meta.CoverURL
	}
	// External rating
	if opt.FieldAllowed(FieldRating) {
		for k, v := range BuildRatingUpdates(meta) {
			updates[k] = v
		}
	}

	if len(updates) > 0 {
		if err := store.UpdateComicFields(comicID, updates); err != nil {
			return nil, fmt.Errorf("update comic fields: %w", err)
		}
	}

	// Download cover image as thumbnail（仅在不跳过封面时）。
	// 先清理旧缓存，避免前端在后台下载完成前继续命中旧封面。
	if coverWanted {
		archive.ClearThumbnailCache(comicID)
		go func() {
			if err := cacheCoverAsThumbnail(comicID, meta.CoverURL); err != nil {
				log.Printf("[metadata] Cover cache failed for %s: %v", comicID, err)
			}
		}()
	}

	// Add genres as tags（用转换后的同一个串，保证类型与标签写法一致）
	if genreValue != "" && opt.FieldAllowed(FieldGenre) {
		genres := strings.Split(genreValue, ",")
		var tagNames []string
		for _, g := range genres {
			g = strings.TrimSpace(g)
			if g != "" {
				tagNames = append(tagNames, g)
			}
		}
		if len(tagNames) > 0 {
			_ = store.AddTagsToComic(comicID, tagNames)
		}
	}

	return store.GetComicByID(comicID)
}

// downloadCoverAsThumbnail fetches a cover URL and saves as WebP thumbnail.
func downloadCoverAsThumbnail(comicID, coverURL string) {
	if err := cacheCoverAsThumbnail(comicID, coverURL); err != nil {
		log.Printf("[metadata] Cover cache failed for %s: %v", comicID, err)
	}
}

// fetchCoverBytes 下载封面原始字节。
// 哔咔封面是本项目的代理地址，需要登录态，交给专用通道；其余来源按普通外链下载。
func fetchCoverBytes(coverURL string) ([]byte, error) {
	if strings.HasPrefix(coverURL, BikaImageProxyPath) {
		data, _, err := BikaImageFromProxyURL(coverURL)
		return data, err
	}
	if strings.HasPrefix(coverURL, JMImageProxyPath) {
		data, _, err := JMImageFromProxyURL(coverURL)
		return data, err
	}

	client := metadataHTTPClient(30 * time.Second)
	req, err := http.NewRequest("GET", coverURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "NowenReader/1.0")

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != 200 {
		resp.Body.Close()
		return nil, fmt.Errorf("download cover returned HTTP %d", resp.StatusCode)
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverDownloadBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) == 0 {
		return nil, fmt.Errorf("empty cover response")
	}
	if len(data) > maxCoverDownloadBytes {
		return nil, fmt.Errorf("cover download too large")
	}
	return data, nil
}

func cacheCoverAsThumbnail(comicID, coverURL string) error {
	// Bangumi 等源可能返回 http:// URL，Go HTTP 客户端会跟随重定向，
	// 但显式转为 https 更安全
	coverURL = strings.Replace(coverURL, "http://", "https://", 1)

	thumbPath := archive.ThumbnailCachePath(comicID)
	if err := archive.EnsureThumbnailParentDir(thumbPath); err != nil {
		return err
	}

	imgData, err := fetchCoverBytes(coverURL)
	if err != nil {
		return err
	}

	webpData, _, err := archive.ResizeImageToWebP(imgData, config.GetThumbnailWidth(), config.GetThumbnailHeight(), 85)
	if err != nil {
		return fmt.Errorf("convert cover: %w", err)
	}
	archive.ClearThumbnailCache(comicID)
	if err := archive.EnsureThumbnailParentDir(thumbPath); err != nil {
		return err
	}
	if err := os.WriteFile(thumbPath, webpData, 0644); err != nil {
		return err
	}
	log.Printf("[metadata] Cover cached for %s", comicID)
	return nil
}

// DownloadGroupCover 保存系列封面 URL 到数据库，并下载到本地缓存。
func DownloadGroupCover(groupID int, coverURL string) {
	if coverURL == "" {
		return
	}
	// Bangumi 等源可能返回 http:// URL，强制转为 https://
	coverURL = strings.Replace(coverURL, "http://", "https://", 1)

	// 保存外部 URL 到数据库
	if err := store.UpdateGroupMetadata(groupID, store.GroupMetadataUpdate{
		CoverURL: &coverURL,
	}); err != nil {
		log.Printf("[metadata] Group cover URL save failed for group %d: %v", groupID, err)
		return
	}
	log.Printf("[metadata] Group cover URL saved for group %d", groupID)

	// 下载封面到本地缓存
	downloadGroupCoverToLocal(groupID, coverURL)
}

// downloadGroupCoverToLocal 下载合集封面图片并保存为本地 WebP 缩略图。
// 使用去重机制确保同一 groupID 同时只有一个下载任务。
func downloadGroupCoverToLocal(groupID int, coverURL string) {
	cachePath := archive.GroupCoverCachePath(groupID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return
	}

	// 快速路径：磁盘缓存命中（含旧平铺路径懒迁移）
	if resolvedPath, _, ok := archive.ResolveGroupCoverCachePath(groupID); ok {
		if data, err := os.ReadFile(resolvedPath); err == nil && len(data) > 0 {
			return
		}
	}

	// 去重：如果同一 groupID 正在下载，等待其完成后重新检查缓存
	ch, loaded := groupCoverDownload.LoadOrStore(groupID, make(chan struct{}, 1))
	done := ch.(chan struct{})
	if loaded {
		// 其他 goroutine 正在下载，等待完成
		<-done
		// 重新检查缓存是否被成功写入
		if data, err := os.ReadFile(cachePath); err == nil && len(data) > 0 {
			return
		}
		// 下载失败，等待下次请求时重新尝试
		return
	}

	// 当前 goroutine 负责下载，完成后通知等待者
	defer func() {
		close(done)
		groupCoverDownload.Delete(groupID)
	}()

	downloadGroupCoverToLocalInternal(groupID, coverURL, filepath.Dir(cachePath), cachePath)
}

// downloadGroupCoverToLocalInternal 执行实际的封面下载和保存逻辑。
func downloadGroupCoverToLocalInternal(groupID int, coverURL string, thumbDir string, cachePath string) {
	client := metadataHTTPClient(30 * time.Second)
	req, err := http.NewRequest("GET", coverURL, nil)
	if err != nil {
		return
	}
	req.Header.Set("User-Agent", "NowenReader/1.0")

	resp, err := client.Do(req)
	if err != nil || resp.StatusCode != 200 {
		return
	}
	defer resp.Body.Close()

	imgData, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverDownloadBytes+1))
	if err != nil || len(imgData) == 0 {
		return
	}
	if len(imgData) > maxCoverDownloadBytes {
		log.Printf("[metadata] Group cover download too large for group %d", groupID)
		return
	}

	webpData, _, err := archive.ResizeImageToWebP(imgData, config.GetThumbnailWidth(), config.GetThumbnailHeight(), 85)
	if err != nil {
		// Fallback: 保存原始图片数据
		log.Printf("[metadata] Group cover cache failed for group %d: %v", groupID, err)
		return
	}
	archive.ClearGroupCoverCache(groupID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return
	}
	_ = os.WriteFile(cachePath, webpData, 0644)
	log.Printf("[metadata] Group cover cached locally for group %d", groupID)
}

func CacheGroupCoverDataURL(groupID int, coverDataURL string) error {
	comma := strings.Index(coverDataURL, ",")
	if comma <= 0 || !strings.HasPrefix(coverDataURL, "data:image/") {
		return fmt.Errorf("unsupported data URL")
	}
	meta := coverDataURL[:comma]
	if !strings.Contains(meta, ";base64") {
		return fmt.Errorf("unsupported non-base64 data URL")
	}
	imgData, err := base64.StdEncoding.DecodeString(coverDataURL[comma+1:])
	if err != nil {
		return err
	}
	if len(imgData) == 0 || len(imgData) > maxCoverDownloadBytes {
		return fmt.Errorf("invalid image size")
	}

	cachePath := archive.GroupCoverCachePath(groupID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return err
	}
	webpData, _, err := archive.ResizeImageToWebP(imgData, config.GetThumbnailWidth(), config.GetThumbnailHeight(), 85)
	if err != nil {
		return err
	}
	archive.ClearGroupCoverCache(groupID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return err
	}
	if err := os.WriteFile(cachePath, webpData, 0644); err != nil {
		return err
	}
	log.Printf("[metadata] Group cover cached locally for group %d", groupID)
	return nil
}

func DownloadSeriesCover(seriesID, coverURL string) {
	if seriesID == "" || coverURL == "" {
		return
	}
	coverURL = strings.Replace(coverURL, "http://", "https://", 1)
	if err := store.UpdateSeriesMetadata(seriesID, store.SeriesMetadataUpdate{CoverURL: &coverURL}); err != nil {
		log.Printf("[metadata] Series cover URL save failed for %s: %v", seriesID, err)
		return
	}

	cachePath := archive.SeriesCoverCachePath(seriesID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return
	}
	ch, loaded := seriesCoverDownload.LoadOrStore(seriesID, make(chan struct{}))
	done := ch.(chan struct{})
	if loaded {
		<-done
		return
	}
	defer func() {
		close(done)
		seriesCoverDownload.Delete(seriesID)
	}()

	client := metadataHTTPClient(30 * time.Second)
	req, err := http.NewRequest(http.MethodGet, coverURL, nil)
	if err != nil {
		return
	}
	req.Header.Set("User-Agent", "NowenReader/1.0")
	resp, err := client.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		if resp != nil {
			resp.Body.Close()
		}
		return
	}
	defer resp.Body.Close()
	imgData, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverDownloadBytes+1))
	if err != nil || len(imgData) == 0 || len(imgData) > maxCoverDownloadBytes {
		return
	}
	webpData, _, err := archive.ResizeImageToWebP(imgData, config.GetThumbnailWidth(), config.GetThumbnailHeight(), 85)
	if err != nil {
		return
	}
	archive.ClearSeriesCoverCache(seriesID)
	if err := archive.EnsureThumbnailParentDir(cachePath); err != nil {
		return
	}
	if err := os.WriteFile(cachePath, webpData, 0644); err != nil {
		return
	}
	log.Printf("[metadata] Series cover cached locally for %s", seriesID)
}

// ============================================================
// HTTP helpers
// ============================================================

// maxRetries429 是遇到 HTTP 429 时的最大重试次数
const maxRetries429 = 3

// retryAfterFromHeader 从 Retry-After 头中解析等待秒数，默认返回 fallback
