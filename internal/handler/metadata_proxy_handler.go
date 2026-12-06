package handler

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
)

// POST /api/metadata/proxy-test
//
// 用给定代理（留空则用已保存的站点配置）访问一个轻量目标，验证刮削出口是否可用。
// 只做连通性探测：不写配置、不落库，可以放心用来试错。
//
// 请求体（都可省略）：
//
//	{ "proxy": "http://127.0.0.1:7890", "target": "https://www.gstatic.com/generate_204" }
func (h *MetadataHandler) ProxyTest(c *gin.Context) {
	var body struct {
		Proxy  string `json:"proxy"`
		Target string `json:"target"`
	}
	// 空 body 合法：直接测当前已保存的配置。
	_ = c.ShouldBindJSON(&body)

	result := service.TestMetadataProxy(strings.TrimSpace(body.Proxy), strings.TrimSpace(body.Target))
	c.JSON(http.StatusOK, result)
}
