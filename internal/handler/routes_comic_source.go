package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

// registerComicSourceRoutes 注册内置漫画源（哔咔/禁漫）的下载专用接口。
// 这些接口与 /api/sources（在线书源/Legado）完全独立，不共享搜索与实例。
func registerComicSourceRoutes(api *gin.RouterGroup) {
	handler := NewComicSourceHandler()
	group := api.Group("/comic-sources")
	group.Use(middleware.AuthRequired())
	{
		group.GET("/search", handler.Search)
		group.GET("/detail", handler.Detail)
		group.GET("/image", handler.Image)
		group.POST("/download", handler.Download)
		group.GET("/jobs", handler.Jobs)
		group.GET("/jobs/:id", handler.Job)
		group.POST("/jobs/:id/cancel", handler.CancelJob)
		group.POST("/jobs/:id/retry", handler.RetryJob)
		group.DELETE("/jobs/:id", handler.DeleteJob)
	}
}
