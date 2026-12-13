package handler

import (
	"bytes"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

type optionalSeriesDepth struct {
	Set   bool
	Valid bool
	Value int
	Err   string
}

func (o *optionalSeriesDepth) UnmarshalJSON(data []byte) error {
	o.Set = true
	trimmed := bytes.TrimSpace(data)
	const invalidMsg = "seriesDepth must be an integer between 1 and 8"
	if bytes.Equal(trimmed, []byte("null")) || len(trimmed) == 0 {
		o.Err = invalidMsg
		return nil
	}
	if trimmed[0] == '"' || trimmed[0] == '{' || trimmed[0] == '[' ||
		bytes.Equal(trimmed, []byte("true")) || bytes.Equal(trimmed, []byte("false")) {
		o.Err = invalidMsg
		return nil
	}
	if bytes.ContainsAny(trimmed, ".eE") {
		o.Err = invalidMsg
		return nil
	}
	val, err := strconv.Atoi(string(trimmed))
	if err != nil || val < store.MinLibrarySeriesDepth || val > store.MaxLibrarySeriesDepth {
		o.Err = invalidMsg
		return nil
	}
	o.Valid = true
	o.Value = val
	return nil
}

// LibraryHandler handles library management API endpoints.
type LibraryHandler struct{}

// NewLibraryHandler creates a new LibraryHandler.
func NewLibraryHandler() *LibraryHandler {
	return &LibraryHandler{}
}

// ============================================================
// GET /api/admin/libraries — List all libraries
// ============================================================

func (h *LibraryHandler) ListLibraries(c *gin.Context) {
	_ = service.EnsureComicSeriesFresh()
	libraries, err := store.GetAllLibraries()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch libraries"})
		return
	}

	counts, _ := store.GetAllLibraryCounts()

	// Add physical comic count and logical shelf/work count for each library
	type libraryWithCount struct {
		model.Library
		ComicCount int `json:"comicCount"`
		ShelfCount int `json:"shelfCount"`
	}

	result := make([]libraryWithCount, len(libraries))
	for i, lib := range libraries {
		stat := counts[lib.ID]
		result[i] = libraryWithCount{
			Library:    lib,
			ComicCount: stat.ComicCount,
			ShelfCount: stat.ShelfCount,
		}
	}

	c.JSON(http.StatusOK, gin.H{"libraries": result})
}

// ============================================================
// POST /api/admin/libraries — Create library
// ============================================================

func (h *LibraryHandler) CreateLibrary(c *gin.Context) {
	var req struct {
		Name              string                   `json:"name" binding:"required"`
		Type              string                   `json:"type" binding:"required"`
		Layout            *string                  `json:"layout"`
		Locked            *bool                    `json:"locked"`
		SeriesDepth       optionalSeriesDepth      `json:"seriesDepth"`
		EditionMergeScope *string                  `json:"editionMergeScope"`
		RootPath          string                   `json:"rootPath"`
		RootPaths         []string                 `json:"rootPaths"`
		Enabled           *bool                    `json:"enabled"`
		SortOrder         *int                     `json:"sortOrder"`
		DefaultAccess     *string                  `json:"defaultAccess"`
		ScanEnabled       *bool                    `json:"scanEnabled"`
		SkipScrape        *bool                    `json:"skipScrape"`
		NamingRule        *model.LibraryNamingRule `json:"namingRule"`
	}

	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	// Validate type
	if req.Type != "comic" && req.Type != "novel" && req.Type != "mixed" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Type must be comic, novel, or mixed"})
		return
	}

	seriesDepth := store.DefaultLibrarySeriesDepth
	if req.SeriesDepth.Set {
		if !req.SeriesDepth.Valid {
			c.JSON(http.StatusBadRequest, gin.H{"error": req.SeriesDepth.Err})
			return
		}
		seriesDepth = req.SeriesDepth.Value
	}
	if req.Type == "novel" && seriesDepth != store.DefaultLibrarySeriesDepth {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Novel libraries only support seriesDepth = 1"})
		return
	}

	layout := store.NormalizeLibraryLayout("")
	if req.Layout != nil {
		if !store.IsValidLibraryLayout(*req.Layout) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "layout must be standard or calibre"})
			return
		}
		layout = store.NormalizeLibraryLayout(*req.Layout)
	}
	// Calibre 书库每本漫画都是独立作品，作品深度不适用。
	if layout == "calibre" {
		seriesDepth = store.DefaultLibrarySeriesDepth
	}

	editionMergeScope := store.EditionMergeScopeDirectory
	if req.EditionMergeScope != nil {
		if !store.IsValidEditionMergeScope(*req.EditionMergeScope) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "editionMergeScope must be directory, library, or global"})
			return
		}
		editionMergeScope = strings.TrimSpace(*req.EditionMergeScope)
	}

	// 处理 rootPaths：优先使用 rootPaths，如果都没有则报错
	rootPath := strings.TrimSpace(req.RootPath)
	allPaths := req.RootPaths
	if rootPath == "" && len(allPaths) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "rootPath or rootPaths is required"})
		return
	}
	if rootPath == "" && len(allPaths) > 0 {
		rootPath = strings.TrimSpace(allPaths[0])
	}
	// 确保主路径在 rootPaths 列表中
	if len(allPaths) == 0 {
		allPaths = []string{rootPath}
	} else {
		found := false
		for _, p := range allPaths {
			if strings.TrimSpace(p) == rootPath {
				found = true
				break
			}
		}
		if !found {
			allPaths = append([]string{rootPath}, allPaths...)
		}
	}

	// 验证路径：去空、去重、检查重叠
	allPaths = validateAndCleanRootPaths(allPaths)
	if len(allPaths) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "All root paths are empty"})
		return
	}
	rootPath = allPaths[0]
	conflicts, err := service.ValidateLibraryRootUniqueness("", allPaths)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to validate library paths"})
		return
	}
	if len(conflicts) > 0 {
		c.JSON(http.StatusConflict, gin.H{
			"error":     "A root path is already assigned to another library",
			"conflicts": conflicts,
		})
		return
	}

	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}

	sortOrder := 0
	if req.SortOrder != nil {
		sortOrder = *req.SortOrder
	}

	defaultAccess := "private"
	if req.DefaultAccess != nil && (*req.DefaultAccess == "public" || *req.DefaultAccess == "private") {
		defaultAccess = *req.DefaultAccess
	}

	scanEnabled := true
	if req.ScanEnabled != nil {
		scanEnabled = *req.ScanEnabled
	}

	skipScrape := false
	if req.SkipScrape != nil {
		skipScrape = *req.SkipScrape
	}

	// Calibre 库默认锁定：只读扫描，绝不改动 Calibre 管理的原文件。
	locked := layout == "calibre"
	if req.Locked != nil {
		locked = *req.Locked
	}

	lib := &model.Library{
		Name:              req.Name,
		Type:              req.Type,
		Layout:            layout,
		Locked:            locked,
		SeriesDepth:       seriesDepth,
		EditionMergeScope: editionMergeScope,
		RootPath:          rootPath,
		RootPaths:         allPaths,
		Enabled:           enabled,
		SortOrder:         sortOrder,
		DefaultAccess:     defaultAccess,
		ScanEnabled:       scanEnabled,
		SkipScrape:        skipScrape,
	}

	if err := store.CreateLibrary(lib); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to create library"})
		return
	}

	// 本子名字命名规则（书库级）。nil 表示不配置（全部关闭）。
	if req.NamingRule != nil {
		if err := store.SetLibraryNamingRule(lib.ID, req.NamingRule); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to save naming rule"})
			return
		}
		lib.NamingRule = req.NamingRule
	}

	c.JSON(http.StatusCreated, gin.H{"library": lib})
}

// ============================================================
// PUT /api/admin/libraries/:id — Update library
// ============================================================

func (h *LibraryHandler) UpdateLibrary(c *gin.Context) {
	id := c.Param("id")

	existing, err := store.GetLibraryByID(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library"})
		return
	}
	if existing == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Library not found"})
		return
	}

	var req struct {
		Name                   *string                  `json:"name"`
		Type                   *string                  `json:"type"`
		Layout                 *string                  `json:"layout"`
		Locked                 *bool                    `json:"locked"`
		SeriesDepth            optionalSeriesDepth      `json:"seriesDepth"`
		EditionMergeScope      *string                  `json:"editionMergeScope"`
		ExpectedSourceRevision *string                  `json:"expectedSourceRevision"`
		RootPath               *string                  `json:"rootPath"`
		RootPaths              []string                 `json:"rootPaths"`
		Enabled                *bool                    `json:"enabled"`
		SortOrder              *int                     `json:"sortOrder"`
		DefaultAccess          *string                  `json:"defaultAccess"`
		ScanEnabled            *bool                    `json:"scanEnabled"`
		SkipScrape             *bool                    `json:"skipScrape"`
		NamingRule             *model.LibraryNamingRule `json:"namingRule"`
	}

	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	if req.SeriesDepth.Set && !req.SeriesDepth.Valid {
		c.JSON(http.StatusBadRequest, gin.H{"error": req.SeriesDepth.Err})
		return
	}
	if req.EditionMergeScope != nil && !store.IsValidEditionMergeScope(*req.EditionMergeScope) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "editionMergeScope must be directory, library, or global"})
		return
	}
	previousLayout := existing.Layout
	if req.Layout != nil {
		if !store.IsValidLibraryLayout(*req.Layout) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "layout must be standard or calibre"})
			return
		}
		existing.Layout = store.NormalizeLibraryLayout(*req.Layout)
		// 切换到 Calibre 时默认锁定；切回标准库时默认解除锁定，除非请求显式指定。
		if req.Locked == nil && previousLayout != existing.Layout {
			existing.Locked = existing.Layout == "calibre"
		}
	}
	if req.Locked != nil {
		existing.Locked = *req.Locked
	}

	if existing.Layout == "calibre" {
		existing.SeriesDepth = store.DefaultLibrarySeriesDepth
	}
	previousDepth := store.NormalizeSeriesDepth(existing.SeriesDepth)
	previousType := existing.Type

	if req.Name != nil {
		existing.Name = *req.Name
	}
	if req.Type != nil {
		if *req.Type != "comic" && *req.Type != "novel" && *req.Type != "mixed" {
			c.JSON(http.StatusBadRequest, gin.H{"error": "Type must be comic, novel, or mixed"})
			return
		}
		existing.Type = *req.Type
	}
	if req.SeriesDepth.Set && existing.Layout != "calibre" {
		existing.SeriesDepth = req.SeriesDepth.Value
	}
	if req.EditionMergeScope != nil {
		existing.EditionMergeScope = strings.TrimSpace(*req.EditionMergeScope)
	}
	if existing.Type == "novel" && existing.SeriesDepth != store.DefaultLibrarySeriesDepth {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Novel libraries only support seriesDepth = 1"})
		return
	}
	if req.RootPath != nil {
		cleanedRoot := strings.TrimSpace(*req.RootPath)
		if cleanedRoot == "" {
			c.JSON(http.StatusBadRequest, gin.H{"error": "rootPath cannot be empty"})
			return
		}
		cleanedRoot = filepath.Clean(cleanedRoot)
		existing.RootPath = cleanedRoot
		if req.RootPaths == nil {
			paths := append([]string(nil), existing.RootPaths...)
			if len(paths) == 0 {
				paths = []string{cleanedRoot}
			} else {
				paths[0] = cleanedRoot
			}
			existing.RootPaths = validateAndCleanRootPaths(paths)
		}
	}
	if req.RootPaths != nil {
		// 验证路径：去空、去重、检查重叠
		cleanedPaths := validateAndCleanRootPaths(req.RootPaths)
		if len(cleanedPaths) == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "rootPaths must contain at least one path"})
			return
		}
		existing.RootPaths = cleanedPaths
		if len(cleanedPaths) > 0 {
			existing.RootPath = cleanedPaths[0]
		}
	}
	if req.RootPath != nil || req.RootPaths != nil {
		paths := existing.RootPaths
		if len(paths) == 0 {
			paths = []string{existing.RootPath}
		}
		conflicts, validateErr := service.ValidateLibraryRootUniqueness(id, paths)
		if validateErr != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to validate library paths"})
			return
		}
		if len(conflicts) > 0 {
			c.JSON(http.StatusConflict, gin.H{
				"error":     "A root path is already assigned to another library",
				"conflicts": conflicts,
			})
			return
		}
	}
	if req.Enabled != nil {
		existing.Enabled = *req.Enabled
	}
	if req.SortOrder != nil {
		existing.SortOrder = *req.SortOrder
	}
	if req.DefaultAccess != nil && (*req.DefaultAccess == "public" || *req.DefaultAccess == "private") {
		existing.DefaultAccess = *req.DefaultAccess
	}
	if req.ScanEnabled != nil {
		existing.ScanEnabled = *req.ScanEnabled
	}
	if req.SkipScrape != nil {
		existing.SkipScrape = *req.SkipScrape
	}

	// 本子名字命名规则（书库级）：仅在请求显式带 namingRule 时更新；
	// 放在 seriesDepth 提前返回分支之前，确保任一路径都能持久化。
	if req.NamingRule != nil {
		if err := store.SetLibraryNamingRule(existing.ID, req.NamingRule); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to save naming rule"})
			return
		}
		existing.NamingRule = req.NamingRule
	}

	if existing.Type == "comic" && (existing.SeriesDepth != previousDepth || previousType != "comic") {
		expectedRev := ""
		if req.ExpectedSourceRevision != nil {
			expectedRev = strings.TrimSpace(*req.ExpectedSourceRevision)
		}
		res, applyErr := service.ApplyLibrarySeriesDepthUpdate(existing, expectedRev, getUserID(c))
		if applyErr != nil {
			var conflictErr *store.SeriesLayoutConflictError
			if errors.As(applyErr, &conflictErr) {
				writeSeriesLayoutConflictResponse(c, conflictErr)
				return
			}
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to apply library series depth update"})
			return
		}
		// 切到 Calibre 后系列投影必须立即清空，哪怕本次同时改了作品深度。
		if previousLayout != existing.Layout && existing.Layout == "calibre" {
			if rebuildErr := service.RebuildComicSeriesForLibrary(existing.ID); rebuildErr != nil {
				log.Printf("[series] clear calibre series after depth update failed: %v", rebuildErr)
			}
		}
		if req.RootPath != nil || req.RootPaths != nil {
			service.InvalidateAllCaches()
		}
		c.JSON(http.StatusOK, gin.H{
			"library":  res.Library,
			"snapshot": res.Snapshot,
		})
		return
	}

	if err := store.UpdateLibrary(existing); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update library"})
		return
	}
	if previousLayout != existing.Layout && existing.Layout == "calibre" {
		if rebuildErr := service.RebuildComicSeriesForLibrary(existing.ID); rebuildErr != nil {
			log.Printf("[series] clear calibre series after layout update failed: %v", rebuildErr)
		}
	}

	// 路径变更后清理服务端缓存，防止 readerPool/pageListCache 指向旧路径
	if req.RootPath != nil || req.RootPaths != nil {
		service.InvalidateAllCaches()
	}

	c.JSON(http.StatusOK, gin.H{"library": existing})
}

// ============================================================
// DELETE /api/admin/libraries/:id — Delete library and its indexed contents/cache
// ============================================================

func (h *LibraryHandler) DeleteLibrary(c *gin.Context) {
	id := c.Param("id")

	existing, err := store.GetLibraryByID(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library"})
		return
	}
	if existing == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Library not found"})
		return
	}

	comicIDs, err := store.GetComicIDsByLibraryID(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library contents"})
		return
	}

	ids := make([]string, 0, len(comicIDs))
	for comicID := range comicIDs {
		ids = append(ids, comicID)
	}

	thumbnailCacheDeleted, pageCacheDeleted := cleanupLibraryContentCaches(comicIDs)

	deletedContents := int64(0)
	if len(ids) > 0 {
		deletedContents, err = store.BatchDeleteComics(ids)
		if err != nil {
			log.Printf("[library] Failed to delete contents for library %s: %v", id, err)
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to delete library contents"})
			return
		}
	}

	if err := store.DeleteLibrary(id); err != nil {
		log.Printf("[library] Failed to delete library %s: %v", id, err)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to delete library"})
		return
	}

	// 清理服务端内存缓存（readerPool + pageListCache）
	service.InvalidateAllCaches()

	c.JSON(http.StatusOK, gin.H{
		"success":               true,
		"libraryId":             existing.ID,
		"libraryName":           existing.Name,
		"deletedContents":       deletedContents,
		"thumbnailCacheDeleted": thumbnailCacheDeleted,
		"pageCacheDeleted":      pageCacheDeleted,
		"deleteSourceFiles":     false,
	})
}

// ============================================================
// GET /api/libraries/accessible — List libraries the current user can access
// ============================================================

func (h *LibraryHandler) ListAccessibleLibraries(c *gin.Context) {
	uid := getUserID(c)
	if uid == "" {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "Login required"})
		return
	}

	_ = service.EnsureComicSeriesFresh()
	queryStarted := time.Now()
	libraries, err := store.GetAccessibleLibrariesWithCount(uid)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch accessible libraries"})
		return
	}

	recordLibraryQuery(c, "libraries", queryStarted, len(libraries), len(libraries))
	c.JSON(http.StatusOK, gin.H{"libraries": libraries})
}

func cleanupLibraryContentCaches(comicIDs map[string]struct{}) (thumbnailDeleted int, pageDeleted int) {
	if len(comicIDs) == 0 {
		return 0, 0
	}

	pagesDir := config.GetPagesCacheDir()

	for comicID := range comicIDs {
		if archive.ClearThumbnailCacheCount(comicID) > 0 {
			thumbnailDeleted++
		}

		if pageCachePath, ok := safeCachePath(pagesDir, comicID); ok {
			if _, err := os.Stat(pageCachePath); err == nil {
				if err := os.RemoveAll(pageCachePath); err == nil {
					pageDeleted++
				}
			}
		}
	}

	return thumbnailDeleted, pageDeleted
}

func safeCachePath(root string, name string) (string, bool) {
	if strings.TrimSpace(root) == "" || strings.TrimSpace(name) == "" {
		return "", false
	}
	candidate := filepath.Join(root, filepath.Clean(name))
	rel, err := filepath.Rel(root, candidate)
	if err != nil || rel == "." || strings.HasPrefix(rel, "..") || filepath.IsAbs(rel) {
		return "", false
	}
	return candidate, true
}

// ============================================================
// POST /api/admin/libraries/:id/scan — Scan library
// ============================================================

func (h *LibraryHandler) ScanLibrary(c *gin.Context) {
	id := c.Param("id")
	user := middleware.GetCurrentUser(c)
	if user == nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "Unauthorized"})
		return
	}
	existing, err := store.GetLibraryByID(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library"})
		return
	}
	if existing == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Library not found"})
		return
	}
	canManage, permissionErr := store.UserCanManageLibrary(user.ID, id)
	if permissionErr != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to check library permission"})
		return
	}
	if !canManage {
		c.JSON(http.StatusForbidden, gin.H{"error": "Forbidden: no manage permission for this library"})
		return
	}

	added, removed, err := service.SyncLibraryByID(id)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	// 没有增删就没有新的归属冲突，跳过扫描后的所有权校准（它会逐条 stat 文件）。
	if added == 0 && removed == 0 {
		c.Set(scanOwnershipSkipKey, true)
	}

	lib, _ := store.GetLibraryByID(id)
	c.JSON(http.StatusOK, gin.H{"added": added, "removed": removed, "library": lib})
}

// OwnershipPreview reports rows that resolve to the same physical file or are
// assigned to a parent library instead of the deepest matching root.
func (h *LibraryHandler) OwnershipPreview(c *gin.Context) {
	preview, err := service.PreviewLibraryOwnership()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to inspect library ownership: " + err.Error()})
		return
	}
	c.JSON(http.StatusOK, preview)
}

func (h *LibraryHandler) ReconcileOwnership(c *gin.Context) {
	var req struct {
		Confirm    bool              `json:"confirm"`
		RootOwners map[string]string `json:"rootOwners"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || !req.Confirm {
		c.JSON(http.StatusBadRequest, gin.H{"error": "confirm=true is required"})
		return
	}
	result, err := service.ReconcileLibraryOwnership(req.RootOwners)
	if err != nil {
		status := http.StatusInternalServerError
		if result != nil && result.Blocked > 0 {
			status = http.StatusConflict
		}
		c.JSON(status, gin.H{"error": err.Error(), "result": result})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true, "result": result})
}

// ============================================================
// POST /api/admin/libraries/:id/delete-preview — Dry-run delete preview
// ============================================================

func (h *LibraryHandler) DeletePreview(c *gin.Context) {
	id := c.Param("id")

	existing, err := store.GetLibraryByID(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library"})
		return
	}
	if existing == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Library not found"})
		return
	}

	comicCount, novelCount, contentCount, err := store.GetLibraryContentCounts(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to compute library content counts"})
		return
	}

	thumbnailCacheCount := 0
	pageCacheCount := 0

	if comicCount > 0 {
		ids, err := store.GetComicIDsByLibraryID(id)
		if err == nil {
			pagesDir := config.GetPagesCacheDir()

			for comicID := range ids {
				if archive.HasThumbnailCache(comicID) {
					thumbnailCacheCount++
				}
				if pageCachePath, ok := safeCachePath(pagesDir, comicID); ok {
					if _, err := os.Stat(pageCachePath); err == nil {
						pageCacheCount++
					}
				}
			}
		}
	}

	warnings := []string{}
	if comicCount > 0 {
		warnings = append(warnings, "删除将同时清理该书库下的所有内容索引与阅读记录")
	}

	resp := gin.H{
		"libraryId":               existing.ID,
		"libraryName":             existing.Name,
		"isDefaultLibrary":        strings.EqualFold(existing.ID, "default"),
		"comicCount":              comicCount,
		"novelCount":              novelCount,
		"contentCount":            contentCount,
		"thumbnailCacheCount":     thumbnailCacheCount,
		"pageCacheCount":          pageCacheCount,
		"estimatedCacheSizeBytes": 0,
		"deleteSourceFiles":       false,
		"willDelete": []string{
			"library record",
			"comic records",
			"comic tag relations",
			"comic category relations",
			"reading states",
			"reading sessions",
			"group items",
			"thumbnail cache",
			"page cache",
		},
		"willKeep": []string{
			"source files",
			"source folders",
			"user accounts",
			"site config",
		},
		"warnings": warnings,
	}

	c.JSON(http.StatusOK, resp)
}

// ============================================================
// GET /api/admin/users/:id/library-access — Get user library access
// ============================================================

func (h *LibraryHandler) GetUserLibraryAccess(c *gin.Context) {
	userID := c.Param("id")

	// Verify user exists
	user, err := store.GetUserByID(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch user"})
		return
	}
	if user == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "User not found"})
		return
	}

	accesses, err := store.GetUserLibraryAccess(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch library access"})
		return
	}

	// Get all libraries for context
	libraries, err := store.GetAllLibraries()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch libraries"})
		return
	}

	// Build access map
	accessMap := make(map[string]model.UserLibraryAccess)
	for _, access := range accesses {
		accessMap[access.LibraryID] = access
	}

	// Collect inherited group permissions so the UI can explain the effective result.
	type permissionSource struct {
		Type        string `json:"type"`
		ID          string `json:"id,omitempty"`
		Name        string `json:"name"`
		CanView     bool   `json:"canView"`
		CanDownload bool   `json:"canDownload"`
		CanManage   bool   `json:"canManage"`
	}
	groupSources := make(map[string][]permissionSource)
	groups, err := store.GetUserGroups(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch user groups"})
		return
	}
	for _, group := range groups {
		groupAccess, accessErr := store.GetGroupLibraryAccess(group.ID)
		if accessErr != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch group library access"})
			return
		}
		for _, access := range groupAccess {
			if !access.CanView && !access.CanDownload && !access.CanManage {
				continue
			}
			groupSources[access.LibraryID] = append(groupSources[access.LibraryID], permissionSource{
				Type:        "group",
				ID:          group.ID,
				Name:        group.Name,
				CanView:     access.CanView,
				CanDownload: access.CanDownload,
				CanManage:   access.CanManage,
			})
		}
	}

	// Build result with all libraries
	type libraryAccess struct {
		model.Library
		CanView              bool               `json:"canView"`
		CanDownload          bool               `json:"canDownload"`
		CanManage            bool               `json:"canManage"`
		EffectiveCanView     bool               `json:"effectiveCanView"`
		EffectiveCanDownload bool               `json:"effectiveCanDownload"`
		EffectiveCanManage   bool               `json:"effectiveCanManage"`
		PermissionSources    []permissionSource `json:"permissionSources"`
	}

	result := make([]libraryAccess, len(libraries))
	for i, lib := range libraries {
		access := accessMap[lib.ID]
		sources := make([]permissionSource, 0, len(groupSources[lib.ID])+2)
		effectiveView := access.CanView
		effectiveDownload := access.CanDownload
		effectiveManage := access.CanManage
		if access.CanView || access.CanDownload || access.CanManage {
			sources = append(sources, permissionSource{
				Type: "direct", ID: userID, Name: "用户直接授权",
				CanView: access.CanView, CanDownload: access.CanDownload, CanManage: access.CanManage,
			})
		}
		if lib.DefaultAccess == "public" {
			effectiveView = true
			sources = append(sources, permissionSource{Type: "public", Name: "公开书库", CanView: true})
		}
		for _, source := range groupSources[lib.ID] {
			effectiveView = effectiveView || source.CanView
			effectiveDownload = effectiveDownload || source.CanDownload
			effectiveManage = effectiveManage || source.CanManage
			sources = append(sources, source)
		}
		if user.Role == "admin" && lib.Enabled {
			effectiveView, effectiveDownload, effectiveManage = true, true, true
			sources = []permissionSource{{
				Type: "admin", ID: userID, Name: "管理员身份",
				CanView: true, CanDownload: true, CanManage: true,
			}}
		}
		if !lib.Enabled {
			effectiveView, effectiveDownload, effectiveManage = false, false, false
		}
		result[i] = libraryAccess{
			Library:              lib,
			CanView:              access.CanView,
			CanDownload:          access.CanDownload,
			CanManage:            access.CanManage,
			EffectiveCanView:     effectiveView,
			EffectiveCanDownload: effectiveDownload,
			EffectiveCanManage:   effectiveManage,
			PermissionSources:    sources,
		}
	}

	c.JSON(http.StatusOK, gin.H{
		"userId":    userID,
		"libraries": result,
	})
}

// ============================================================
// PUT /api/admin/users/:id/library-access — Set user library access
// ============================================================

func (h *LibraryHandler) SetUserLibraryAccess(c *gin.Context) {
	userID := c.Param("id")

	// Verify user exists
	user, err := store.GetUserByID(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to fetch user"})
		return
	}
	if user == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "User not found"})
		return
	}

	// Prevent modifying admin's access
	if user.Role == "admin" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Cannot modify admin library access"})
		return
	}

	var req struct {
		LibraryIDs    []string                 `json:"libraryIds"`
		LibraryAccess []store.LibraryAccessReq `json:"libraryAccess"`
	}

	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	// 兼容旧版前端：如果只传了 libraryIds 字符串数组，转换成 LibraryAccessReq
	if len(req.LibraryAccess) == 0 && len(req.LibraryIDs) > 0 {
		for _, id := range req.LibraryIDs {
			req.LibraryAccess = append(req.LibraryAccess, store.LibraryAccessReq{
				LibraryID:   id,
				CanView:     true,
				CanDownload: false,
				CanManage:   false,
			})
		}
	}

	if err := store.SetUserLibraryAccess(userID, req.LibraryAccess); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to update library access"})
		return
	}

	c.JSON(http.StatusOK, gin.H{"success": true})
}

// validateAndCleanRootPaths 验证并清理根目录路径列表：
// 1. 去除空白路径
// 2. 去除重复路径
// 3. 检查路径重叠（一个路径是另一个的子目录）
func validateAndCleanRootPaths(paths []string) []string {
	// 清理并去空
	cleaned := make([]string, 0, len(paths))
	seen := make(map[string]bool)
	for _, p := range paths {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		p = filepath.Clean(p)
		if seen[p] {
			continue
		}
		seen[p] = true
		cleaned = append(cleaned, p)
	}

	// 检查路径重叠
	for i := 0; i < len(cleaned); i++ {
		for j := i + 1; j < len(cleaned); j++ {
			a, b := cleaned[i], cleaned[j]
			// 确保 a 是较短的路径
			if len(a) > len(b) {
				a, b = b, a
			}
			// 检查 b 是否以 a + "/" 开头（即 b 是 a 的子目录）
			if strings.HasPrefix(b, a+"/") {
				// 移除较长的路径（子目录）
				cleaned = append(cleaned[:j], cleaned[j+1:]...)
				j--
			}
		}
	}

	return cleaned
}

// ReorderLibraries 按给定顺序重排书库显示位置。
// 只传部分 ID 时其余书库追加到末尾，返回重排后的完整列表。
//
// PUT /api/admin/library-order
func (h *LibraryHandler) ReorderLibraries(c *gin.Context) {
	var body struct {
		IDs []string `json:"ids"`
	}
	if err := c.ShouldBindJSON(&body); err != nil || len(body.IDs) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "ids array is required"})
		return
	}

	if err := store.ReorderLibraries(body.IDs); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to reorder libraries: " + err.Error()})
		return
	}

	libraries, err := store.GetAllLibraries()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load libraries"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true, "libraries": libraries})
}
