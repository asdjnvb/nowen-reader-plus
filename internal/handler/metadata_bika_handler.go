package handler

import (
	"net/http"
	"net/url"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/service"
)

// GET /api/metadata/bika/image?fs=<fileServer>&p=<path>
// 由后端代取哔咔封面：哔咔图片域名在国内常被拦，且需要登录态，
// 前端不直连，统一走这里。
func (h *MetadataHandler) BikaImage(c *gin.Context) {
	if !config.IsAdultSourcesEnabled() {
		c.JSON(http.StatusForbidden, gin.H{"error": "成人向刮削源未启用"})
		return
	}

	fileServer := strings.TrimSpace(c.Query("fs"))
	path := strings.TrimSpace(c.Query("p"))
	if fileServer == "" || path == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "缺少图片参数"})
		return
	}
	if !bikaImageHostAllowed(fileServer) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "不允许的图片域名"})
		return
	}

	data, contentType, err := service.BikaFetchImage(fileServer, path)
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": "图片获取失败"})
		return
	}

	c.Header("Cache-Control", "private, max-age=86400")
	c.Data(http.StatusOK, contentType, data)
}

// bikaImageHostAllowed 只放行哔咔相关域名，避免该接口被当成任意 URL 代理（SSRF）。
func bikaImageHostAllowed(fileServer string) bool {
	parsed, err := url.Parse(fileServer)
	if err != nil || parsed.Hostname() == "" {
		return false
	}
	if parsed.Scheme != "https" && parsed.Scheme != "http" {
		return false
	}

	host := strings.ToLower(parsed.Hostname())
	allowed := []string{"picacomic.com", "go2778.com"}
	if override := config.GetBikaAPIOverride(); override != "" {
		if u, err := url.Parse(override); err == nil && u.Hostname() != "" {
			allowed = append(allowed, strings.ToLower(u.Hostname()))
		}
	}
	for _, suffix := range allowed {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}
