package store

import (
	"database/sql"
	"fmt"
)

// UpsertOnlineComic creates or refreshes the local shadow row for an online
// book. The row only exists so the reader's progress, bookmark and preference
// tables (which have a foreign key to Comic) can be reused unchanged. It is
// marked with contentType='online' and is excluded from normal shelf queries.
func UpsertOnlineComic(id, title, filename, author, description, coverURL, comicType, sourceName string, pageCount int) error {
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	if comicType != "novel" {
		comicType = "comic"
	}
	_, err := db.Exec(`
		INSERT INTO "Comic" (
			"id", "filename", "title", "titleSortKey", "pageCount", "fileSize",
			"author", "description", "coverImageUrl", "type", "contentType",
			"comicType", "metadataSource", "libraryId", "relativePath", "addedAt", "updatedAt"
		) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, 'online', ?, ?, '', '', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
		ON CONFLICT("id") DO UPDATE SET
			"title" = excluded."title",
			"filename" = excluded."filename",
			"author" = excluded."author",
			"description" = excluded."description",
			"coverImageUrl" = excluded."coverImageUrl",
			"type" = excluded."type",
			"comicType" = excluded."comicType",
			"metadataSource" = excluded."metadataSource",
			"pageCount" = CASE WHEN excluded."pageCount" > 0 THEN excluded."pageCount" ELSE "Comic"."pageCount" END,
			"updatedAt" = CURRENT_TIMESTAMP
	`, id, filename, title, title, pageCount, author, description, coverURL, comicType, comicType, sourceName)
	return err
}

// IsOnlineComic reports whether a comic row is the shadow of an online book.
func IsOnlineComic(id string) (bool, error) {
	var contentType sql.NullString
	err := db.QueryRow(`SELECT "contentType" FROM "Comic" WHERE "id" = ?`, id).Scan(&contentType)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return contentType.Valid && contentType.String == "online", nil
}
