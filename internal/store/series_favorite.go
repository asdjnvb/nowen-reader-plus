package store

import (
	"database/sql"
	"fmt"
	"strings"
)

// SeriesLibraryID 返回系列所属书库，供收藏操作做书库可见性校验。
func SeriesLibraryID(seriesID string) (string, error) {
	var libraryID string
	err := db.QueryRow(`SELECT "libraryId" FROM "ComicSeries" WHERE "id" = ?`, seriesID).Scan(&libraryID)
	return libraryID, err
}

// ToggleSeriesFavorite 切换整个系列的收藏状态。
//
// 系列在书架上是虚拟条目（id 形如 series-xxx），没有独立的收藏列；收藏状态由
// 其全部卷的收藏状态聚合而来（SeriesSummary.IsFavorite 取 MAX）。因此这里把
// 目标状态批量写到所有卷上：任意一卷已收藏 => 取消全部，否则收藏全部。
// 返回新状态与受影响的卷数；系列不存在或没有任何卷时返回 sql.ErrNoRows。
func ToggleSeriesFavorite(userID, seriesID string) (bool, int, error) {
	stateExpr := `c."isFavorite"`
	stateJoin := ""
	args := []interface{}{seriesID}
	if userID != "" {
		stateExpr = `COALESCE(ucs."isFavorite", 0)`
		stateJoin = `LEFT JOIN "UserComicState" ucs ON ucs."comicId" = si."comicId" AND ucs."userId" = ?`
		args = []interface{}{userID, seriesID}
	}

	rows, err := db.Query(fmt.Sprintf(`
		SELECT si."comicId", %s
		FROM "ComicSeriesItem" si
		JOIN "Comic" c ON c."id" = si."comicId"
		%s
		WHERE si."seriesId" = ?
		ORDER BY si."sortIndex", si."comicId"`, stateExpr, stateJoin), args...)
	if err != nil {
		return false, 0, err
	}
	ids := make([]string, 0, 8)
	currentlyFavorite := false
	for rows.Next() {
		var id string
		var favorite int
		if err := rows.Scan(&id, &favorite); err != nil {
			rows.Close()
			return false, 0, err
		}
		ids = append(ids, id)
		if favorite != 0 {
			currentlyFavorite = true
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return false, 0, err
	}
	rows.Close()
	if len(ids) == 0 {
		return false, 0, sql.ErrNoRows
	}

	newState := !currentlyFavorite
	if userID != "" {
		if _, err := BatchSetFavorite(userID, ids, newState); err != nil {
			return false, 0, err
		}
	} else {
		// 无用户上下文时退回 Comic 表的全局收藏列（与单本 ToggleFavorite 一致）。
		value := 0
		if newState {
			value = 1
		}
		placeholders := make([]string, len(ids))
		updateArgs := make([]interface{}, 0, len(ids)+1)
		updateArgs = append(updateArgs, value)
		for i, id := range ids {
			placeholders[i] = "?"
			updateArgs = append(updateArgs, id)
		}
		if _, err := db.Exec(fmt.Sprintf(`UPDATE "Comic" SET "isFavorite" = ? WHERE "id" IN (%s)`, strings.Join(placeholders, ",")), updateArgs...); err != nil {
			return false, 0, err
		}
	}
	return newState, len(ids), nil
}
