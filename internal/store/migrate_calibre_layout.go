package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     57,
		Description: "Add layout column to Library for Calibre comic libraries",
		SQL: strings.Join([]string{
			`ALTER TABLE "Library" ADD COLUMN "layout" TEXT NOT NULL DEFAULT 'auto';`,
			`UPDATE "Library" SET "layout" = 'auto' WHERE "layout" IS NULL OR "layout" NOT IN ('auto', 'standard', 'calibre');`,
			`CREATE TRIGGER IF NOT EXISTS "Library_layout_insert_check" BEFORE INSERT ON "Library" WHEN NEW."layout" NOT IN ('auto', 'standard', 'calibre') BEGIN SELECT RAISE(ABORT, 'invalid library layout'); END;`,
			`CREATE TRIGGER IF NOT EXISTS "Library_layout_update_check" BEFORE UPDATE OF "layout" ON "Library" WHEN NEW."layout" NOT IN ('auto', 'standard', 'calibre') BEGIN SELECT RAISE(ABORT, 'invalid library layout'); END;`,
		}, "\n"),
	})
}

func init() {
	Migrations = append(Migrations, Migration{
		Version:     58,
		Description: "Add locked column to Library for read-only (Calibre) libraries",
		SQL:         `ALTER TABLE "Library" ADD COLUMN "locked" BOOLEAN NOT NULL DEFAULT 0;`,
	})
}

func init() {
	Migrations = append(Migrations, Migration{
		Version:     59,
		Description: "Drop auto library layout; legacy auto libraries become standard",
		SQL: strings.Join([]string{
			`DROP TRIGGER IF EXISTS "Library_layout_insert_check";`,
			`DROP TRIGGER IF EXISTS "Library_layout_update_check";`,
			`UPDATE "Library" SET "layout" = 'standard' WHERE COALESCE("layout", '') NOT IN ('standard', 'calibre');`,
			`CREATE TRIGGER IF NOT EXISTS "Library_layout_insert_check" BEFORE INSERT ON "Library" WHEN NEW."layout" NOT IN ('standard', 'calibre') BEGIN SELECT RAISE(ABORT, 'invalid library layout'); END;`,
			`CREATE TRIGGER IF NOT EXISTS "Library_layout_update_check" BEFORE UPDATE OF "layout" ON "Library" WHEN NEW."layout" NOT IN ('standard', 'calibre') BEGIN SELECT RAISE(ABORT, 'invalid library layout'); END;`,
		}, "\n"),
	})
}

// NormalizeLibraryLayout keeps legacy and invalid values usable.
// The removed "auto" layout is treated as "standard" (no auto detection).
func NormalizeLibraryLayout(layout string) string {
	switch strings.ToLower(strings.TrimSpace(layout)) {
	case "calibre":
		return "calibre"
	default:
		return "standard"
	}
}

// IsValidLibraryLayout reports whether the value can be persisted.
func IsValidLibraryLayout(layout string) bool {
	switch strings.ToLower(strings.TrimSpace(layout)) {
	case "standard", "calibre":
		return true
	default:
		return false
	}
}
