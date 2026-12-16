package handler

import (
	"fmt"
	"mime"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/source"
)

// ExportComic 导出单本书的源文件。
//
// GET /api/comics/:id/export?format=auto|cbz|epub|txt|original
//
// 漫画默认给 CBZ（图片目录现场打包，zip/cbz 直传）；书籍默认给 EPUB
// （epub 直传，txt 现场按章节生成）。导出遵循书库的 canDownload 权限。
func (h *ComicHandler) ExportComic(c *gin.Context) {
	id := c.Param("id")
	if source.IsVirtualID(id) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "在线书籍没有本地文件，无法导出"})
		return
	}
	if err := checkComicAccess(c, id); err != nil {
		return
	}
	if err := checkComicDownloadAccess(c, id); err != nil {
		return
	}

	plan, err := service.BuildComicExport(id, c.Query("format"))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if plan.Temp {
		defer plan.Cleanup()
	}
	writeExportPlan(c, plan)
}

// writeExportPlan 把一个已构建好的导出计划以附件形式写回响应。
func writeExportPlan(c *gin.Context, plan *service.ExportPlan) {
	contentType := mime.TypeByExtension(strings.ToLower(filepath.Ext(plan.Name)))
	switch plan.Kind {
	case service.ExportCBZ:
		contentType = "application/vnd.comicbook+zip"
	case service.ExportEPUB:
		contentType = "application/epub+zip"
	case service.ExportTXT:
		contentType = "text/plain; charset=utf-8"
	}
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	c.Header("Content-Type", contentType)
	c.Header("Content-Disposition", exportAttachmentDisposition(plan.Name))
	c.Header("Cache-Control", "private, no-store")
	c.File(plan.Path)
}

// exportAttachmentDisposition 同时给 ASCII 回退名和 RFC 5987 的 UTF-8 名，
// 避免中文标题在部分客户端里变成乱码或被截断。
func exportAttachmentDisposition(name string) string {
	ext := strings.ToLower(filepath.Ext(name))
	fallback := "download" + ext
	asciiOnly := true
	for _, r := range name {
		if r > 127 || r == '"' || r == '\\' {
			asciiOnly = false
			break
		}
	}
	if asciiOnly {
		fallback = name
	}
	return fmt.Sprintf(`attachment; filename="%s"; filename*=UTF-8''%s`, fallback, url.PathEscape(name))
}
