package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     69,
		Description: "Add ComicDownloadJob table for built-in comic source downloads",
		SQL: strings.Join([]string{
			`CREATE TABLE IF NOT EXISTS "ComicDownloadJob" (
				"id" TEXT PRIMARY KEY,
				"source" TEXT NOT NULL DEFAULT '',
				"comicId" TEXT NOT NULL DEFAULT '',
				"title" TEXT NOT NULL DEFAULT '',
				"author" TEXT NOT NULL DEFAULT '',
				"libraryId" TEXT NOT NULL DEFAULT '',
				"targetPath" TEXT NOT NULL DEFAULT '',
				"mode" TEXT NOT NULL DEFAULT '',
				"status" TEXT NOT NULL DEFAULT '',
				"stage" TEXT NOT NULL DEFAULT '',
				"totalChapters" INTEGER NOT NULL DEFAULT 0,
				"doneChapters" INTEGER NOT NULL DEFAULT 0,
				"totalPages" INTEGER NOT NULL DEFAULT 0,
				"donePages" INTEGER NOT NULL DEFAULT 0,
				"failedPages" INTEGER NOT NULL DEFAULT 0,
				"newComicId" TEXT NOT NULL DEFAULT '',
				"message" TEXT NOT NULL DEFAULT '',
				"startedAt" TEXT NOT NULL DEFAULT '',
				"updatedAt" TEXT NOT NULL DEFAULT '',
				"finishedAt" TEXT NOT NULL DEFAULT ''
			);`,
			`CREATE INDEX IF NOT EXISTS "ComicDownloadJob_status_idx" ON "ComicDownloadJob"("status");`,
			`CREATE INDEX IF NOT EXISTS "ComicDownloadJob_started_idx" ON "ComicDownloadJob"("startedAt");`,
			`CREATE INDEX IF NOT EXISTS "ComicDownloadJob_source_comic_idx" ON "ComicDownloadJob"("source", "comicId");`,
		}, "\n"),
	})
}
