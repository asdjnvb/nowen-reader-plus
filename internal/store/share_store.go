package store

import (
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"time"
)

// ComicShare 一条只读分享记录。
// ID 即放进分享链接里的 token，不可猜测；只暴露该漫画的只读读取能力。
type ComicShare struct {
	ID            string     `json:"id"`
	ComicID       string     `json:"comicId"`
	CreatedBy     string     `json:"createdBy"`
	CreatedByName string     `json:"createdByName,omitempty"`
	Enabled       bool       `json:"enabled"`
	AllowDownload bool       `json:"allowDownload"`
	ExpiresAt     *time.Time `json:"expiresAt"`
	ViewCount     int        `json:"viewCount"`
	LastViewedAt  *time.Time `json:"lastViewedAt"`
	CreatedAt     time.Time  `json:"createdAt"`

	// 联表补全字段（列表/管理用）
	ComicTitle     string `json:"comicTitle,omitempty"`
	ComicAuthor    string `json:"comicAuthor,omitempty"`
	ComicAvailable bool   `json:"comicAvailable"`
}

// ErrComicShareNotFound 表示分享 token 不存在。
var ErrComicShareNotFound = errors.New("share not found")

const shareTokenPrefix = "sh_"

// newShareToken 生成 32 字符的 URL 安全随机 token（24 字节熵）。
func newShareToken() (string, error) {
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return "", fmt.Errorf("generate share token: %w", err)
	}
	return shareTokenPrefix + base64.RawURLEncoding.EncodeToString(b), nil
}

func nullableTimeArg(t *time.Time) interface{} {
	if t == nil {
		return nil
	}
	return t.UTC()
}

func nullTimePtr(nt sql.NullTime) *time.Time {
	if !nt.Valid {
		return nil
	}
	t := nt.Time
	return &t
}

// CreateComicShare 为指定漫画创建一条分享链接。
// allowDownload 控制拿到链接的人能否下载原文件；expiresAt 为 nil 表示永久有效。
func CreateComicShare(comicID, createdBy string, allowDownload bool, expiresAt *time.Time) (*ComicShare, error) {
	if db == nil {
		return nil, errors.New("store: database is not initialized")
	}
	now := time.Now().UTC()
	share := &ComicShare{
		ComicID:        comicID,
		CreatedBy:      createdBy,
		Enabled:        true,
		AllowDownload:  allowDownload,
		ExpiresAt:      expiresAt,
		CreatedAt:      now,
		ComicAvailable: true,
	}
	var lastErr error
	for attempt := 0; attempt < 3; attempt++ {
		token, err := newShareToken()
		if err != nil {
			return nil, err
		}
		share.ID = token
		_, err = writerDB().Exec(
			`INSERT INTO "ComicShare" ("id","comicId","createdBy","enabled","allowDownload","expiresAt","viewCount","createdAt")
			 VALUES (?,?,?,?,?,?,0,?)`,
			share.ID, share.ComicID, share.CreatedBy, share.Enabled, share.AllowDownload, nullableTimeArg(share.ExpiresAt), now,
		)
		if err == nil {
			return share, nil
		}
		lastErr = err
		// 极小概率 token 撞车：换一个重试；其他错误直接返回。
		if !strings.Contains(strings.ToLower(err.Error()), "unique") && !strings.Contains(strings.ToLower(err.Error()), "constraint") {
			break
		}
	}
	return nil, fmt.Errorf("create comic share: %w", lastErr)
}

// GetComicShare 按 token 读取分享记录（不含联表信息）。
// 不存在返回 (nil, nil)。
func GetComicShare(id string) (*ComicShare, error) {
	if db == nil {
		return nil, nil
	}
	id = strings.TrimSpace(id)
	if id == "" {
		return nil, nil
	}
	var s ComicShare
	var expiresAt, lastViewedAt sql.NullTime
	var enabled, allowDownload int
	err := db.QueryRow(
		`SELECT "id","comicId","createdBy","enabled","allowDownload","expiresAt","viewCount","lastViewedAt","createdAt"
		 FROM "ComicShare" WHERE "id" = ?`, id,
	).Scan(&s.ID, &s.ComicID, &s.CreatedBy, &enabled, &allowDownload, &expiresAt, &s.ViewCount, &lastViewedAt, &s.CreatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, err
	}
	s.Enabled = enabled != 0
	s.AllowDownload = allowDownload != 0
	s.ExpiresAt = nullTimePtr(expiresAt)
	s.LastViewedAt = nullTimePtr(lastViewedAt)
	return &s, nil
}

const comicShareSelect = `SELECT s."id", s."comicId", s."createdBy", s."enabled", s."allowDownload", s."expiresAt",
	s."viewCount", s."lastViewedAt", s."createdAt",
	COALESCE(c."title", ''), COALESCE(c."author", ''), CASE WHEN c."id" IS NULL THEN 0 ELSE 1 END,
	COALESCE(u."username", '')
	FROM "ComicShare" s
	LEFT JOIN "Comic" c ON c."id" = s."comicId"
	LEFT JOIN "User" u ON u."id" = s."createdBy"`

func scanComicShareRows(rows *sql.Rows) ([]ComicShare, error) {
	defer rows.Close()
	out := make([]ComicShare, 0)
	for rows.Next() {
		var s ComicShare
		var enabled, allowDownload, available int
		var expiresAt, lastViewedAt sql.NullTime
		if err := rows.Scan(
			&s.ID, &s.ComicID, &s.CreatedBy, &enabled, &allowDownload, &expiresAt,
			&s.ViewCount, &lastViewedAt, &s.CreatedAt,
			&s.ComicTitle, &s.ComicAuthor, &available, &s.CreatedByName,
		); err != nil {
			return nil, err
		}
		s.Enabled = enabled != 0
		s.AllowDownload = allowDownload != 0
		s.ComicAvailable = available != 0
		s.ExpiresAt = nullTimePtr(expiresAt)
		s.LastViewedAt = nullTimePtr(lastViewedAt)
		out = append(out, s)
	}
	return out, rows.Err()
}

// ListComicSharesByComic 列出某漫画的全部分享记录（按创建时间倒序）。
func ListComicSharesByComic(comicID string) ([]ComicShare, error) {
	if db == nil {
		return nil, nil
	}
	rows, err := db.Query(
		comicShareSelect+` WHERE s."comicId" = ? ORDER BY s."createdAt" DESC, s."rowid" DESC LIMIT 500`,
		comicID,
	)
	if err != nil {
		return nil, err
	}
	return scanComicShareRows(rows)
}

// ListAllComicShares 返回全部分享记录（管理页用，按创建时间倒序）。
func ListAllComicShares(limit int) ([]ComicShare, error) {
	if db == nil {
		return nil, nil
	}
	if limit <= 0 || limit > 1000 {
		limit = 500
	}
	rows, err := db.Query(comicShareSelect+` ORDER BY s."createdAt" DESC, s."rowid" DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	return scanComicShareRows(rows)
}

// UpdateComicShare 更新启用状态、下载权限与过期时间。expiresAt 为 nil 表示永久有效。
func UpdateComicShare(id string, enabled, allowDownload bool, expiresAt *time.Time) (bool, error) {
	if db == nil {
		return false, nil
	}
	res, err := writerDB().Exec(
		`UPDATE "ComicShare" SET "enabled" = ?, "allowDownload" = ?, "expiresAt" = ? WHERE "id" = ?`,
		enabled, allowDownload, nullableTimeArg(expiresAt), id,
	)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}

// DeleteComicShare 删除一条分享记录。
func DeleteComicShare(id string) (bool, error) {
	if db == nil {
		return false, nil
	}
	res, err := writerDB().Exec(`DELETE FROM "ComicShare" WHERE "id" = ?`, id)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}

// DeleteComicSharesByComic 删除某漫画的全部分享记录。
func DeleteComicSharesByComic(comicID string) (int64, error) {
	if db == nil {
		return 0, nil
	}
	res, err := writerDB().Exec(`DELETE FROM "ComicShare" WHERE "comicId" = ?`, comicID)
	if err != nil {
		return 0, err
	}
	n, _ := res.RowsAffected()
	return n, nil
}

// RecordComicShareView 记一次浏览（访问计数 + 最近访问时间）。
func RecordComicShareView(id string) error {
	if db == nil {
		return nil
	}
	_, err := writerDB().Exec(
		`UPDATE "ComicShare" SET "viewCount" = "viewCount" + 1, "lastViewedAt" = ? WHERE "id" = ?`,
		time.Now().UTC(), id,
	)
	return err
}
