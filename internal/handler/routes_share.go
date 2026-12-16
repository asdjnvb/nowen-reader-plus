package handler

import (
	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
)

// registerShareRoutes registers read-only public share routes plus the
// authenticated creation/management endpoints.
func registerShareRoutes(api *gin.RouterGroup) {
	share := NewShareHandler()

	// 公开只读：仅凭 token 读取该分享绑定的那一本作品，无鉴权、无写操作。
	public := api.Group("/share")
	{
		public.GET("/:token", share.PublicInfo)
		public.GET("/:token/cover", share.PublicCover)
		public.GET("/:token/page/:pageIndex", share.PublicPageImage)
		public.GET("/:token/chapter/:chapterIndex", share.PublicChapter)
		public.GET("/:token/download", share.PublicDownload)
		public.GET("/:token/resource/*resourcePath", share.PublicResource)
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

	// 设置页「分享管理」：管理员。
	admin := api.Group("/shares")
	admin.Use(middleware.AdminRequired())
	{
		admin.GET("", share.AdminList)
		admin.PUT("/:shareId", share.AdminUpdate)
		admin.DELETE("/:shareId", share.AdminDelete)
	}
}
