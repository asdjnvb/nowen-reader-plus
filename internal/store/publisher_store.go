package store

import (
	"database/sql"
	"strings"
)

// PublisherItem 表示一个「原作」值及其作品数量。
// 原作在库里没有独立表，存于 Comic."publisher"（来自 ComicInfo.xml 的 Publisher）。
type PublisherItem struct {
	ID    int    `json:"id"`
	Name  string `json:"name"`
	Count int    `json:"count"`
}

// GetAllPublishers 返回所有非空原作及命中作品数，按名称排序。
func GetAllPublishers() ([]PublisherItem, error) {
	rows, err := db.Query(`
		SELECT TRIM("publisher") AS "name", COUNT(*) AS "count"
		FROM "Comic"
		WHERE TRIM(COALESCE("publisher", '')) <> ''
		GROUP BY TRIM("publisher")
		ORDER BY "name" COLLATE NOCASE ASC
	`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	items := make([]PublisherItem, 0, 32)
	id := 0
	for rows.Next() {
		var item PublisherItem
		if err := rows.Scan(&item.Name, &item.Count); err != nil {
			continue
		}
		id++
		item.ID = id
		items = append(items, item)
	}
	return items, rows.Err()
}

// RenamePublisher 把原作旧名批量改为新名。
// 若新名已存在则合并（两批作品都归到新名）。
func RenamePublisher(oldName, newName string) error {
	oldName = strings.TrimSpace(oldName)
	newName = strings.TrimSpace(newName)
	if oldName == "" || newName == "" || oldName == newName {
		return nil
	}
	_, err := db.Exec(`UPDATE "Comic" SET "publisher" = ? WHERE TRIM("publisher") = ?`, newName, oldName)
	return err
}

// DeletePublisher 删除原作：把该原作名下所有作品的 publisher 清空。
func DeletePublisher(name string) error {
	_, err := db.Exec(`UPDATE "Comic" SET "publisher" = '' WHERE TRIM("publisher") = ?`, strings.TrimSpace(name))
	return err
}

// MergePublishers 把多个原作合并到目标名。
func MergePublishers(sourceNames []string, targetName string) error {
	targetName = strings.TrimSpace(targetName)
	if targetName == "" {
		return nil
	}
	return runWriteTx("merge-publishers", func(tx *sql.Tx) error {
		for _, src := range sourceNames {
			src = strings.TrimSpace(src)
			if src == "" || src == targetName {
				continue
			}
			if _, err := tx.Exec(`UPDATE "Comic" SET "publisher" = ? WHERE TRIM("publisher") = ?`, targetName, src); err != nil {
				return err
			}
		}
		return nil
	})
}
