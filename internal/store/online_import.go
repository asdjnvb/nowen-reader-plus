package store

import (
	"database/sql"
	"time"
)

// OnlineImportJob 是「在线书 → 本地书库」导入任务的进度。
//
// 与 OnlineCacheJob 分开存：缓存任务只关心章节是否落盘，导入任务还要记住
// 目标书库、格式、产物路径和最后生成的本地作品 id，混在同一张表里会让
// 两边的状态互相覆盖（两者 key 都是同一本书的 virtualId）。
type OnlineImportJob struct {
	ComicID    string `json:"comicId"`
	Status     string `json:"status"` // running | done | failed | cancelled
	Stage      string `json:"stage"`  // fetching | merging | writing | scanning | finished
	Total      int    `json:"total"`
	Done       int    `json:"done"`
	Failed     int    `json:"failed"`
	Format     string `json:"format"`
	LibraryID  string `json:"libraryId"`
	TargetPath string `json:"targetPath"`
	NewComicID string `json:"newComicId"`
	Message    string `json:"message"`
	StartedAt  string `json:"startedAt"`
	UpdatedAt  string `json:"updatedAt"`
}

// 导入可以用到的阶段取值，前端据此显示文案。
const (
	OnlineImportStageFetching = "fetching"
	OnlineImportStageMerging  = "merging"
	OnlineImportStageWriting  = "writing"
	OnlineImportStageScanning = "scanning"
	OnlineImportStageFinished = "finished"
)

// SaveOnlineImportJob 写入或更新一条导入进度。
func SaveOnlineImportJob(job OnlineImportJob) error {
	if db == nil {
		return errStoreClosed
	}
	if job.ComicID == "" {
		return sql.ErrNoRows
	}
	if job.UpdatedAt == "" {
		job.UpdatedAt = time.Now().Format(time.RFC3339)
	}
	_, err := writerDB().Exec(`
		INSERT INTO "OnlineImportJob" (
			"comicId", "status", "stage", "total", "done", "failed",
			"format", "libraryId", "targetPath", "newComicId", "message", "startedAt", "updatedAt"
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT("comicId") DO UPDATE SET
			"status" = excluded."status",
			"stage" = excluded."stage",
			"total" = excluded."total",
			"done" = excluded."done",
			"failed" = excluded."failed",
			"format" = excluded."format",
			"libraryId" = excluded."libraryId",
			"targetPath" = excluded."targetPath",
			"newComicId" = excluded."newComicId",
			"message" = excluded."message",
			"updatedAt" = excluded."updatedAt"
	`, job.ComicID, job.Status, job.Stage, job.Total, job.Done, job.Failed,
		job.Format, job.LibraryID, job.TargetPath, job.NewComicID, job.Message, job.StartedAt, job.UpdatedAt)
	return err
}

// LoadOnlineImportJob 读取一本书最近一次的导入进度。
func LoadOnlineImportJob(comicID string) (*OnlineImportJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	if comicID == "" {
		return nil, nil
	}
	var job OnlineImportJob
	var message, startedAt, updatedAt, targetPath, newComicID, format, libraryID, stage, status string
	err := db.QueryRow(`
		SELECT "comicId", "status", "stage", "total", "done", "failed",
		       "format", "libraryId", "targetPath", "newComicId", "message", "startedAt", "updatedAt"
		FROM "OnlineImportJob" WHERE "comicId" = ?
	`, comicID).Scan(&job.ComicID, &status, &stage, &job.Total, &job.Done, &job.Failed,
		&format, &libraryID, &targetPath, &newComicID, &message, &startedAt, &updatedAt)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	job.Status, job.Stage = status, stage
	job.Format, job.LibraryID = format, libraryID
	job.TargetPath, job.NewComicID = targetPath, newComicID
	job.Message, job.StartedAt, job.UpdatedAt = message, startedAt, updatedAt
	return &job, nil
}

// ClearOnlineImportJob 删除一本书的导入进度记录。
func ClearOnlineImportJob(comicID string) error {
	if db == nil {
		return errStoreClosed
	}
	_, err := writerDB().Exec(`DELETE FROM "OnlineImportJob" WHERE "comicId" = ?`, comicID)
	return err
}
