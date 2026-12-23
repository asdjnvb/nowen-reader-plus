package store

import (
	"database/sql"
	"fmt"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/model"
)

// NamingComicInfo 是命名规则引擎需要的 Comic 最小字段集。
type NamingComicInfo struct {
	ID             string
	Filename       string
	Title          string
	LibraryID      string
	MetadataSource string
}

// GetComicsForNaming 按 ID 批量取命名所需字段（分批，避免 IN 参数过多）。
func GetComicsForNaming(ids []string) (map[string]NamingComicInfo, error) {
	result := make(map[string]NamingComicInfo, len(ids))
	const batchSize = 500
	for i := 0; i < len(ids); i += batchSize {
		end := i + batchSize
		if end > len(ids) {
			end = len(ids)
		}
		batch := ids[i:end]
		placeholders := make([]string, len(batch))
		args := make([]interface{}, len(batch))
		for j, id := range batch {
			placeholders[j] = "?"
			args[j] = id
		}
		rows, err := db.Query(
			fmt.Sprintf(`SELECT "id", "filename", "title", COALESCE("libraryId", ''), COALESCE("metadataSource", '') FROM "Comic" WHERE "id" IN (%s)`, strings.Join(placeholders, ",")),
			args...,
		)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var info NamingComicInfo
			if rows.Scan(&info.ID, &info.Filename, &info.Title, &info.LibraryID, &info.MetadataSource) == nil {
				result[info.ID] = info
			}
		}
		rows.Close()
	}
	return result, nil
}

// GetLibraryNamingRule 返回某书库的命名规则；未配置时返回 nil。
func GetLibraryNamingRule(libraryID string) (*model.LibraryNamingRule, error) {
	var rule model.LibraryNamingRule
	var enabled, translate int
	err := db.QueryRow(`SELECT "enabled", "stripPrefixRegex", "stripSuffixRegex", "translateTitle"
		FROM "LibraryNamingRule" WHERE "libraryId" = ?`, libraryID).Scan(
		&enabled, &rule.StripPrefixRegex, &rule.StripSuffixRegex, &translate,
	)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	rule.Enabled = enabled != 0
	rule.TranslateTitle = translate != 0
	return &rule, nil
}

// GetLibraryNamingRules 批量返回所有书库的命名规则（libraryId -> rule）。
func GetLibraryNamingRules() (map[string]*model.LibraryNamingRule, error) {
	rows, err := db.Query(`SELECT "libraryId", "enabled", "stripPrefixRegex", "stripSuffixRegex", "translateTitle"
		FROM "LibraryNamingRule"`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := make(map[string]*model.LibraryNamingRule)
	for rows.Next() {
		var id string
		var rule model.LibraryNamingRule
		var enabled, translate int
		if err := rows.Scan(&id, &enabled, &rule.StripPrefixRegex, &rule.StripSuffixRegex, &translate); err != nil {
			continue
		}
		rule.Enabled = enabled != 0
		rule.TranslateTitle = translate != 0
		result[id] = &rule
	}
	return result, rows.Err()
}

// SetLibraryNamingRule 新增或更新某书库的命名规则。传 nil 表示删除配置（恢复默认全关）。
func SetLibraryNamingRule(libraryID string, rule *model.LibraryNamingRule) error {
	if rule == nil {
		_, err := db.Exec(`DELETE FROM "LibraryNamingRule" WHERE "libraryId" = ?`, libraryID)
		return err
	}
	_, err := db.Exec(`INSERT INTO "LibraryNamingRule"
		("libraryId", "enabled", "stripPrefixRegex", "stripSuffixRegex", "translateTitle", "updatedAt")
		VALUES (?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT("libraryId") DO UPDATE SET
			"enabled" = excluded."enabled",
			"stripPrefixRegex" = excluded."stripPrefixRegex",
			"stripSuffixRegex" = excluded."stripSuffixRegex",
			"translateTitle" = excluded."translateTitle",
			"updatedAt" = CURRENT_TIMESTAMP`,
		libraryID, boolToInt(rule.Enabled), strings.TrimSpace(rule.StripPrefixRegex),
		strings.TrimSpace(rule.StripSuffixRegex), boolToInt(rule.TranslateTitle),
	)
	return err
}
