package store

import (
	"strings"
	"time"
)

// The switch-source panel needs "latest chapter" for up to a dozen sources. That
// costs one table-of-contents request per source, so the answer is persisted:
// memory alone lost it on every restart and multi-device users paid for it twice.

// AltCatalogEntry is one source's table-of-contents summary for one work.
type AltCatalogEntry struct {
	InstanceID    string
	LatestChapter string
	ChapterCount  int
	CachedAt      string
}

// SaveAltCatalog upserts the chapter summaries learned for one work. Empty
// entries are skipped: "unknown" must not look like "no chapters".
func SaveAltCatalog(bookKey string, entries []AltCatalogEntry) error {
	bookKey = strings.TrimSpace(bookKey)
	if bookKey == "" || len(entries) == 0 {
		return nil
	}
	// 没有时间过期策略：摘要只在"删除书籍"或"切换书源"时被清掉。章节数变化
	// 会被下一次学习覆盖，所以留着旧值不会长期跑偏。
	stamp := time.Now().Format(time.RFC3339)
	for _, entry := range entries {
		if entry.InstanceID == "" || strings.TrimSpace(entry.LatestChapter) == "" {
			continue
		}
		if entry.CachedAt == "" {
			entry.CachedAt = stamp
		}
		if _, err := db.Exec(`
			INSERT INTO "OnlineAltCatalog" ("bookKey", "instanceId", "latestChapter", "chapterCount", "cachedAt")
			VALUES (?, ?, ?, ?, ?)
			ON CONFLICT("bookKey", "instanceId") DO UPDATE SET
				"latestChapter" = excluded."latestChapter",
				"chapterCount" = excluded."chapterCount",
				"cachedAt" = excluded."cachedAt"
		`, bookKey, entry.InstanceID, entry.LatestChapter, entry.ChapterCount, entry.CachedAt); err != nil {
			return err
		}
	}
	return nil
}

// LoadAltCatalog returns the summaries for one work, keyed by instance ID.
// ttl <= 0 means "no expiry": the row lives until the book is deleted or the
// user switches source.
func LoadAltCatalog(bookKey string, ttl time.Duration) map[string]AltCatalogEntry {
	result := map[string]AltCatalogEntry{}
	bookKey = strings.TrimSpace(bookKey)
	if bookKey == "" {
		return result
	}
	rows, err := db.Query(`
		SELECT "instanceId", "latestChapter", "chapterCount", "cachedAt"
		FROM "OnlineAltCatalog" WHERE "bookKey" = ?
	`, bookKey)
	if err != nil {
		return result
	}
	defer rows.Close()
	cutoff := time.Now().Add(-ttl)
	for rows.Next() {
		var entry AltCatalogEntry
		if err := rows.Scan(&entry.InstanceID, &entry.LatestChapter, &entry.ChapterCount, &entry.CachedAt); err != nil {
			continue
		}
		if ttl > 0 {
			stamp, parseErr := time.Parse(time.RFC3339, entry.CachedAt)
			if parseErr != nil || stamp.Before(cutoff) {
				continue
			}
		}
		result[entry.InstanceID] = entry
	}
	return result
}

// ClearAltCatalog drops what is known about one work, e.g. after "重新查找".
func ClearAltCatalog(bookKey string) error {
	bookKey = strings.TrimSpace(bookKey)
	if bookKey == "" {
		return nil
	}
	_, err := db.Exec(`DELETE FROM "OnlineAltCatalog" WHERE "bookKey" = ?`, bookKey)
	return err
}
