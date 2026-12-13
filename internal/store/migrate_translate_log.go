package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     64,
		Description: "Add MetadataTranslateLog table for batch translation history (success/failure records)",
		SQL: strings.Join([]string{
			// 批量元数据翻译的逐条记录：成功/失败/跳过都落一条，便于在设置页回看。
			// 独立表（而非复用 ScanRuleOpLog），避免与扫描规则运行记录混在一起。
			`CREATE TABLE IF NOT EXISTS "MetadataTranslateLog" (
				"id"          INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
				"batchId"     TEXT NOT NULL DEFAULT '',
				"kind"        TEXT NOT NULL DEFAULT 'comic',
				"targetId"    TEXT NOT NULL DEFAULT '',
				"title"       TEXT NOT NULL DEFAULT '',
				"status"      TEXT NOT NULL DEFAULT 'skipped',
				"reason"      TEXT NOT NULL DEFAULT '',
				"fromValue"   TEXT NOT NULL DEFAULT '',
				"toValue"     TEXT NOT NULL DEFAULT '',
				"engine"      TEXT NOT NULL DEFAULT '',
				"libraryId"   TEXT NOT NULL DEFAULT '',
				"createdAt"   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
			);`,
			`CREATE INDEX IF NOT EXISTS "MTL_batchId_idx" ON "MetadataTranslateLog"("batchId");`,
			`CREATE INDEX IF NOT EXISTS "MTL_status_idx" ON "MetadataTranslateLog"("status");`,
			`CREATE INDEX IF NOT EXISTS "MTL_createdAt_idx" ON "MetadataTranslateLog"("createdAt" DESC);`,
		}, "\n"),
	})
}
