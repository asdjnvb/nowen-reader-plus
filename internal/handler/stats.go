package handler

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// StatsHandler handles reading statistics API endpoints.
type StatsHandler struct{}

type readingActivityRequest struct {
	ClientSessionID string   `json:"clientSessionId"`
	Page            int      `json:"page"`
	TotalPages      int      `json:"totalPages"`
	PositionRatio   *float64 `json:"positionRatio,omitempty"`
	ActiveSeconds   int      `json:"activeSeconds"`
	Sequence        int      `json:"sequence"`
	Finalize        bool     `json:"finalize"`
	TrackProgress   *bool    `json:"trackProgress"`
}

// NewStatsHandler creates a new StatsHandler.
func NewStatsHandler() *StatsHandler {
	return &StatsHandler{}
}

// POST /api/reading/:id/activity — 幂等记录阅读进度与会话心跳。
func (h *StatsHandler) RecordActivity(c *gin.Context) {
	comicID := c.Param("id")
	var body readingActivityRequest
	if err := c.ShouldBindJSON(&body); err != nil || body.ClientSessionID == "" || len(body.ClientSessionID) > 128 || body.Sequence <= 0 || body.ActiveSeconds < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid reading activity"})
		return
	}
	if err := checkComicAccess(c, comicID); err != nil {
		return
	}
	trackProgress := true
	if body.TrackProgress != nil {
		trackProgress = *body.TrackProgress
	}
	if err := store.RecordReadingActivityWithPosition(
		comicID, getUserID(c), body.ClientSessionID, body.Page, body.TotalPages,
		body.PositionRatio, body.ActiveSeconds, body.Sequence, body.Finalize, trackProgress,
	); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to record reading activity"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// GET /api/stats — Get reading statistics
func (h *StatsHandler) GetStats(c *gin.Context) {
	uid := getUserID(c)
	stats, err := store.GetReadingStats(uid)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to get stats"})
		return
	}
	c.JSON(http.StatusOK, stats)
}

// GET /api/stats/yearly?year=2024 — 年度阅读报告
func (h *StatsHandler) GetYearlyReport(c *gin.Context) {
	yearStr := c.DefaultQuery("year", strconv.Itoa(time.Now().Year()))
	year, err := strconv.Atoi(yearStr)
	if err != nil || year < 2000 || year > 2100 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid year"})
		return
	}

	report, err := store.GetYearlyReadingReport(year, getUserID(c))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to get yearly report"})
		return
	}
	c.JSON(http.StatusOK, report)
}

// POST /api/stats/session — Start reading session
func (h *StatsHandler) StartSession(c *gin.Context) {
	var body struct {
		ComicID   string `json:"comicId"`
		StartPage int    `json:"startPage"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}
	if body.ComicID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "comicId required"})
		return
	}

	if err := checkComicAccess(c, body.ComicID); err != nil {
		return
	}

	sessionID, err := store.StartReadingSession(body.ComicID, body.StartPage, getUserID(c))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to start session"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"sessionId": sessionID})
}

// PUT /api/stats/session — End reading session
func (h *StatsHandler) EndSession(c *gin.Context) {
	var body struct {
		SessionID int `json:"sessionId"`
		EndPage   int `json:"endPage"`
		Duration  int `json:"duration"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}
	if body.SessionID == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "sessionId and duration required"})
		return
	}

	// 校验会话关联漫画的书库权限
	if comicID, err := store.GetReadingSessionComicID(body.SessionID); err == nil {
		if err := checkComicAccess(c, comicID); err != nil {
			return
		}
	}

	if err := store.EndReadingSession(body.SessionID, body.EndPage, body.Duration, getUserID(c)); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to end session"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// onlineHistoryAccessible 判断虚拟书 ID 背后的书源实例当前是否可用。
//
// 书源可能被禁用或从实例表里移除，此时该虚拟书无法打开；历史记录里应当优先
// 选择仍然可用的副本，否则卡片既打不开、又容易让用户误以为删除失败。
func onlineHistoryAccessible(id string) bool {
	instanceID, _, ok := source.ParseVirtualID(id)
	if !ok {
		return false
	}
	_, _, err := source.DefaultManager.Resolve(instanceID)
	return err == nil
}

// dedupeOnlineHistory 按「标题 + 类型」去重，保留最近阅读的一条。
//
// 同名书优先保留「书源可用」的副本，其次保留已加入在线书库的那条。
func dedupeOnlineHistory(items []store.OnlineReadingHistoryItem, limit int) []store.OnlineReadingHistoryItem {
	if len(items) < 2 && (limit <= 0 || len(items) <= limit) {
		return items
	}
	kept := make([]store.OnlineReadingHistoryItem, 0, len(items))
	index := make(map[string]int, len(items))
	accessible := make(map[string]bool, len(items))
	check := func(id string) bool {
		if v, ok := accessible[id]; ok {
			return v
		}
		v := onlineHistoryAccessible(id)
		accessible[id] = v
		return v
	}
	for _, item := range items {
		key := strings.ToLower(strings.TrimSpace(item.Title)) + "|" + item.Type
		if key == "|" {
			kept = append(kept, item)
			continue
		}
		pos, seen := index[key]
		if !seen {
			index[key] = len(kept)
			kept = append(kept, item)
			continue
		}
		rep := kept[pos]
		candOK, repOK := check(item.ID), check(rep.ID)
		switch {
		case candOK && !repOK:
			kept[pos] = item
		case candOK == repOK && item.InLibrary && !rep.InLibrary:
			kept[pos] = item
		}
	}
	if limit > 0 && len(kept) > limit {
		kept = kept[:limit]
	}
	return kept
}

// GET /api/stats/enhanced — 增强版阅读统计
func (h *StatsHandler) GetEnhancedStats(c *gin.Context) {
	stats, err := store.GetEnhancedReadingStats(getUserID(c))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, stats)
}

// GET /api/reading/online-history — 在线书库阅读历史
//
// 在线书（书源虚拟书）不在 /api/comics 的默认书架里，阅读历史页需要单独取一次。
func (h *StatsHandler) GetOnlineReadingHistory(c *gin.Context) {
	limit := 200
	if raw := c.Query("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}
	// 先取全部换源副本，再按「书源是否可用」挑代表，避免同一本书挑到已禁用书源。
	copies, err := store.ListOnlineReadingHistoryCopies(getUserID(c), 500)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to load online reading history"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": dedupeOnlineHistory(copies, limit)})
}

// DELETE /api/reading/history?id=xxx — 从阅读记录中移除一本书（保留阅读进度）
//
// 只清「最近阅读时间」，书本身与阅读进度都不动；删除后重新阅读会再次出现在记录里。
func (h *StatsHandler) DeleteReadingHistory(c *gin.Context) {
	comicID := strings.TrimSpace(c.Query("id"))
	if comicID == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "id required"})
		return
	}
	if source.IsVirtualID(comicID) {
		// 删除阅读记录只清本地进度，不会访问上游站点，所以不校验书源实例是否可用：
		// 否则某本书源被禁用后，它在历史里留下的记录会永远删不掉。
		if _, _, ok := source.ParseVirtualID(comicID); !ok {
			c.JSON(http.StatusBadRequest, gin.H{"error": "invalid id"})
			return
		}
	} else if err := checkComicAccess(c, comicID); err != nil {
		return
	}
	if err := store.ClearReadingHistoryEntry(getUserID(c), comicID); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			c.JSON(http.StatusNotFound, gin.H{"error": "Record not found"})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to delete reading history"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// GET /api/stats/files — 文件统计
func (h *StatsHandler) GetFileStats(c *gin.Context) {
	stats, err := store.GetFileStats()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to get file stats"})
		return
	}
	c.JSON(http.StatusOK, stats)
}

// GET /api/stats/folder-tree — 文件夹树形统计
func (h *StatsHandler) GetFolderTreeStats(c *gin.Context) {
	tree, err := store.GetFolderTreeStats()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to get folder tree stats"})
		return
	}
	c.JSON(http.StatusOK, tree)
}
