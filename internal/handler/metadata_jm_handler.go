package handler

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/service"
)

// GET /api/metadata/jm/image?id=<albumID>
// 由后端代取禁漫封面：图床域名变动频繁且校验来源，前端不直连，统一走这里。
// 参数只有本子 ID，图床域名由后端内置列表决定，因此不存在被当成任意 URL 代理的风险。
func (h *MetadataHandler) JMImage(c *gin.Context) {
	if !config.IsAdultSourcesEnabled() {
		c.JSON(http.StatusForbidden, gin.H{"error": "成人向刮削源未启用"})
		return
	}

	albumID := strings.TrimSpace(c.Query("id"))
	if albumID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "缺少本子 ID"})
		return
	}
	// 只接受车号（纯数字或 JM 前缀），其余一律拒绝，避免无意义的外发请求。
	trimmed := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(albumID, "JM"), "jm"))
	if trimmed == "" || strings.Trim(trimmed, "0123456789") != "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "本子 ID 不合法"})
		return
	}

	data, contentType, err := service.JMFetchImage(albumID)
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": "图片获取失败"})
		return
	}

	c.Header("Cache-Control", "private, max-age=86400")
	c.Data(http.StatusOK, contentType, data)
}
