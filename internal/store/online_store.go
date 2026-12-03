package store

import (
	"database/sql"
	"fmt"
	"strings"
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

// SetOnlineComicInLibrary adds or removes an online book from the dedicated
// online shelf. The shadow Comic row must already exist (ensureOnlineComic).
func SetOnlineComicInLibrary(id string, inLibrary bool) error {
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	value := 0
	if inLibrary {
		value = 1
	}
	result, err := db.Exec(`
		UPDATE "Comic"
		SET "inLibrary" = ?, "updatedAt" = CURRENT_TIMESTAMP
		WHERE "id" = ? AND "contentType" = 'online'
	`, value, id)
	if err != nil {
		return err
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if affected == 0 {
		return fmt.Errorf("online comic not found")
	}
	return nil
}

// OnlineComicInLibrary reports whether a specific online book was added to the
// online shelf.
func OnlineComicInLibrary(id string) (bool, error) {
	var inLibrary sql.NullInt64
	err := db.QueryRow(`SELECT "inLibrary" FROM "Comic" WHERE "id" = ? AND "contentType" = 'online'`, id).Scan(&inLibrary)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return inLibrary.Valid && inLibrary.Int64 != 0, nil
}

// OnlineLibraryStatus returns the shelf membership for the requested IDs in
// one query. Unknown IDs are simply absent from the map.
func OnlineLibraryStatus(ids []string) (map[string]bool, error) {
	status := make(map[string]bool, len(ids))
	if len(ids) == 0 {
		return status, nil
	}
	placeholders := make([]string, 0, len(ids))
	args := make([]interface{}, 0, len(ids))
	for _, id := range ids {
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		placeholders = append(placeholders, "?")
		args = append(args, id)
	}
	if len(placeholders) == 0 {
		return status, nil
	}
	rows, err := db.Query(fmt.Sprintf(`
		SELECT "id", "inLibrary" FROM "Comic"
		WHERE "contentType" = 'online' AND "id" IN (%s)
	`, strings.Join(placeholders, ",")), args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var inLibrary sql.NullInt64
		if err := rows.Scan(&id, &inLibrary); err != nil {
			return nil, err
		}
		status[id] = inLibrary.Valid && inLibrary.Int64 != 0
	}
	return status, rows.Err()
}

// CountOnlineLibraryComics returns the number of online books on the shelf.
func CountOnlineLibraryComics() (int, error) {
	var count int
	err := db.QueryRow(`SELECT COUNT(*) FROM "Comic" WHERE "contentType" = 'online' AND "inLibrary" = 1`).Scan(&count)
	return count, err
}
