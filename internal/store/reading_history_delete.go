package store

import (
	"database/sql"
	"errors"
)

// ClearReadingHistoryEntry 彻底清除一本书的阅读记录。
//
// 清空最近阅读时间、阅读进度（页码 / 位置比例）、累计阅读时长与阅读状态：
// 记录从列表消失，下次打开从头开始，等同于「从未读过」。
// 书本身不动，需要连书一起删时请走 DeleteComic / DropBook。
//
// 在线书换源会产生多个虚拟 ID（同一本书、同名同类型），只清当前 ID 会让
// 其它副本继续出现在记录里，所以在线书按「标题 + 类型」一起清理。
func ClearReadingHistoryEntry(userID, comicID string) error {
	if db == nil {
		return errStoreClosed
	}
	if comicID == "" {
		return sql.ErrNoRows
	}

	var (
		title       string
		comicType   string
		contentType string
	)
	if err := db.QueryRow(`
		SELECT COALESCE(NULLIF(TRIM("title"), ''), NULLIF(TRIM("filename"), ''), ''),
		       COALESCE(NULLIF("type", ''), 'novel'),
		       COALESCE("contentType", '')
		FROM "Comic" WHERE "id" = ?`, comicID,
	).Scan(&title, &comicType, &contentType); err != nil {
		if errors.Is(err, sql.ErrNoRows) && userID != "" {
			// 影子行已经不在了（书被移除、缓存清理等），此时仍要清掉个人状态，
			// 否则这条记录会永远删不掉。
			if _, cErr := db.Exec(`
				UPDATE "UserComicState" SET
					"lastReadAt" = NULL,
					"lastReadPage" = 0,
					"lastReadPositionRatio" = 0,
					"totalReadTime" = 0,
					"readingStatus" = ''
				WHERE "userId" = ? AND "comicId" = ?`, userID, comicID); cErr != nil {
				return cErr
			}
			return nil
		}
		return err
	}

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if contentType == "online" && title != "" {
		if _, err := tx.Exec(`
			UPDATE "Comic" SET
				"lastReadAt" = NULL,
				"lastReadPage" = 0,
				"totalReadTime" = 0,
				"readingStatus" = ''
			WHERE "contentType" = 'online'
			  AND lower(TRIM(COALESCE("title", ''))) = lower(TRIM(?))
			  AND COALESCE(NULLIF("type", ''), 'novel') = ?`, title, comicType,
		); err != nil {
			return err
		}
		if userID != "" {
			if _, err := tx.Exec(`
				UPDATE "UserComicState" SET
					"lastReadAt" = NULL,
					"lastReadPage" = 0,
					"lastReadPositionRatio" = 0,
					"totalReadTime" = 0,
					"readingStatus" = ''
				WHERE "userId" = ?
				  AND "comicId" IN (
				      SELECT "id" FROM "Comic"
				      WHERE "contentType" = 'online'
				        AND lower(TRIM(COALESCE("title", ''))) = lower(TRIM(?))
				        AND COALESCE(NULLIF("type", ''), 'novel') = ?
				  )`, userID, title, comicType,
			); err != nil {
				return err
			}
		}
		return tx.Commit()
	}

	if _, err := tx.Exec(`
		UPDATE "Comic" SET
			"lastReadAt" = NULL,
			"lastReadPage" = 0,
			"totalReadTime" = 0,
			"readingStatus" = ''
		WHERE "id" = ?`, comicID); err != nil {
		return err
	}
	if userID != "" {
		if _, err := tx.Exec(`
			INSERT INTO "UserComicState" (
				"userId", "comicId", "lastReadAt", "lastReadPage",
				"lastReadPositionRatio", "totalReadTime", "readingStatus"
			)
			VALUES (?, ?, NULL, 0, 0, 0, '')
			ON CONFLICT("userId", "comicId") DO UPDATE SET
				"lastReadAt" = NULL,
				"lastReadPage" = 0,
				"lastReadPositionRatio" = 0,
				"totalReadTime" = 0,
				"readingStatus" = ''
		`, userID, comicID); err != nil {
			return err
		}
	}
	return tx.Commit()
}
