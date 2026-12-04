package store

import "strings"

// BackfillGenreTags writes every comic's genre tokens into its tags.
//
// Genres are edited as metadata but behave as tags on the shelf, so rows saved
// before the genre↔tag sync existed are filled in here. The operation is
// idempotent and additive: it only adds missing tags and never removes tags the
// user added by hand.
func BackfillGenreTags() (int, error) {
	rows, err := db.Query(`SELECT "id", "genre" FROM "Comic" WHERE "genre" IS NOT NULL AND TRIM("genre") <> ''`)
	if err != nil {
		return 0, err
	}
	type genreRow struct {
		id    string
		genre string
	}
	var pending []genreRow
	for rows.Next() {
		var row genreRow
		if err := rows.Scan(&row.id, &row.genre); err != nil {
			rows.Close()
			return 0, err
		}
		pending = append(pending, row)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return 0, err
	}
	rows.Close()

	updated := 0
	for _, row := range pending {
		names := splitGenreNames(strings.TrimSpace(row.genre))
		if len(names) == 0 {
			continue
		}
		if err := AddTagsToComic(row.id, names); err != nil {
			return updated, err
		}
		updated++
	}
	return updated, nil
}
