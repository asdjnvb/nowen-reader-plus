package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     66,
		Description: "Add ComicShare table for read-only public share links",
		SQL: strings.Join([]string{
			// 只读分享：一条记录对应一个不可猜测的 token（直接作为主键放进链接）。
			// 只允许读取该漫画的元数据/封面/页面（或小说章节），不能访问站内其他内容。
			`CREATE TABLE IF NOT EXISTS "ComicShare" (
				"id"           TEXT NOT NULL PRIMARY KEY,
				"comicId"      TEXT NOT NULL,
				"createdBy"    TEXT NOT NULL DEFAULT '',
				"enabled"      BOOLEAN NOT NULL DEFAULT 1,
				"expiresAt"    DATETIME,
				"viewCount"    INTEGER NOT NULL DEFAULT 0,
				"lastViewedAt" DATETIME,
				"createdAt"    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
			);`,
			`CREATE INDEX IF NOT EXISTS "ComicShare_comicId_idx" ON "ComicShare"("comicId");`,
			`CREATE INDEX IF NOT EXISTS "ComicShare_createdAt_idx" ON "ComicShare"("createdAt" DESC);`,
		}, "\n"),
	})
}
