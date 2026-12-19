package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

func registerSourceRoutes(api *gin.RouterGroup) {
	handler := NewSourceHandler()

	// Online reading — every authenticated user can search and read from
	// sources, but adult instances are still gated by site settings.
	read := api.Group("/sources")
	read.Use(middleware.AuthRequired())
	{
		read.GET("", handler.List)
		read.GET("/providers", handler.ListProviders)
		read.GET("/groups", handler.SourceGroups)
		read.GET("/search", handler.SearchAll)
		read.GET("/search/stream", handler.SearchStream)
		read.GET("/books/:id", handler.OnlineBook)
		read.GET("/alternatives/:id", handler.Alternatives)
		read.GET("/alternatives/:id/chapters", handler.AlternativeChapters)
		read.POST("/alternatives/reset-catalog", handler.ResetAltCatalog)
		read.GET("/chapters/cache/:id", handler.ChapterCacheStatus)
		read.POST("/chapters/cache/:id", handler.StartChapterCache)
		read.DELETE("/chapters/cache/:id", handler.CancelChapterCache)
		read.DELETE("/chapters/cache/:id/all", handler.ClearChapterCache)
		// 在线书 → 本地书库（合并 TXT / EPUB 后写入书库目录再扫描入库）
		read.POST("/import/:id", handler.StartOnlineImport)
		read.GET("/import/:id", handler.OnlineImportStatus)
		read.DELETE("/import/:id", handler.CancelOnlineImport)
		read.GET("/instances/:id/search", handler.Search)
		read.GET("/instances/:id/explore", handler.ExploreCategories)
		read.GET("/instances/:id/explore/:index", handler.Explore)
		read.GET("/instances/:id/books/:ref", handler.Detail)
		read.GET("/instances/:id/books/:ref/manifest", handler.Manifest)
		read.GET("/instances/:id/books/:ref/content/:item", handler.Content)
		read.GET("/instances/:id/image", handler.Image)
		read.GET("/library/count", handler.OnlineLibraryCount)
		read.PUT("/library/:id", handler.SetOnlineLibrary)
	}

	// Source configuration is admin-only.
	admin := api.Group("/sources")
	admin.Use(middleware.AdminRequired())
	{
		admin.GET("/instances", handler.ListInstances)
		admin.POST("/instances", handler.CreateInstance)
		admin.PUT("/instances/:id", handler.UpdateInstance)
		admin.PUT("/instances/:id/group", handler.SetInstanceGroup)
		admin.PUT("/instances/:id/enabled", handler.SetInstanceEnabled)
		admin.DELETE("/instances/:id", handler.DeleteInstance)
		admin.POST("/import", handler.ImportSources)
		admin.POST("/import/file", handler.UploadSources)
		admin.GET("/export", handler.ExportSources)
		admin.POST("/instances/:id/verify", handler.VerifySource)
		admin.POST("/verify", handler.VerifySources)
		// Group maintenance: create, switch a whole bucket on/off, rename, delete.
		admin.POST("/groups", handler.CreateGroup)
		admin.PUT("/groups/:name/enabled", handler.SetGroupEnabled)
		// POST, not PUT: a static "rename" segment cannot share the PUT tree with
		// the ":name" wildcard above.
		admin.POST("/groups/rename", handler.RenameGroup)
		admin.DELETE("/groups/:name", handler.ClearGroup)
		// Per-source search health (consecutive failures, last error).
		admin.GET("/health", handler.SourceHealthList)
		admin.POST("/health/:id/reset", handler.ResetSourceHealth)
		admin.GET("/cache/stats", handler.CacheStats)
		admin.DELETE("/cache", handler.ClearCache)
	}
}
