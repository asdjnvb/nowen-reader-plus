package store

import "strings"

// IsLibraryLocked reports whether the library is marked read-only. Locked
// libraries never have their source files written, moved or deleted.
func IsLibraryLocked(libraryID string) bool {
	if strings.TrimSpace(libraryID) == "" {
		return false
	}
	var locked int
	if err := db.QueryRow(`SELECT COALESCE("locked", 0) FROM "Library" WHERE "id" = ?`, libraryID).Scan(&locked); err != nil {
		return false
	}
	return locked != 0
}

// IsComicLibraryLocked resolves a comic's library and reports its lock state.
func IsComicLibraryLocked(comicID string) bool {
	if strings.TrimSpace(comicID) == "" {
		return false
	}
	var libraryID string
	if err := db.QueryRow(`SELECT "libraryId" FROM "Comic" WHERE "id" = ?`, comicID).Scan(&libraryID); err != nil {
		return false
	}
	return IsLibraryLocked(libraryID)
}
