package store

import (
	"database/sql"
	"fmt"
	"time"
)

// RenameComicIdentity 把一条漫画记录迁移到新的身份（id + 相对路径）。
// 用于「修改文件名」：磁盘文件改名由调用方完成，这里在单个串行写事务内
// 更新 Comic 主键/路径/格式/版本字段，并把所有引用该 comicId 的关联表一起迁移。
// 关联表有的带 FOREIGN KEY ... ON UPDATE CASCADE（由 SQLite 自动迁移），
// 有的没有外键（ComicShare、UserReaderPreference、ScanRuleOpLog 等），
// 因此统一再显式 UPDATE 一遍（级联已迁移时为 0 行，幂等，避免依赖旧库的外键定义）。
func RenameComicIdentity(oldID, newID, newRelativePath string) error {
	if oldID == "" || newID == "" || newRelativePath == "" {
		return fmt.Errorf("invalid comic rename identity")
	}
	return runSerializedDBWrite("comic-rename-file", func() error {
		tx, err := beginImmediateTx()
		if err != nil {
			return err
		}
		defer tx.Rollback()

		var title string
		if err := tx.QueryRow(`SELECT COALESCE("title", '') FROM "Comic" WHERE "id" = ?`, oldID).Scan(&title); err != nil {
			if err == sql.ErrNoRows {
				return fmt.Errorf("comic not found: %s", oldID)
			}
			return err
		}
		if newID != oldID {
			var count int
			if err := tx.QueryRow(`SELECT COUNT(*) FROM "Comic" WHERE "id" = ?`, newID).Scan(&count); err != nil {
				return err
			}
			if count > 0 {
				return fmt.Errorf("target comic id already exists: %s", newID)
			}
		}

		now := time.Now().UTC()
		if _, err := tx.Exec(`
			UPDATE "Comic"
			SET "id" = ?, "filename" = ?, "relativePath" = ?, "format" = ?,
			    "editionStemKey" = ?, "editionMatchKey" = ?, "editionLabel" = ?,
			    "updatedAt" = ?
			WHERE "id" = ?
		`,
			newID, newRelativePath, newRelativePath,
			ExtractFileFormat(newRelativePath),
			BuildEditionStemKey(newRelativePath),
			BuildEditionMatchKey(newRelativePath, title),
			ExtractEditionLabel(newRelativePath),
			now, oldID,
		); err != nil {
			return fmt.Errorf("update comic identity: %w", err)
		}
		if newID == oldID {
			return tx.Commit()
		}

		// 所有以 comicId 引用 Comic 的表。带 ON UPDATE CASCADE 外键的表此时已被级联更新，这里是幂等兜底。
		relationTables := []string{
			"ComicTag", "ComicCategory", "ComicGroupItem", "ReadingSession",
			"UserComicState", "UserBookmark", "UserHighlight", "MetadataSyncLog",
			"ComicSeriesItem", "ComicChapterRule", "BookEditionItem", "ComicShare",
			"ScanRuleOpLog",
		}
		for _, table := range relationTables {
			if _, err := tx.Exec(fmt.Sprintf(`UPDATE "%s" SET "comicId" = ? WHERE "comicId" = ?`, table), newID, oldID); err != nil && !isMissingTableError(err) {
				return fmt.Errorf("migrate %s: %w", table, err)
			}
		}
		if _, err := tx.Exec(`UPDATE "ComicDownloadJob" SET "newComicId" = ? WHERE "newComicId" = ?`, newID, oldID); err != nil && !isMissingTableError(err) {
			return fmt.Errorf("migrate ComicDownloadJob: %w", err)
		}

		// 阅读器偏好按 scope = "comic:<id>" 存储（字符串，无外键）。
		if _, err := tx.Exec(`
			INSERT OR IGNORE INTO "UserReaderPreference" ("userId", "scope", "prefsJson", "updatedAt")
			SELECT "userId", ?, "prefsJson", "updatedAt"
			FROM "UserReaderPreference" WHERE "scope" = ?
		`, "comic:"+newID, "comic:"+oldID); err != nil && !isMissingTableError(err) {
			return fmt.Errorf("migrate UserReaderPreference: %w", err)
		}
		if _, err := tx.Exec(`DELETE FROM "UserReaderPreference" WHERE "scope" = ?`, "comic:"+oldID); err != nil && !isMissingTableError(err) {
			return fmt.Errorf("cleanup UserReaderPreference: %w", err)
		}

		return tx.Commit()
	})
}
