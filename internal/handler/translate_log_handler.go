package handler

import (
	"strconv"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// GET /api/metadata/translate-logs — 批量翻译记录（支持 batchId/status/kind/failedOnly 筛选）。
func (h *MetadataHandler) TranslateLogs(c *gin.Context) {
	limit, _ := strconv.Atoi(c.Query("limit"))
	offset, _ := strconv.Atoi(c.Query("offset"))
	q := store.TranslateLogQuery{
		BatchID:    c.Query("batchId"),
		Status:     c.Query("status"),
		Kind:       c.Query("kind"),
		FailedOnly: c.Query("failedOnly") == "1" || c.Query("failedOnly") == "true",
		Limit:      limit,
		Offset:     offset,
	}
	logs, err := store.ListMetadataTranslateLogs(q)
	if err != nil {
		c.JSON(500, gin.H{"error": "加载翻译记录失败"})
		return
	}
	total, _ := store.CountMetadataTranslateLogs(q)
	// 统计条跟随批次/类型筛选，但各状态计数始终完整（不随 status 筛选归零）。
	stats, _ := store.GetMetadataTranslateLogStatsFiltered(q)
	c.JSON(200, gin.H{
		"logs":  logs,
		"total": total,
		"stats": stats,
	})
}

// DELETE /api/metadata/translate-logs — 清空翻译记录；传 batchId 只清指定批次。
func (h *MetadataHandler) ClearTranslateLogs(c *gin.Context) {
	if err := store.ClearMetadataTranslateLogs(c.Query("batchId")); err != nil {
		c.JSON(500, gin.H{"error": "清空翻译记录失败"})
		return
	}
	c.JSON(200, gin.H{"ok": true})
}
