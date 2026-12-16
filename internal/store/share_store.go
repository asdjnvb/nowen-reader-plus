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

// 分享目标类型：单本作品或整个系列（目录作品）。
const (
	ShareTargetComic  = "comic"
	ShareTargetSeries = "series"
)

// ComicShare 一条只读分享记录。
// ID 即放进分享链接里的 token，不可猜测；只暴露目标的只读读取能力。
// 单本分享使用 comicId；系列分享使用 seriesId（comicId 为空）。
type ComicShare struct {
	ID            string     `json:"id"`
	ComicID       string     `json:"comicId"`
	SeriesID      string     `json:"seriesId,omitempty"`
	TargetType    string     `json:"targetType"`
	CreatedBy     string     `json:"createdBy"`
	CreatedByName string     `json:"createdByName,omitempty"`
	Enabled       bool       `json:"enabled"`
	AllowDownload bool       `json:"allowDownload"`
	ExpiresAt     *time.Time `json:"expiresAt"`
	ViewCount     int        `json:"viewCount"`
	LastViewedAt  *time.Time `json:"lastViewedAt"`
	CreatedAt     time.Time  `json:"createdAt"`

	// 联表补全字段（列表/管理用）：系列分享时取自 ComicSeries。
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
	return createShareRecord(comicID, "", createdBy, allowDownload, expiresAt)
}

// CreateSeriesShare 为指定目录作品（系列）创建一条只读分享链接。
func CreateSeriesShare(seriesID, createdBy string, allowDownload bool, expiresAt *time.Time) (*ComicShare, error) {
	return createShareRecord("", seriesID, createdBy, allowDownload, expiresAt)
}

func createShareRecord(comicID, seriesID, createdBy string, allowDownload bool, expiresAt *time.Time) (*ComicShare, error) {
	if db == nil {
		return nil, errors.New("store: database is not initialized")
	}
	now := time.Now().UTC()
	targetType := ShareTargetComic
	if seriesID != "" {
		targetType = ShareTargetSeries
	}
	share := &ComicShare{
		ComicID:        comicID,
		SeriesID:       seriesID,
		TargetType:     targetType,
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
			`INSERT INTO "ComicShare" ("id","comicId","seriesId","createdBy","enabled","allowDownload","expiresAt","viewCount","createdAt")
			 VALUES (?,?,?,?,?,?,?,0,?)`,
			share.ID, share.ComicID, share.SeriesID, share.CreatedBy, share.Enabled, share.AllowDownload, nullableTimeArg(share.ExpiresAt), now,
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
		`SELECT "id","comicId","seriesId","createdBy","enabled","allowDownload","expiresAt","viewCount","lastViewedAt","createdAt"
		 FROM "ComicShare" WHERE "id" = ?`, id,
	).Scan(&s.ID, &s.ComicID, &s.SeriesID, &s.CreatedBy, &enabled, &allowDownload, &expiresAt, &s.ViewCount, &lastViewedAt, &s.CreatedAt)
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
	if s.SeriesID != "" {
		s.TargetType = ShareTargetSeries
	} else {
		s.TargetType = ShareTargetComic
	}
	return &s, nil
}

const comicShareSelect = `SELECT s."id", s."comicId", s."seriesId", s."createdBy", s."enabled", s."allowDownload", s."expiresAt",
	s."viewCount", s."lastViewedAt", s."createdAt",
	COALESCE(c."title", ''), COALESCE(c."author", ''), CASE WHEN c."id" IS NULL THEN 0 ELSE 1 END,
	COALESCE(u."username", ''),
	COALESCE(cs."title", ''), COALESCE(cs."author", ''), CASE WHEN cs."id" IS NULL THEN 0 ELSE 1 END
	FROM "ComicShare" s
	LEFT JOIN "Comic" c ON c."id" = s."comicId"
	LEFT JOIN "ComicSeries" cs ON cs."id" = s."seriesId"
	LEFT JOIN "User" u ON u."id" = s."createdBy"`

func scanComicShareRows(rows *sql.Rows) ([]ComicShare, error) {
	defer rows.Close()
	out := make([]ComicShare, 0)
	for rows.Next() {
		var s ComicShare
		var enabled, allowDownload, available, seriesAvailable int
		var expiresAt, lastViewedAt sql.NullTime
		var comicTitle, comicAuthor, seriesTitle, seriesAuthor string
		if err := rows.Scan(
			&s.ID, &s.ComicID, &s.SeriesID, &s.CreatedBy, &enabled, &allowDownload, &expiresAt,
			&s.ViewCount, &lastViewedAt, &s.CreatedAt,
			&comicTitle, &comicAuthor, &available, &s.CreatedByName,
			&seriesTitle, &seriesAuthor, &seriesAvailable,
		); err != nil {
			return nil, err
		}
		s.Enabled = enabled != 0
		s.AllowDownload = allowDownload != 0
		s.ExpiresAt = nullTimePtr(expiresAt)
		s.LastViewedAt = nullTimePtr(lastViewedAt)
		if s.SeriesID != "" {
			s.TargetType = ShareTargetSeries
			// 系列分享在列表里复用 ComicTitle/ComicAuthor/ComicAvailable 字段展示。
			s.ComicTitle = seriesTitle
			s.ComicAuthor = seriesAuthor
			s.ComicAvailable = seriesAvailable != 0
		} else {
			s.TargetType = ShareTargetComic
			s.ComicTitle = comicTitle
			s.ComicAuthor = comicAuthor
			s.ComicAvailable = available != 0
		}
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

// ListComicSharesBySeries 列出某系列的全部分享记录（按创建时间倒序）。
func ListComicSharesBySeries(seriesID string) ([]ComicShare, error) {
	if db == nil {
		return nil, nil
	}
	rows, err := db.Query(
		comicShareSelect+` WHERE s."seriesId" = ? ORDER BY s."createdAt" DESC, s."rowid" DESC LIMIT 500`,
		seriesID,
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

// DeleteComicSharesBySeries 删除某系列的全部分享记录。
func DeleteComicSharesBySeries(seriesID string) (int64, error) {
	if db == nil {
		return 0, nil
	}
	res, err := writerDB().Exec(`DELETE FROM "ComicShare" WHERE "seriesId" = ?`, seriesID)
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
