package store

import "database/sql"

// GetSeriesBriefByComicID 查询漫画所属系列（系列内的卷在 ComicSeriesItem 中唯一）。
// 未归属任何系列时 found=false。
func GetSeriesBriefByComicID(comicID string) (seriesID, title string, found bool, err error) {
	if comicID == "" {
		return "", "", false, nil
	}
	err = db.QueryRow(`
		SELECT s."id", s."title"
		FROM "ComicSeriesItem" si
		JOIN "ComicSeries" s ON s."id" = si."seriesId"
		WHERE si."comicId" = ?
		LIMIT 1
	`, comicID).Scan(&seriesID, &title)
	if err == sql.ErrNoRows {
		return "", "", false, nil
	}
	if err != nil {
		return "", "", false, err
	}
	return seriesID, title, true, nil
}

// SeriesLocation 是系列转移所需的定位信息。
type SeriesLocation struct {
	ID               string
	LibraryID        string
	RootRelativePath string
	Title            string
	CoverComicID     string
}

// GetSeriesLocation 读取系列的书库归属与根相对路径；不存在返回 (nil, nil)。
func GetSeriesLocation(seriesID string) (*SeriesLocation, error) {
	if seriesID == "" {
		return nil, nil
	}
	var loc SeriesLocation
	err := db.QueryRow(`
		SELECT "id", "libraryId", "rootRelativePath", COALESCE("title", ''), COALESCE("coverComicId", '')
		FROM "ComicSeries" WHERE "id" = ?
	`, seriesID).Scan(&loc.ID, &loc.LibraryID, &loc.RootRelativePath, &loc.Title, &loc.CoverComicID)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &loc, nil
}

// SeriesRootTaken 检查目标书库是否已存在相同 rootRelativePath 的其它系列
// （ComicSeries 有 UNIQUE(libraryId, rootRelativePath) 约束）。
func SeriesRootTaken(libraryID, rootRelativePath, excludeSeriesID string) (bool, error) {
	var id string
	err := db.QueryRow(`
		SELECT "id" FROM "ComicSeries"
		WHERE "libraryId" = ? AND "rootRelativePath" = ? AND "id" <> ?
		LIMIT 1
	`, libraryID, rootRelativePath, excludeSeriesID).Scan(&id)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return true, nil
}
