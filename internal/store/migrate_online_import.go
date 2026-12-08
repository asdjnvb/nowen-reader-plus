package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     62,
		Description: "Add OnlineImportJob table for online-to-local import progress",
		SQL: strings.Join([]string{
			// 一本在线书的导入是一次长任务（上千章节要逐章抓取），
			// 进度必须落库：前端要能轮询，服务重启后也能看到上次的结果。
			`CREATE TABLE IF NOT EXISTS "OnlineImportJob" (
				"comicId" TEXT PRIMARY KEY,
				"status" TEXT NOT NULL DEFAULT '',
				"stage" TEXT NOT NULL DEFAULT '',
				"total" INTEGER NOT NULL DEFAULT 0,
				"done" INTEGER NOT NULL DEFAULT 0,
				"failed" INTEGER NOT NULL DEFAULT 0,
				"format" TEXT NOT NULL DEFAULT '',
				"libraryId" TEXT NOT NULL DEFAULT '',
				"targetPath" TEXT NOT NULL DEFAULT '',
				"newComicId" TEXT NOT NULL DEFAULT '',
				"message" TEXT NOT NULL DEFAULT '',
				"startedAt" TEXT NOT NULL DEFAULT '',
				"updatedAt" TEXT NOT NULL DEFAULT ''
			);`,
			`CREATE INDEX IF NOT EXISTS "OnlineImportJob_status_idx" ON "OnlineImportJob"("status");`,
		}, "\n"),
	})
}
