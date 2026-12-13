package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     63,
		Description: "Add LibraryNamingRule table for per-library doujinshi title naming rules",
		SQL: strings.Join([]string{
			// 本子名字命名规则是书库级配置：每个书库存自己的正则模板与翻译开关。
			// 用独立表（而非往 Library 加列），避免改动 Library 的多处显式 SELECT 列清单。
			`CREATE TABLE IF NOT EXISTS "LibraryNamingRule" (
				"libraryId"         TEXT PRIMARY KEY,
				"enabled"           INTEGER NOT NULL DEFAULT 0,
				"stripPrefixRegex"  TEXT NOT NULL DEFAULT '',
				"stripSuffixRegex"  TEXT NOT NULL DEFAULT '',
				"translateTitle"    INTEGER NOT NULL DEFAULT 0,
				"createdAt"         DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
				"updatedAt"         DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
				CONSTRAINT "LNR_libraryId_fkey" FOREIGN KEY ("libraryId")
					REFERENCES "Library" ("id") ON DELETE CASCADE ON UPDATE CASCADE
			);`,
		}, "\n"),
	})
}
