package store

import (
	"database/sql"
	"strings"
)

// OnlineReadingHistoryItem 描述一本在线书（书源虚拟书）的阅读历史。
//
// 在线书虽然会在 "Comic" 表里留下影子行，但它们的 contentType 是 online，
// 默认书架查询会把它们排除掉（在线书库是单独的一个书架）。所以阅读历史页
// 需要单独查一次，才能把「没加入书库、直接在线阅读」的书也算进去。
type OnlineReadingHistoryItem struct {
	ID               string  `json:"id"`
	Title            string  `json:"title"`
	Author           string  `json:"author"`
	Type             string  `json:"type"`
	CoverURL         string  `json:"coverUrl"`
	CoverAspectRatio float64 `json:"coverAspectRatio"`
	PageCount        int     `json:"pageCount"`
	LastReadPage     int     `json:"lastReadPage"`
	LastReadAt       *string `json:"lastReadAt"`
	TotalReadTime    int     `json:"totalReadTime"`
	ReadingStatus    string  `json:"readingStatus"`
	SourceName       string  `json:"sourceName"`
	InLibrary        bool    `json:"inLibrary"`
}

// ListOnlineReadingHistory 返回当前用户读过（lastReadAt 非空）的在线书。
//
// 同一本书在换源后会产生多个虚拟 ID，历史里会出现多条同名记录，所以这里按
// 「标题 + 类型」去重，保留最近阅读的那一条；如果某条同名记录已加入在线书库，
// 则优先保留已入库的那条，方便用户从历史直接进入书库中的版本。
func ListOnlineReadingHistory(userID string, limit int) ([]OnlineReadingHistoryItem, error) {
	items, err := queryOnlineReadingHistory(userID, limit)
	if err != nil {
		return nil, err
	}
	return dedupeOnlineReadingHistory(items), nil
}

// ListOnlineReadingHistoryCopies 返回当前用户读过的全部在线书影子行（不去重）。
//
// 换源会为同一本书留下多个虚拟 ID，上层需要看到全部副本，才能挑出一个「书源
// 实例仍然可用」的代表，避免历史卡片指向已禁用的书源而无法打开。
func ListOnlineReadingHistoryCopies(userID string, limit int) ([]OnlineReadingHistoryItem, error) {
	return queryOnlineReadingHistory(userID, limit)
}

func queryOnlineReadingHistory(userID string, limit int) ([]OnlineReadingHistoryItem, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	if limit <= 0 || limit > 500 {
		limit = 500
	}
	rows, err := db.Query(`
		SELECT c."id",
		       COALESCE(NULLIF(TRIM(c."title"), ''), NULLIF(TRIM(c."filename"), ''), ''),
		       COALESCE(c."author", ''),
		       COALESCE(NULLIF(c."type", ''), 'novel'),
		       COALESCE(c."coverImageUrl", ''),
		       COALESCE(c."coverAspectRatio", 0),
		       COALESCE(c."pageCount", 0),
		       COALESCE(ucs."lastReadPage", c."lastReadPage", 0),
		       CAST(COALESCE(ucs."lastReadAt", c."lastReadAt") AS TEXT),
		       COALESCE(ucs."totalReadTime", c."totalReadTime", 0),
		       COALESCE(NULLIF(ucs."readingStatus", ''), NULLIF(c."readingStatus", ''), ''),
		       COALESCE(c."metadataSource", ''),
		       COALESCE(c."inLibrary", 0)
		FROM "Comic" c
		LEFT JOIN "UserComicState" ucs
		       ON ucs."comicId" = c."id" AND ucs."userId" = ?
		WHERE c."contentType" = 'online'
		  AND COALESCE(ucs."lastReadAt", c."lastReadAt") IS NOT NULL
		ORDER BY COALESCE(ucs."lastReadAt", c."lastReadAt") DESC
		LIMIT ?
	`, userID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	items := make([]OnlineReadingHistoryItem, 0, limit)
	for rows.Next() {
		var (
			item         OnlineReadingHistoryItem
			coverImage   string
			lastReadAtST sql.NullString
			inLibrary    int
		)
		if err := rows.Scan(
			&item.ID, &item.Title, &item.Author, &item.Type,
			&coverImage, &item.CoverAspectRatio, &item.PageCount,
			&item.LastReadPage, &lastReadAtST, &item.TotalReadTime,
			&item.ReadingStatus, &item.SourceName, &inLibrary,
		); err != nil {
			return nil, err
		}
		item.InLibrary = inLibrary != 0
		item.LastReadAt = formatNullableSQLiteTime(lastReadAtST)
		item.CoverURL = BuildOnlineCoverURL(item.ID, coverImage)
		items = append(items, item)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return items, nil
}

// dedupeOnlineReadingHistory 按标题去重，保留最近阅读的记录。
func dedupeOnlineReadingHistory(items []OnlineReadingHistoryItem) []OnlineReadingHistoryItem {
	if len(items) < 2 {
		return items
	}
	kept := make([]OnlineReadingHistoryItem, 0, len(items))
	index := make(map[string]int, len(items))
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
		// 同名书优先保留已加入在线书库的那条（位置保持在最近阅读处）。
		if item.InLibrary && !kept[pos].InLibrary {
			kept[pos] = item
		}
	}
	return kept
}
