package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     60,
		Description: "Rebuild series projection for Calibre standalone comics",
		SQL: strings.Join([]string{
			`DROP TRIGGER IF EXISTS series_source_library_update;`,
			`CREATE TRIGGER series_source_library_update AFTER UPDATE OF "id", "type", "enabled", "seriesDepth", "editionMergeScope", "layout" ON "Library" WHEN OLD."id" IS NOT NEW."id" OR OLD."type" IS NOT NEW."type" OR OLD."enabled" IS NOT NEW."enabled" OR OLD."seriesDepth" IS NOT NEW."seriesDepth" OR OLD."editionMergeScope" IS NOT NEW."editionMergeScope" OR OLD."layout" IS NOT NEW."layout" BEGIN UPDATE "ComicSeriesSourceRevision" SET "revision" = "revision" + 1 WHERE "id" = 1; END;`,
			`UPDATE "ComicSeriesSourceRevision" SET "revision" = "revision" + 1 WHERE "id" = 1;`,
		}, "\n"),
	})
}
