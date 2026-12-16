package store

func init() {
	Migrations = append(Migrations, Migration{
		Version:     68,
		Description: "Add seriesId to ComicShare for read-only series share links",
		SQL: `ALTER TABLE "ComicShare" ADD COLUMN "seriesId" TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS "ComicShare_seriesId_idx" ON "ComicShare"("seriesId");`,
	})
}
