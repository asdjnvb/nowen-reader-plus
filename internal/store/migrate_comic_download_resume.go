package store

func init() {
	Migrations = append(Migrations, Migration{
		Version:     70,
		Description: "Add stagingPath to ComicDownloadJob for resumable downloads",
		SQL:         `ALTER TABLE "ComicDownloadJob" ADD COLUMN "stagingPath" TEXT NOT NULL DEFAULT '';`,
	})
}
