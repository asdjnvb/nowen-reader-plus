package store

func init() {
	Migrations = append(Migrations, Migration{
		Version:     65,
		Description: "Add skipScrape flag to Library (exclude library from batch/auto metadata scraping)",
		SQL:         `ALTER TABLE "Library" ADD COLUMN "skipScrape" BOOLEAN NOT NULL DEFAULT 0;`,
	})
}
