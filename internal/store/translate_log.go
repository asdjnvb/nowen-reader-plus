package store

import (
	"strings"
	"time"
)

// MetadataTranslateLog 一条批量翻译记录（成功/失败/跳过）。
type MetadataTranslateLog struct {
	ID        int64     `json:"id"`
	BatchID   string    `json:"batchId"`
	Kind      string    `json:"kind"` // comic | series | group
	TargetID  string    `json:"targetId"`
	Title     string    `json:"title"`
	Status    string    `json:"status"` // translated | failed | skipped
	Reason    string    `json:"reason,omitempty"`
	FromValue string    `json:"fromValue,omitempty"`
	ToValue   string    `json:"toValue,omitempty"`
	Engine    string    `json:"engine,omitempty"`
	LibraryID string    `json:"libraryId,omitempty"`
	CreatedAt time.Time `json:"createdAt"`
}

// InsertMetadataTranslateLog 写入一条翻译记录；失败只记日志不阻塞主流程。
func InsertMetadataTranslateLog(entry MetadataTranslateLog) error {
	if db == nil {
		return nil
	}
	_, err := db.Exec(
		`INSERT INTO "MetadataTranslateLog"
		 ("batchId","kind","targetId","title","status","reason","fromValue","toValue","engine","libraryId","createdAt")
		 VALUES (?,?,?,?,?,?,?,?,?,?,?)`,
		entry.BatchID, entry.Kind, entry.TargetID, entry.Title, entry.Status,
		entry.Reason, entry.FromValue, entry.ToValue, entry.Engine, entry.LibraryID,
		time.Now().UTC(),
	)
	return err
}

// TranslateLogQuery 查询翻译记录的条件。
type TranslateLogQuery struct {
	BatchID    string
	Status     string // translated | failed | skipped；空=全部
	Kind       string // comic | series | group；空=全部
	FailedOnly bool
	Limit      int
	Offset     int
}

// ListMetadataTranslateLogs 按条件查询翻译记录（按 id 倒序）。
func ListMetadataTranslateLogs(q TranslateLogQuery) ([]MetadataTranslateLog, error) {
	if db == nil {
		return nil, nil
	}
	limit := q.Limit
	if limit <= 0 {
		limit = 100
	}
	if limit > 500 {
		limit = 500
	}
	where := []string{"1=1"}
	args := []interface{}{}
	if strings.TrimSpace(q.BatchID) != "" {
		where = append(where, `"batchId" = ?`)
		args = append(args, q.BatchID)
	}
	if q.FailedOnly {
		where = append(where, `"status" = 'failed'`)
	} else if s := strings.TrimSpace(q.Status); s != "" {
		where = append(where, `"status" = ?`)
		args = append(args, s)
	}
	if k := strings.TrimSpace(q.Kind); k != "" {
		where = append(where, `"kind" = ?`)
		args = append(args, k)
	}
	args = append(args, limit, q.Offset)
	rows, err := db.Query(
		`SELECT "id","batchId","kind","targetId","title","status","reason","fromValue","toValue","engine","libraryId","createdAt"
		 FROM "MetadataTranslateLog" WHERE `+strings.Join(where, " AND ")+
			` ORDER BY "id" DESC LIMIT ? OFFSET ?`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []MetadataTranslateLog
	for rows.Next() {
		var l MetadataTranslateLog
		if err := rows.Scan(&l.ID, &l.BatchID, &l.Kind, &l.TargetID, &l.Title, &l.Status,
			&l.Reason, &l.FromValue, &l.ToValue, &l.Engine, &l.LibraryID, &l.CreatedAt); err != nil {
			continue
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// CountMetadataTranslateLogs 按条件统计翻译记录数。
func CountMetadataTranslateLogs(q TranslateLogQuery) (int, error) {
	if db == nil {
		return 0, nil
	}
	where := []string{"1=1"}
	args := []interface{}{}
	if strings.TrimSpace(q.BatchID) != "" {
		where = append(where, `"batchId" = ?`)
		args = append(args, q.BatchID)
	}
	if q.FailedOnly {
		where = append(where, `"status" = 'failed'`)
	} else if s := strings.TrimSpace(q.Status); s != "" {
		where = append(where, `"status" = ?`)
		args = append(args, s)
	}
	if k := strings.TrimSpace(q.Kind); k != "" {
		where = append(where, `"kind" = ?`)
		args = append(args, k)
	}
	var n int
	err := db.QueryRow(`SELECT COUNT(*) FROM "MetadataTranslateLog" WHERE `+strings.Join(where, " AND "), args...).Scan(&n)
	return n, err
}

// TranslateLogStats 按状态统计（用于概览卡片）。
type TranslateLogStats struct {
	Total      int `json:"total"`
	Translated int `json:"translated"`
	Failed     int `json:"failed"`
	Skipped    int `json:"skipped"`
}

// GetMetadataTranslateLogStats 返回各状态计数。
func GetMetadataTranslateLogStats() (TranslateLogStats, error) {
	var s TranslateLogStats
	if db == nil {
		return s, nil
	}
	rows, err := db.Query(`SELECT "status", COUNT(*) FROM "MetadataTranslateLog" GROUP BY "status"`)
	if err != nil {
		return s, err
	}
	defer rows.Close()
	for rows.Next() {
		var status string
		var n int
		if rows.Scan(&status, &n) != nil {
			continue
		}
		s.Total += n
		switch status {
		case "translated":
			s.Translated = n
		case "failed":
			s.Failed = n
		case "skipped":
			s.Skipped = n
		}
	}
	return s, rows.Err()
}

// ClearMetadataTranslateLogs 清空翻译记录，可指定批次；batchID 为空时清空全部。
func ClearMetadataTranslateLogs(batchID string) error {
	if db == nil {
		return nil
	}
	var err error
	if strings.TrimSpace(batchID) != "" {
		_, err = db.Exec(`DELETE FROM "MetadataTranslateLog" WHERE "batchId" = ?`, batchID)
	} else {
		_, err = db.Exec(`DELETE FROM "MetadataTranslateLog"`)
	}
	return err
}
