package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

func registerSeriesRoutes(api *gin.RouterGroup) {
	handler := NewSeriesHandler()
	series := api.Group("/series")
	series.Use(middleware.AuthRequired())
	{
		series.GET("", handler.List)
		series.GET("/preview", handler.Preview)
		series.POST("/rebuild", handler.Rebuild)
		series.GET("/:id", handler.Get)
		series.PUT("/:id", handler.Update)
		series.PUT("/:id/metadata", handler.UpdateMetadata)
		series.PUT("/:id/tags", handler.SetTags)
		series.PUT("/:id/categories", handler.SetCategories)
		series.PUT("/:id/structure", handler.UpdateStructure)
		series.PUT("/:id/favorite", handler.ToggleFavorite)
		// 系列封面修改（复用单本封面方案，写入系列专用缓存）
		series.POST("/:id/cover", NewImageHandler().UpdateSeriesCover)
		// 整个系列转移书库（二期）：系列记录 + 全部卷同一事务迁移，seriesId 不变
		series.POST("/:id/move-to-library", handler.MoveToLibrary)
		series.POST("/:id/re-detect", handler.Redetect)
		series.POST("/:id/scrape-metadata", middleware.AdminRequired(), middleware.ScraperRequired(), handler.ScrapeMetadata)
		series.POST("/:id/apply-metadata", middleware.AdminRequired(), middleware.ScraperRequired(), handler.ApplyScrapedMetadata)
		series.DELETE("/:id", handler.Delete)
	}
}
