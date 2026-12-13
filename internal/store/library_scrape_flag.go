package store

// GetScrapeSkippedLibraryIDs 返回被标记为「跳过元数据刮削」的书库 ID 集合。
//
// 批量/自动刮削在取候选时用它过滤，避免对不需要元数据的书库（例如已经整理好的
// 本地合集）反复发起网络搜索；单本手动刮削不受限制。
func GetScrapeSkippedLibraryIDs() (map[string]bool, error) {
	rows, err := db.Query(`SELECT "id" FROM "Library" WHERE COALESCE("skipScrape", 0) = 1`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	result := make(map[string]bool)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		result[id] = true
	}
	return result, rows.Err()
}
