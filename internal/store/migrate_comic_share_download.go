package store

func init() {
	Migrations = append(Migrations, Migration{
		Version:     67,
		Description: "Add allowDownload option to ComicShare (share links may optionally allow original file download)",
		SQL:         `ALTER TABLE "ComicShare" ADD COLUMN "allowDownload" BOOLEAN NOT NULL DEFAULT 0;`,
	})
}
