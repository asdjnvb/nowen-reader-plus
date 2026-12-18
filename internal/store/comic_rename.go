package store

import (
	"database/sql"
	"fmt"
	"strings"
	"time"
)

// MoveIdentitySpec 描述一本漫画在转移书库后的新身份。
type MoveIdentitySpec struct {
	OldID            string
	NewID            string
	NewRelativePath  string
	TargetLibraryID  string
	ComicType        string
}

// SeriesIdentityUpdate 描述系列随卷一起迁移到目标书库时的系列记录变更。
type SeriesIdentityUpdate struct {
	SeriesID            string
	TargetLibraryID     string
	NewRootRelativePath string
	CoverComicID        string
}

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
		if err := migrateComicIdentityTx(tx, oldID, newID, newRelativePath, "", ""); err != nil {
			return err
		}
		return tx.Commit()
	})
}

// MoveComicIdentity 把一条漫画记录迁移到目标书库（磁盘文件移动由调用方完成）：
// 在单个串行写事务内更新 Comic 的 id / libraryId / type / 路径 / 格式 / 版本字段，
// 并复用身份迁移逻辑（进度、书签、标签、分类、分组、分享、阅读偏好等随漫画一起保留）。
func MoveComicIdentity(oldID, newID, newRelativePath, targetLibraryID, comicType string) error {
	if oldID == "" || newID == "" || newRelativePath == "" || targetLibraryID == "" {
		return fmt.Errorf("invalid comic move identity")
	}
	return ApplyComicMoves([]MoveIdentitySpec{{
		OldID:           oldID,
		NewID:           newID,
		NewRelativePath: newRelativePath,
		TargetLibraryID: targetLibraryID,
		ComicType:       comicType,
	}}, nil)
}

// ApplyComicMoves 在单个串行写事务内完成批量/系列转移的全部数据库变更：
// 逐本迁移漫画身份（ID、书库、类型、路径及全部关联表），并更新随卷迁移的系列记录。
// 事务只在全部变更成功时提交；任一步失败则整体回滚，磁盘回滚由调用方负责。
func ApplyComicMoves(specs []MoveIdentitySpec, seriesUpdates []SeriesIdentityUpdate) error {
	if len(specs) == 0 && len(seriesUpdates) == 0 {
		return nil
	}
	return runSerializedDBWrite("comic-rename-file", func() error {
		tx, err := beginImmediateTx()
		if err != nil {
			return err
		}
		defer tx.Rollback()

		for _, spec := range specs {
			if err := migrateComicIdentityTx(tx, spec.OldID, spec.NewID, spec.NewRelativePath, spec.TargetLibraryID, spec.ComicType); err != nil {
				return err
			}
		}
		for _, update := range seriesUpdates {
			if err := migrateSeriesIdentityTx(tx, update); err != nil {
				return err
			}
		}
		return tx.Commit()
	})
}

// migrateComicIdentityTx 是改名与转移书库共用的身份迁移逻辑（调用方负责事务）：
// targetLibraryID 为空表示只改身份（改名）；非空时同时更新 libraryId 与 type（转移书库）。
func migrateComicIdentityTx(tx *sql.Tx, oldID, newID, newRelativePath, targetLibraryID, comicType string) error {
	if oldID == "" || newID == "" || newRelativePath == "" {
		return fmt.Errorf("invalid comic identity migration")
	}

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
	if targetLibraryID != "" {
		if comicType == "" {
			comicType = "comic"
		}
		if _, err := tx.Exec(`
			UPDATE "Comic"
			SET "id" = ?, "libraryId" = ?, "type" = ?, "filename" = ?, "relativePath" = ?, "format" = ?,
			    "editionStemKey" = ?, "editionMatchKey" = ?, "editionLabel" = ?,
			    "updatedAt" = ?
			WHERE "id" = ?
		`,
			newID, targetLibraryID, comicType, newRelativePath, newRelativePath,
			ExtractFileFormat(newRelativePath),
			BuildEditionStemKey(newRelativePath),
			BuildEditionMatchKey(newRelativePath, title),
			ExtractEditionLabel(newRelativePath),
			now, oldID,
		); err != nil {
			return fmt.Errorf("update comic identity: %w", err)
		}
	} else if _, err := tx.Exec(`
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
		return nil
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
	// 系列封面指向卷 ID，改名/转移后需要同步到新 ID。
	if _, err := tx.Exec(`UPDATE "ComicSeries" SET "coverComicId" = ? WHERE "coverComicId" = ?`, newID, oldID); err != nil && !isMissingTableError(err) {
		return fmt.Errorf("migrate ComicSeries.coverComicId: %w", err)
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
	return nil
}

// migrateSeriesIdentityTx 把系列记录迁到目标书库（保持 seriesId 不变，标签/分类/
// 收藏/分享随之保留）。rootRelativePath 变化时同步调整各分季的 relativePath 前缀。
func migrateSeriesIdentityTx(tx *sql.Tx, update SeriesIdentityUpdate) error {
	if update.SeriesID == "" || update.TargetLibraryID == "" || update.NewRootRelativePath == "" {
		return fmt.Errorf("invalid series identity update")
	}
	var oldLib, oldRoot string
	if err := tx.QueryRow(`SELECT "libraryId", "rootRelativePath" FROM "ComicSeries" WHERE "id" = ?`, update.SeriesID).Scan(&oldLib, &oldRoot); err != nil {
		if err == sql.ErrNoRows {
			return fmt.Errorf("series not found: %s", update.SeriesID)
		}
		return err
	}
	if oldLib == update.TargetLibraryID && oldRoot == update.NewRootRelativePath {
		return nil
	}
	var other string
	err := tx.QueryRow(`SELECT "id" FROM "ComicSeries" WHERE "libraryId" = ? AND "rootRelativePath" = ? AND "id" <> ?`,
		update.TargetLibraryID, update.NewRootRelativePath, update.SeriesID).Scan(&other)
	if err == nil {
		return fmt.Errorf("target library already has a series at path: %s", update.NewRootRelativePath)
	}
	if err != sql.ErrNoRows {
		return err
	}

	if strings.Trim(oldRoot, "/") != strings.Trim(update.NewRootRelativePath, "/") {
		oldPrefix := strings.TrimSuffix(strings.Trim(oldRoot, "/"), "/")
		newPrefix := strings.TrimSuffix(strings.Trim(update.NewRootRelativePath, "/"), "/")
		rows, err := tx.Query(`SELECT "id", "relativePath" FROM "ComicSeriesSection" WHERE "seriesId" = ?`, update.SeriesID)
		if err != nil {
			return err
		}
		type secPath struct{ id, rel string }
		var sections []secPath
		for rows.Next() {
			var s secPath
			if err := rows.Scan(&s.id, &s.rel); err != nil {
				rows.Close()
				return err
			}
			sections = append(sections, s)
		}
		rows.Close()
		for _, s := range sections {
			clean := strings.Trim(s.rel, "/")
			updated := ""
			if clean == oldPrefix {
				updated = newPrefix
			} else if strings.HasPrefix(clean, oldPrefix+"/") {
				updated = newPrefix + strings.TrimPrefix(clean, oldPrefix)
			}
			if updated != "" && updated != s.rel {
				if _, err := tx.Exec(`UPDATE "ComicSeriesSection" SET "relativePath" = ? WHERE "id" = ?`, updated, s.id); err != nil {
					return err
				}
			}
		}
	}

	now := time.Now().UTC()
	if strings.TrimSpace(update.CoverComicID) != "" {
		if _, err := tx.Exec(`
			UPDATE "ComicSeries" SET "libraryId" = ?, "rootRelativePath" = ?, "coverComicId" = ?, "updatedAt" = ? WHERE "id" = ?
		`, update.TargetLibraryID, update.NewRootRelativePath, update.CoverComicID, now, update.SeriesID); err != nil {
			return fmt.Errorf("migrate ComicSeries: %w", err)
		}
	} else {
		if _, err := tx.Exec(`
			UPDATE "ComicSeries" SET "libraryId" = ?, "rootRelativePath" = ?, "updatedAt" = ? WHERE "id" = ?
		`, update.TargetLibraryID, update.NewRootRelativePath, now, update.SeriesID); err != nil {
			return fmt.Errorf("migrate ComicSeries: %w", err)
		}
	}
	return nil
}
