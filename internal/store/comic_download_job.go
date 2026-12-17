package store

import (
	"database/sql"
	"time"
)

// ComicDownloadJob 记录一次「内置漫画源 → 本地书库」的下载任务。
// 任务状态落库，前端可轮询列表/单条进度；服务重启后遗留的 queued/running
// 会被标记为失败，避免界面永远显示进行中。
type ComicDownloadJob struct {
	ID            string `json:"id"`
	Source        string `json:"source"`
	ComicID       string `json:"comicId"`
	Title         string `json:"title"`
	Author        string `json:"author"`
	LibraryID     string `json:"libraryId"`
	TargetPath    string `json:"targetPath"` // 相对书库根的最终路径（文件或系列目录）
	Mode          string `json:"mode"`       // single | series
	Status        string `json:"status"`     // queued | running | done | skipped | failed | cancelled
	Stage         string `json:"stage"`      // resolving | downloading | packing | writing | scanning | finished
	TotalChapters int    `json:"totalChapters"`
	DoneChapters  int    `json:"doneChapters"`
	TotalPages    int    `json:"totalPages"`
	DonePages     int    `json:"donePages"`
	FailedPages   int    `json:"failedPages"`
	NewComicID    string `json:"newComicId"`
	StagingPath   string `json:"-"` // 未完成任务的暂存目录（断点续传用，不返回给前端）
	Message       string `json:"message"`
	StartedAt     string `json:"startedAt"`
	UpdatedAt     string `json:"updatedAt"`
	FinishedAt    string `json:"finishedAt"`
}

const (
	ComicDownloadStatusQueued    = "queued"
	ComicDownloadStatusRunning   = "running"
	ComicDownloadStatusDone      = "done"
	ComicDownloadStatusSkipped   = "skipped"
	ComicDownloadStatusFailed    = "failed"
	ComicDownloadStatusCancelled = "cancelled"
)

const (
	ComicDownloadStageResolving   = "resolving"
	ComicDownloadStageDownloading = "downloading"
	ComicDownloadStagePacking     = "packing"
	ComicDownloadStageWriting     = "writing"
	ComicDownloadStageScanning    = "scanning"
	ComicDownloadStageFinished    = "finished"
)

// SaveComicDownloadJob 插入或更新一条下载任务。
func SaveComicDownloadJob(job ComicDownloadJob) error {
	if db == nil {
		return errStoreClosed
	}
	if job.ID == "" {
		return sql.ErrNoRows
	}
	now := time.Now().Format(time.RFC3339)
	if job.UpdatedAt == "" {
		job.UpdatedAt = now
	}
	_, err := writerDB().Exec(`
		INSERT INTO "ComicDownloadJob" (
			"id", "source", "comicId", "title", "author", "libraryId", "targetPath",
			"mode", "status", "stage", "totalChapters", "doneChapters", "totalPages",
			"donePages", "failedPages", "newComicId", "stagingPath", "message", "startedAt",
			"updatedAt", "finishedAt"
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT("id") DO UPDATE SET
			"source" = excluded."source",
			"comicId" = excluded."comicId",
			"title" = excluded."title",
			"author" = excluded."author",
			"libraryId" = excluded."libraryId",
			"targetPath" = excluded."targetPath",
			"mode" = excluded."mode",
			"status" = excluded."status",
			"stage" = excluded."stage",
			"totalChapters" = excluded."totalChapters",
			"doneChapters" = excluded."doneChapters",
			"totalPages" = excluded."totalPages",
			"donePages" = excluded."donePages",
			"failedPages" = excluded."failedPages",
			"newComicId" = excluded."newComicId",
			"stagingPath" = excluded."stagingPath",
			"message" = excluded."message",
			"startedAt" = excluded."startedAt",
			"updatedAt" = excluded."updatedAt",
			"finishedAt" = excluded."finishedAt"
	`, job.ID, job.Source, job.ComicID, job.Title, job.Author, job.LibraryID, job.TargetPath,
		job.Mode, job.Status, job.Stage, job.TotalChapters, job.DoneChapters, job.TotalPages,
		job.DonePages, job.FailedPages, job.NewComicID, job.StagingPath, job.Message, job.StartedAt,
		job.UpdatedAt, job.FinishedAt)
	return err
}

func scanComicDownloadJob(scan func(dest ...any) error) (*ComicDownloadJob, error) {
	var job ComicDownloadJob
	err := scan(
		&job.ID, &job.Source, &job.ComicID, &job.Title, &job.Author, &job.LibraryID, &job.TargetPath,
		&job.Mode, &job.Status, &job.Stage, &job.TotalChapters, &job.DoneChapters, &job.TotalPages,
		&job.DonePages, &job.FailedPages, &job.NewComicID, &job.StagingPath, &job.Message, &job.StartedAt,
		&job.UpdatedAt, &job.FinishedAt,
	)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &job, nil
}

const comicDownloadJobColumns = `"id", "source", "comicId", "title", "author", "libraryId", "targetPath",
	"mode", "status", "stage", "totalChapters", "doneChapters", "totalPages",
	"donePages", "failedPages", "newComicId", "stagingPath", "message", "startedAt", "updatedAt", "finishedAt"`

// GetComicDownloadJob 读取单条任务，不存在返回 nil。
func GetComicDownloadJob(id string) (*ComicDownloadJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	row := db.QueryRow(`SELECT `+comicDownloadJobColumns+` FROM "ComicDownloadJob" WHERE "id" = ?`, id)
	return scanComicDownloadJob(row.Scan)
}

// ListComicDownloadJobs 返回最近的下载任务，按开始时间倒序。
func ListComicDownloadJobs(limit int) ([]ComicDownloadJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	rows, err := db.Query(`SELECT `+comicDownloadJobColumns+` FROM "ComicDownloadJob" ORDER BY "startedAt" DESC, "rowid" DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	jobs := make([]ComicDownloadJob, 0)
	for rows.Next() {
		job, scanErr := scanComicDownloadJob(rows.Scan)
		if scanErr != nil {
			return nil, scanErr
		}
		jobs = append(jobs, *job)
	}
	return jobs, rows.Err()
}

// FindActiveComicDownloadJob 查询同一作品是否已有排队/运行中的任务。
func FindActiveComicDownloadJob(source, comicID string) (*ComicDownloadJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	row := db.QueryRow(`SELECT `+comicDownloadJobColumns+` FROM "ComicDownloadJob"
		WHERE "source" = ? AND "comicId" = ? AND "status" IN ('queued', 'running')
		ORDER BY "startedAt" DESC LIMIT 1`, source, comicID)
	return scanComicDownloadJob(row.Scan)
}

// MarkInterruptedComicDownloadJobs 把上次进程退出时遗留的进行中任务标记失败。
// 暂存目录与已下载页会保留，用户可点击「继续下载」续传。
func MarkInterruptedComicDownloadJobs() error {
	if db == nil {
		return errStoreClosed
	}
	now := time.Now().Format(time.RFC3339)
	_, err := writerDB().Exec(`
		UPDATE "ComicDownloadJob"
		SET "status" = 'failed', "stage" = 'finished',
		    "message" = '服务重启，任务已中断；已保留下载进度，可点击「继续下载」续传',
		    "finishedAt" = ?, "updatedAt" = ?
		WHERE "status" IN ('queued', 'running')
	`, now, now)
	return err
}

// DeleteComicDownloadJob 删除一条下载任务记录。
func DeleteComicDownloadJob(id string) (bool, error) {
	if db == nil {
		return false, errStoreClosed
	}
	result, err := writerDB().Exec(`DELETE FROM "ComicDownloadJob" WHERE "id" = ?`, id)
	if err != nil {
		return false, err
	}
	affected, _ := result.RowsAffected()
	return affected > 0, nil
}

// FindResumableComicDownloadJob 查找同一作品/书库最近一个带暂存目录的失败或取消任务，
// 新发起下载时优先复用它从断点继续。
func FindResumableComicDownloadJob(source, comicID, libraryID string) (*ComicDownloadJob, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	row := db.QueryRow(`SELECT `+comicDownloadJobColumns+` FROM "ComicDownloadJob"
		WHERE "source" = ? AND "comicId" = ? AND "libraryId" = ?
		  AND "status" IN ('failed', 'cancelled') AND "stagingPath" != ''
		ORDER BY "startedAt" DESC, "rowid" DESC LIMIT 1`, source, comicID, libraryID)
	return scanComicDownloadJob(row.Scan)
}
