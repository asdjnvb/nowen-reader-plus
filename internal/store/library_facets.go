package store


// FacetItem 是筛选维度里的一个可选项。
type FacetItem struct {
	Name  string `json:"name"`
	Count int    `json:"count"`
	Color string `json:"color,omitempty"`
}

// LibraryFacets 是书库筛选行需要的可选值集合。
type LibraryFacets struct {
	Tags       []FacetItem `json:"tags"`
	Publishers []FacetItem `json:"publishers"`
}

// facetBaseSQL 用与列表查询完全相同的过滤条件构造一个「命中作品」的 CTE。
// 这样分类/标签/原作的候选值口径与书库列表一致，不会出现「筛选项有、点开为空」。
func facetBaseSQL(opts ComicListOptions) (string, []interface{}) {
	// 书库是目录折叠视图，系列上的标签/分类同样算作作品属性。
	opts.MatchSeriesTags = true
	opts.MatchSeriesCategories = true
	joinClause, whereClause, joinArgs, args := comicListFilter(opts)
	allArgs := make([]interface{}, 0, len(joinArgs)+len(args))
	allArgs = append(allArgs, joinArgs...)
	allArgs = append(allArgs, args...)
	return `WITH base AS (
		SELECT c."id" AS "id", c."libraryId" AS "libraryId", c."publisher" AS "publisher"
		FROM "Comic" c ` + joinClause + ` ` + whereClause + `
	)`, allArgs
}

// facetTags 返回 base 范围内作品用到的标签及命中作品数。
// 标签来源与列表筛选一致：作品自身的标签，外加作品所属目录的标签。
func facetTags(opts ComicListOptions) ([]FacetItem, error) {
	baseSQL, args := facetBaseSQL(opts)
	rows, err := db.Query(baseSQL+`
		SELECT x."name" AS "name", COALESCE(MAX(x."color"), '') AS "color", COUNT(DISTINCT x."comicId") AS "count"
		FROM (
			SELECT t."name" AS "name", t."color" AS "color", ct."comicId" AS "comicId"
			FROM "ComicTag" ct
			JOIN "Tag" t ON t."id" = ct."tagId"
			JOIN base b ON b."id" = ct."comicId"
			UNION ALL
			SELECT t."name" AS "name", t."color" AS "color", si."comicId" AS "comicId"
			FROM base b
			JOIN "ComicSeriesItem" si ON si."comicId" = b."id"
			JOIN "ComicSeries" s ON s."id" = si."seriesId" AND s."libraryId" = b."libraryId"
			JOIN "ComicSeriesTag" st ON st."seriesId" = s."id"
			JOIN "Tag" t ON t."id" = st."tagId"
		) x
		GROUP BY x."name"
		ORDER BY "count" DESC, x."name" COLLATE NOCASE
	`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	items := make([]FacetItem, 0, 64)
	for rows.Next() {
		var item FacetItem
		if err := rows.Scan(&item.Name, &item.Color, &item.Count); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

// facetPublishers 返回 base 范围内非空的「原作」值及命中作品数。
func facetPublishers(opts ComicListOptions) ([]FacetItem, error) {
	baseSQL, args := facetBaseSQL(opts)
	rows, err := db.Query(baseSQL+`
		SELECT TRIM(base."publisher") AS "name", COUNT(DISTINCT base."id") AS "count"
		FROM base
		WHERE TRIM(COALESCE(base."publisher", '')) <> ''
		GROUP BY TRIM(base."publisher")
		ORDER BY "count" DESC, "name" COLLATE NOCASE
	`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	items := make([]FacetItem, 0, 32)
	for rows.Next() {
		var item FacetItem
		if err := rows.Scan(&item.Name, &item.Count); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

// GetLibraryFacets 计算「分类 / 标签 / 原作」三个筛选维度的可选项。
//
// 三个维度互相约束，但每个维度都不受自身已选值约束：选了标签后仍能看到其它
// 标签（否则无法把筛选替换成另一个标签），选了原作后仍能换成另一个原作。
func GetLibraryFacets(opts ComicListOptions) (*LibraryFacets, error) {
	tagOpts := opts
	tagOpts.Tags = nil
	tags, err := facetTags(tagOpts)
	if err != nil {
		return nil, err
	}

	pubOpts := opts
	pubOpts.Publisher = ""
	publishers, err := facetPublishers(pubOpts)
	if err != nil {
		return nil, err
	}

	return &LibraryFacets{Tags: tags, Publishers: publishers}, nil
}
