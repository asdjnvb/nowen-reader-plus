package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

func registerMetadataRoutes(api *gin.RouterGroup) {
	// Phase 4: Metadata, OPDS, Recommendations, etc.
	// ============================================================

	// Metadata scraping — requires admin + scraper enabled
	meta := NewMetadataHandler()
	metadataGroup := api.Group("/metadata")
	metadataGroup.Use(middleware.AdminRequired(), middleware.ScraperRequired())
	{
		metadataGroup.GET("/search", meta.Search)
		metadataGroup.POST("/search", meta.Search)
		metadataGroup.POST("/apply", meta.Apply)
		metadataGroup.POST("/scan", meta.Scan)
		metadataGroup.POST("/novel-scan", meta.NovelScan)
		metadataGroup.POST("/batch", meta.Batch)
		metadataGroup.POST("/translate-batch", meta.TranslateBatch)
		metadataGroup.GET("/stats", meta.Stats)
		metadataGroup.GET("/providers", meta.Providers)
		metadataGroup.GET("/library", meta.Library)
		metadataGroup.POST("/batch-selected", meta.BatchSelected)
		metadataGroup.POST("/clear", meta.ClearMetadata)
		metadataGroup.POST("/batch-rename", meta.BatchRename)
		metadataGroup.GET("/folder-tree", meta.FolderTree)
		metadataGroup.GET("/bika/image", meta.BikaImage)
		metadataGroup.GET("/jm/image", meta.JMImage)
		metadataGroup.POST("/batch-folder", meta.BatchFolder)
	}

	// 刮削代理连通性测试：只要求管理员身份，不要求「刮削已开启」——
	// 排查「为什么刮不到」时，往往正是在刮削开关未打开的情况下先测出口。
	metaAdmin := api.Group("/metadata")
	metaAdmin.Use(middleware.AdminRequired())
	{
		metaAdmin.POST("/proxy-test", meta.ProxyTest)
		metaAdmin.GET("/translate-logs", meta.TranslateLogs)
		metaAdmin.DELETE("/translate-logs", meta.ClearTranslateLogs)
	}

	// OPDS 1.2 protocol — browser session, Bearer API key, or scoped Basic API key.
	opds := NewOPDSHandler()
	opdsGroup := api.Group("/opds")
	opdsGroup.Use(middleware.OPDSAuthRequired())
	{
		opdsGroup.GET("", opds.Root)
		opdsGroup.GET("/all", opds.All)
		opdsGroup.GET("/recent", opds.Recent)
		opdsGroup.GET("/favorites", opds.Favorites)
		opdsGroup.GET("/collections", opds.Collections)
		opdsGroup.GET("/collections/:id", opds.CollectionDetail)
		opdsGroup.GET("/collections/:id/cover", opds.CollectionCover)
		opdsGroup.GET("/series", opds.Series)
		opdsGroup.GET("/series/:id", opds.SeriesDetail)
		opdsGroup.GET("/series/:id/cover", opds.SeriesCover)
		opdsGroup.GET("/search.xml", opds.SearchDescription)
		opdsGroup.GET("/search", opds.Search)
		opdsGroup.GET("/cover/:id", opds.Cover)
		opdsGroup.GET("/stream/:id", opds.StreamPage)
		opdsGroup.GET("/download/:id", opds.Download)
		opdsGroup.HEAD("/download/:id", opds.Download)
		opdsGroup.GET("/download/:id/:filename", opds.Download)
		opdsGroup.HEAD("/download/:id/:filename", opds.Download)
	}

	// Recommendations — require auth
	rec := NewRecommendationHandler()
	recRead := api.Group("/recommendations")
	recRead.Use(middleware.AuthRequired())
	{
		recRead.GET("", rec.GetRecommendations)
		recRead.GET("/similar/:id", rec.GetSimilar)
	}

	// Tag translation — requires admin
	tagTranslate := NewTagTranslateHandler()
	tagTranslateAdmin := api.Group("")
	tagTranslateAdmin.Use(middleware.AdminRequired())
	{
		tagTranslateAdmin.POST("/tags/translate", tagTranslate.TranslateTags)
	}

	// 翻译引擎管理 API — read requires auth
	translateRead := api.Group("/translate")
	translateRead.Use(middleware.AuthRequired())
	{
		translateRead.GET("/engines", tagTranslate.GetEngines)
		translateRead.GET("/config", tagTranslate.GetTranslateConfig)
		translateRead.GET("/health", tagTranslate.GetEngineHealth)
		translateRead.GET("/cache/stats", tagTranslate.GetCacheStats)
	}

	translateWrite := api.Group("/translate")
	translateWrite.Use(middleware.AdminRequired())
	{
		translateWrite.PUT("/config", tagTranslate.UpdateTranslateConfig)
		translateWrite.DELETE("/cache", tagTranslate.ClearCache)
		translateWrite.POST("/test", tagTranslate.TestEngine)
	}

	// ============================================================
	// Comic Groups
	// ============================================================
	group := NewGroupHandler()

	// Group read — require auth
	groupRead := api.Group("/groups")
	groupRead.Use(middleware.AuthRequired())
	{
		groupRead.GET("", group.ListGroups)
		groupRead.GET("/comic-map", group.GetComicMap)
		groupRead.GET("/:id", group.GetGroup)
		groupRead.GET("/:id/tags", group.GetGroupTags)
		groupRead.GET("/:id/categories", group.GetGroupCategories)
	}

	groupWrite := api.Group("/groups")
	groupWrite.Use(middleware.AdminRequired())
	{
		groupWrite.POST("", group.CreateGroup)
		groupWrite.PUT("/:id", group.UpdateGroup)
		groupWrite.DELETE("/:id", group.DeleteGroup)
		groupWrite.POST("/:id/comics", group.AddComics)
		groupWrite.DELETE("/:id/comics/:comicId", group.RemoveComic)
		groupWrite.POST("/:id/series", group.AddSeries)
		groupWrite.DELETE("/:id/series/:seriesId", group.RemoveSeries)
		groupWrite.PUT("/:id/series/reorder", group.ReorderSeries)
		groupWrite.PUT("/:id/reorder", group.ReorderComics)
		groupWrite.PUT("/:id/metadata", group.UpdateMetadata)
		groupWrite.POST("/:id/inherit-metadata", group.InheritMetadata)
		groupWrite.POST("/:id/preview-inherit", group.PreviewInherit)
		groupWrite.POST("/:id/inherit-to-volumes", group.InheritToVolumes)
		groupWrite.PUT("/:id/tags", group.SetGroupTags)
		groupWrite.POST("/:id/sync-tags", group.SyncGroupTags)
		groupWrite.POST("/:id/override-tags", group.OverrideGroupTags)
		groupWrite.PUT("/:id/categories", group.SetGroupCategories)
		groupWrite.POST("/:id/sync-categories", group.SyncGroupCategories)
		groupWrite.POST("/:id/scrape-metadata", middleware.ScraperRequired(), group.ScrapeMetadata)
		groupWrite.POST("/:id/apply-metadata", middleware.ScraperRequired(), group.ApplyScrapedMetadata)
		groupWrite.POST("/auto-group-by-dir", group.AutoGroupByDirectory)
		groupWrite.POST("/auto-detect", group.AutoDetect)
		groupWrite.POST("/batch-create", group.BatchCreate)
		groupWrite.POST("/batch-delete", group.BatchDelete)
		groupWrite.POST("/batch-scrape", middleware.ScraperRequired(), group.BatchScrape)
		groupWrite.POST("/merge", group.MergeGroups)
		groupWrite.POST("/export", group.ExportGroups)
		groupWrite.POST("/detect-dirty", group.DetectDirty)
		groupWrite.POST("/cleanup", group.Cleanup)
		groupWrite.POST("/fix-name", group.FixName)
	}

	// ============================================================
	// Error Logs — requires admin
	// ============================================================
	logH := NewLogHandler()
	logGroup := api.Group("/logs")
	logGroup.Use(middleware.AdminRequired())
	{
		logGroup.GET("", logH.GetErrorLogs)
		logGroup.GET("/stats", logH.GetErrorLogStats)
		logGroup.GET("/export", logH.ExportErrorLogs)
		logGroup.DELETE("", logH.ClearErrorLogs)
	}

	// ============================================================
	// Metadata Sync — requires admin
	// ============================================================
	syncH := NewSyncHandler()
	syncGroup := api.Group("/sync")
	syncGroup.Use(middleware.AdminRequired())
	{
		syncGroup.GET("/status", syncH.Status)
		syncGroup.GET("/history", syncH.History)
		syncGroup.GET("/diff/:id", syncH.Diff)
		syncGroup.POST("/push", syncH.Push)
		syncGroup.POST("/revert", syncH.Revert)
	}
}
