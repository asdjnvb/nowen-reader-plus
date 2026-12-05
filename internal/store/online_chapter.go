package store

import (
	"crypto/sha1"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// Online chapter bodies are kept on disk (one JSON file per chapter) while
// SQLite holds a small index. This keeps the main database small even for a
// 1000-chapter novel and lets the reader open cached chapters with no network.

type OnlineChapterPayload struct {
	Title     string   `json:"title,omitempty"`
	Text      string   `json:"text,omitempty"`
	Images    []string `json:"images,omitempty"`
	MediaType string   `json:"mediaType,omitempty"`
	CachedAt  string   `json:"cachedAt,omitempty"`
}

type OnlineChapterRecord struct {
	Index    int    `json:"index"`
	Title    string `json:"title"`
	MimeType string `json:"mimeType"`
	Size     int64  `json:"size"`
	CachedAt string `json:"cachedAt"`
	Cached   bool   `json:"cached"`
}

type OnlineCacheJob struct {
	ComicID   string `json:"comicId"`
	Kind      string `json:"kind"`
	Status    string `json:"status"`
	Total     int    `json:"total"`
	Done      int    `json:"done"`
	Failed    int    `json:"failed"`
	Message   string `json:"message,omitempty"`
	StartedAt string `json:"startedAt,omitempty"`
	UpdatedAt string `json:"updatedAt,omitempty"`
}

func onlineChapterDir() string {
	return filepath.Join(config.DataDir(), "online-chapters")
}

func onlineChapterStem(comicID string) string {
	sum := sha1.Sum([]byte(comicID))
	return hex.EncodeToString(sum[:])
}

func onlineChapterPath(comicID string, index int) string {
	return filepath.Join(onlineChapterDir(), onlineChapterStem(comicID), fmt.Sprintf("%06d.json", index))
}

// SaveOnlineChapter writes the chapter body to disk and records it in the
// index. A temporary file + rename keeps a partially written chapter from ever
// being served as a cache hit.
func SaveOnlineChapter(comicID string, index int, payload OnlineChapterPayload) error {
	if db == nil {
		return errStoreClosed
	}
	if comicID == "" || index < 0 {
		return os.ErrInvalid
	}
	payload.CachedAt = time.Now().Format(time.RFC3339)
	data, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	path := onlineChapterPath(comicID, index)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	_, err = writerDB().Exec(`
		INSERT INTO "OnlineChapterCache" ("comicId", "chapterIndex", "title", "mimeType", "size", "cachedAt")
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT("comicId", "chapterIndex") DO UPDATE SET
			"title" = excluded."title", "mimeType" = excluded."mimeType",
			"size" = excluded."size", "cachedAt" = excluded."cachedAt"
	`, comicID, index, payload.Title, payload.MediaType, len(data), payload.CachedAt)
	return err
}

// LoadOnlineChapter returns a cached chapter body. The disk file is the source
// of truth: a stale DB row without a file is treated as a miss.
func LoadOnlineChapter(comicID string, index int) (*OnlineChapterPayload, bool) {
	if db == nil {
		return nil, false
	}
	if comicID == "" || index < 0 {
		return nil, false
	}
	data, err := os.ReadFile(onlineChapterPath(comicID, index))
	if err != nil || len(data) == 0 {
		return nil, false
	}
	var payload OnlineChapterPayload
	if json.Unmarshal(data, &payload) != nil {
		return nil, false
	}
	return &payload, true
}

// CachedChapterIndexes returns the set of chapter indexes available offline.
func CachedChapterIndexes(comicID string) (map[int]bool, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	result := make(map[int]bool)
	if comicID == "" {
		return result, nil
	}
	rows, err := db.Query(`SELECT "chapterIndex" FROM "OnlineChapterCache" WHERE "comicId" = ?`, comicID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var index int
		if err := rows.Scan(&index); err != nil {
			return nil, err
		}
		// Keep only rows that still have a file on disk.
		if _, statErr := os.Stat(onlineChapterPath(comicID, index)); statErr == nil {
			result[index] = true
		}
	}
	return result, rows.Err()
}

// CachedChapterCount is the number of fully cached chapters.
func CachedChapterCount(comicID string) int {
	if db == nil {
		return 0
	}
	if comicID == "" {
		return 0
	}
	count := 0
	err := db.QueryRow(`SELECT COUNT(*) FROM "OnlineChapterCache" WHERE "comicId" = ?`, comicID).Scan(&count)
	if err != nil {
		return 0
	}
	return count
}

// DeleteOnlineChapter removes one cached chapter (used by the reader's
// "reload" action so a bad chapter can be fetched again).
func DeleteOnlineChapter(comicID string, index int) error {
	if db == nil {
		return errStoreClosed
	}
	_ = os.Remove(onlineChapterPath(comicID, index))
	_, err := writerDB().Exec(`DELETE FROM "OnlineChapterCache" WHERE "comicId" = ? AND "chapterIndex" = ?`, comicID, index)
	return err
}

// ClearOnlineChapters drops the whole chapter cache for a book.
func ClearOnlineChapters(comicID string) error {
	if db == nil {
		return errStoreClosed
	}
	if comicID == "" {
		return os.ErrInvalid
	}
	if err := os.RemoveAll(filepath.Join(onlineChapterDir(), onlineChapterStem(comicID))); err != nil {
		return err
	}
	_, err := writerDB().Exec(`DELETE FROM "OnlineChapterCache" WHERE "comicId" = ?`, comicID)
	return err
}

// SaveCacheJob stores the progress of an in-flight or finished cache job.
func SaveCacheJob(job OnlineCacheJob) error {
	if db == nil {
		return errStoreClosed
	}
	if job.ComicID == "" {
		return os.ErrInvalid
	}
	if job.UpdatedAt == "" {
		job.UpdatedAt = time.Now().Format(time.RFC3339)
	}
	_, err := writerDB().Exec(`
		INSERT INTO "OnlineCacheJob" ("comicId", "kind", "status", "total", "done", "failed", "message", "startedAt", "updatedAt")
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT("comicId") DO UPDATE SET
			"kind" = excluded."kind", "status" = excluded."status",
			"total" = excluded."total", "done" = excluded."done",
			"failed" = excluded."failed", "message" = excluded."message",
			"startedAt" = excluded."startedAt", "updatedAt" = excluded."updatedAt"
	`, job.ComicID, job.Kind, job.Status, job.Total, job.Done, job.Failed, job.Message, job.StartedAt, job.UpdatedAt)
	return err
}

// LoadCacheJob reads the persisted progress for a book.
func LoadCacheJob(comicID string) (*OnlineCacheJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	if comicID == "" {
		return nil, nil
	}
	var job OnlineCacheJob
	var message, startedAt, updatedAt sql.NullString
	err := db.QueryRow(`
		SELECT "comicId", "kind", "status", "total", "done", "failed", "message", "startedAt", "updatedAt"
		FROM "OnlineCacheJob" WHERE "comicId" = ?
	`, comicID).Scan(&job.ComicID, &job.Kind, &job.Status, &job.Total, &job.Done, &job.Failed,
		&message, &startedAt, &updatedAt)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	job.Message = message.String
	job.StartedAt = startedAt.String
	job.UpdatedAt = updatedAt.String
	return &job, nil
}

// ClearCacheJob removes a finished job record.
func ClearCacheJob(comicID string) error {
	if db == nil {
		return errStoreClosed
	}
	_, err := writerDB().Exec(`DELETE FROM "OnlineCacheJob" WHERE "comicId" = ?`, comicID)
	return err
}
