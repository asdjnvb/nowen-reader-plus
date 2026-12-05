package store

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"strings"
)

// UpsertOnlineComic creates or refreshes the local shadow row for an online
// book. The row only exists so the reader's progress, bookmark and preference
// tables (which have a foreign key to Comic) can be reused unchanged. It is
// marked with contentType='online' and is excluded from normal shelf queries.
func UpsertOnlineComic(id, title, filename, author, description, coverURL, comicType, sourceName string, pageCount int) error {
	if db == nil {
		return errStoreClosed
	}
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	if comicType != "novel" {
		comicType = "comic"
	}
	_, err := writerDB().Exec(`
		INSERT INTO "Comic" (
			"id", "filename", "title", "titleSortKey", "pageCount", "fileSize",
			"author", "description", "coverImageUrl", "type", "contentType",
			"comicType", "metadataSource", "libraryId", "relativePath", "addedAt", "updatedAt"
		) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, 'online', ?, ?, '', '', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
		ON CONFLICT("id") DO UPDATE SET
			"title" = CASE WHEN excluded."title" != '' THEN excluded."title" ELSE "Comic"."title" END,
			"filename" = CASE WHEN excluded."filename" != '' THEN excluded."filename" ELSE "Comic"."filename" END,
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
	if db == nil {
		return false, errStoreClosed
	}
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
	if db == nil {
		return errStoreClosed
	}
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	value := 0
	if inLibrary {
		value = 1
	}
	result, err := writerDB().Exec(`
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
	if db == nil {
		return false, errStoreClosed
	}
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
	if db == nil {
		return nil, errStoreClosed
	}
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
	if db == nil {
		return 0, errStoreClosed
	}
	var count int
	err := db.QueryRow(`SELECT COUNT(*) FROM "Comic" WHERE "contentType" = 'online' AND "inLibrary" = 1 AND "comicType" != 'comic'`).Scan(&count)
	return count, err
}

// OnlineMeta is the cached snapshot of an online book's upstream metadata.
// It is stored as JSON so the shelf can keep showing a title, author and
// synopsis when the source site is slow, rate-limited or temporarily down.
type OnlineMeta struct {
	InstanceID    string   `json:"instanceId,omitempty"`
	InstanceName  string   `json:"instanceName,omitempty"`
	Ref           string   `json:"ref,omitempty"`
	Title         string   `json:"title,omitempty"`
	Author        string   `json:"author,omitempty"`
	Description   string   `json:"description,omitempty"`
	CoverURL      string   `json:"coverUrl,omitempty"`
	Type          string   `json:"type,omitempty"`
	Tags          []string `json:"tags,omitempty"`
	Status        string   `json:"status,omitempty"`
	WordCount     string   `json:"wordCount,omitempty"`
	LatestChapter string   `json:"latestChapter,omitempty"`
	ChapterCount  int      `json:"chapterCount,omitempty"`
	CachedAt      string   `json:"cachedAt,omitempty"`
	CoverCached   bool     `json:"coverCached,omitempty"`
}

// SaveOnlineMeta stores the metadata snapshot for an online book.
func SaveOnlineMeta(id string, meta OnlineMeta) error {
	if db == nil {
		return errStoreClosed
	}
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	data, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	_, err = writerDB().Exec(`
		UPDATE "Comic" SET "onlineMeta" = ?, "updatedAt" = CURRENT_TIMESTAMP
		WHERE "id" = ? AND "contentType" = 'online'
	`, string(data), id)
	return err
}

// LoadOnlineMeta reads the cached metadata snapshot, returning nil when the
// book has never been cached.
func LoadOnlineMeta(id string) (*OnlineMeta, error) {
	if db == nil {
		return nil, errStoreClosed
	}
	var raw sql.NullString
	err := db.QueryRow(`SELECT "onlineMeta" FROM "Comic" WHERE "id" = ?`, id).Scan(&raw)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !raw.Valid || strings.TrimSpace(raw.String) == "" {
		return nil, nil
	}
	var meta OnlineMeta
	if err := json.Unmarshal([]byte(raw.String), &meta); err != nil {
		return nil, nil
	}
	return &meta, nil
}

// UpdateOnlineComicDetails refreshes the shelf-visible fields of an online
// book from a freshly fetched snapshot.
func UpdateOnlineComicDetails(id, title, author, description, coverURL string, pageCount int) error {
	if db == nil {
		return errStoreClosed
	}
	if id == "" {
		return fmt.Errorf("online comic id is required")
	}
	// The shelf row keeps a filename alongside the title, and a corrected title
	// must not leave the old (wrong) name sitting in it.
	filename := ""
	if title != "" {
		filename = title
		if runes := []rune(filename); len(runes) > 120 {
			filename = string(runes[:120])
		}
	}
	_, err := writerDB().Exec(`
		UPDATE "Comic" SET
			"title" = CASE WHEN ? != '' THEN ? ELSE "title" END,
			"filename" = CASE WHEN ? != '' THEN ? ELSE "filename" END,
			"author" = CASE WHEN ? != '' THEN ? ELSE "author" END,
			"description" = CASE WHEN ? != '' THEN ? ELSE "description" END,
			"coverImageUrl" = CASE WHEN ? != '' THEN ? ELSE "coverImageUrl" END,
			"pageCount" = CASE WHEN ? > 0 THEN ? ELSE "pageCount" END,
			"updatedAt" = CURRENT_TIMESTAMP
		WHERE "id" = ? AND "contentType" = 'online'
	`, title, title, filename, filename, author, author, description, description, coverURL, coverURL, pageCount, pageCount, id)
	return err
}
