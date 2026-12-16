package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

// registerShareRoutes registers read-only public share routes plus the
// authenticated creation/management endpoints.
func registerShareRoutes(api *gin.RouterGroup) {
	share := NewShareHandler()

	// 公开只读：仅凭 token 读取该分享绑定的目标（单本作品或系列），无鉴权、无写操作。
	public := api.Group("/share")
	{
		public.GET("/:token", share.PublicInfo)
		public.GET("/:token/cover", share.PublicCover)
		public.GET("/:token/page/:pageIndex", share.PublicPageImage)
		public.GET("/:token/chapter/:chapterIndex", share.PublicChapter)
		public.GET("/:token/download", share.PublicDownload)
		public.GET("/:token/resource/*resourcePath", share.PublicResource)
		// 系列分享：按阅读单元序号只读读取某一卷。
		public.GET("/:token/item/:itemIndex", share.PublicSeriesItem)
		public.GET("/:token/item/:itemIndex/cover", share.PublicSeriesItemCover)
		public.GET("/:token/item/:itemIndex/page/:pageIndex", share.PublicSeriesItemPageImage)
		public.GET("/:token/item/:itemIndex/chapter/:chapterIndex", share.PublicSeriesItemChapter)
		public.GET("/:token/item/:itemIndex/download", share.PublicSeriesItemDownload)
		public.GET("/:token/item/:itemIndex/resource/*resourcePath", share.PublicSeriesItemResource)
	}

	// 详情页：登录且对作品有查看权限即可创建/查看/撤销分享。
	comicShare := api.Group("/comics/:id/share")
	comicShare.Use(middleware.AuthRequired())
	{
		comicShare.POST("", share.Create)
		comicShare.GET("", share.ListForComic)
		comicShare.DELETE("", share.DeleteForComic)
		comicShare.DELETE("/:shareId", share.DeleteForComic)
	}

	// 系列页：登录且对系列所在书库有查看权限即可创建/查看/撤销分享。
	seriesShare := api.Group("/series/:id/share")
	seriesShare.Use(middleware.AuthRequired())
	{
		seriesShare.POST("", share.CreateSeries)
		seriesShare.GET("", share.ListForSeries)
		seriesShare.DELETE("", share.DeleteForSeries)
		seriesShare.DELETE("/:shareId", share.DeleteForSeries)
	}

	// 设置页「分享管理」：管理员。
	admin := api.Group("/shares")
	admin.Use(middleware.AdminRequired())
	{
		admin.GET("", share.AdminList)
		admin.PUT("/:shareId", share.AdminUpdate)
		admin.DELETE("/:shareId", share.AdminDelete)
	}
}
