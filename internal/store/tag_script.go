package store

import (
	"fmt"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/textconv"
)

// TagScriptResult 描述一次「既有标签繁简转换」的结果。
type TagScriptResult struct {
	Mode    string   `json:"mode"`
	Total   int      `json:"total"`
	Renamed int      `json:"renamed"`
	Merged  int      `json:"merged"`
	Genres  int      `json:"genres"`
	Failed  int      `json:"failed"`
	Samples []string `json:"samples,omitempty"`
}

// normalizeTagName 按站点配置的「标签繁简」处理入库的标签名。
//
// 只影响写入数据库的字符串：配置为 off 时原样返回；否则繁体（或简体）标签
// 在入库前就被转换，避免同一份书库里「歷史」和「历史」分成两个标签。
func normalizeTagName(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		return ""
	}
	mode := textconv.ParseMode(config.GetTagScript())
	if mode == textconv.ModeOff {
		return name
	}
	converted := textconv.Convert(name, mode)
	if converted == "" {
		return name
	}
	return converted
}

// NormalizeTagScript 按站点「标签繁简」配置转换一段文本的字形。
//
// 与 normalizeTagName 同源，供 service 层处理 genre 这类「标签式」字段时复用：
// 配置为 off 时原样返回，否则按配置方向转换。
func NormalizeTagScript(text string) string {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return text
	}
	mode := textconv.ParseMode(config.GetTagScript())
	if mode == textconv.ModeOff {
		return trimmed
	}
	if converted := textconv.Convert(trimmed, mode); converted != "" {
		return converted
	}
	return trimmed
}

// normalizeTagNames 批量归一化并去重（保持原顺序）。
func normalizeTagNames(names []string) []string {
	if len(names) == 0 {
		return names
	}
	out := make([]string, 0, len(names))
	seen := make(map[string]bool, len(names))
	for _, raw := range names {
		name := normalizeTagName(raw)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		out = append(out, name)
	}
	return out
}

// ConvertTagScript 把库里已有的标签按指定方向批量转换（不改书，只改标签名）。
//
// 目标名已存在时由 RenameTag 自动合并关联，所以「歷史」会并进「历史」，
// 不会留下两个同名标签。漫画与合集的「类型」（genre）与标签同源，
// 这里一并按同一方向刷一遍，避免出现「标签是简体、类型还是繁体」。
func ConvertTagScript(mode string) (TagScriptResult, error) {
	m := textconv.ParseMode(mode)
	res := TagScriptResult{Mode: string(m)}
	if m == textconv.ModeOff {
		return res, nil
	}
	if db == nil {
		return res, errStoreClosed
	}

	tags, err := GetAllTags()
	if err != nil {
		return res, err
	}
	res.Total = len(tags)

	existing := make(map[string]bool, len(tags))
	for _, t := range tags {
		existing[t.Name] = true
	}

	for _, t := range tags {
		converted := textconv.Convert(t.Name, m)
		if converted == "" || converted == t.Name {
			continue
		}
		if err := RenameTag(t.Name, converted); err != nil {
			res.Failed++
			continue
		}
		res.Renamed++
		if existing[converted] {
			res.Merged++
		}
		if len(res.Samples) < 12 {
			res.Samples = append(res.Samples, t.Name+"→"+converted)
		}
		delete(existing, t.Name)
		existing[converted] = true
	}

	if fixed, genreErr := convertGenreScript(m); genreErr != nil {
		res.Failed++
	} else {
		res.Genres = fixed
	}
	return res, nil
}

// convertGenreScript 把 Comic 与 ComicGroup 的 genre 字段按同一方向转换字形。
//
// genre 是逗号分隔的一整串，与标签同源（都来自刮削），但不进 Tag 表，
// 所以必须单独刷一遍；转换只换字形，不重排、不去重，保持原有顺序与分隔符。
func convertGenreScript(m textconv.Mode) (int, error) {
	if m == textconv.ModeOff || db == nil {
		return 0, nil
	}

	type genreRow struct {
		table string
		id    string
		genre string
	}

	// 先收集再更新：SQLite 单连接下边遍历边写会导致游标失效。
	var items []genreRow
	for _, table := range []string{"Comic", "ComicGroup"} {
		query := fmt.Sprintf(`SELECT "id", COALESCE("genre", '') FROM "%s" WHERE COALESCE("genre", '') <> ''`, table)
		rows, err := db.Query(query)
		if err != nil {
			return 0, err
		}
		for rows.Next() {
			var id, genre string
			if scanErr := rows.Scan(&id, &genre); scanErr != nil {
				continue
			}
			items = append(items, genreRow{table: table, id: id, genre: genre})
		}
		rows.Close()
	}

	now := time.Now().UTC()
	fixed := 0
	for _, it := range items {
		converted := textconv.Convert(it.genre, m)
		if converted == "" || converted == it.genre {
			continue
		}
		update := fmt.Sprintf(`UPDATE "%s" SET "genre" = ?, "updatedAt" = ? WHERE "id" = ?`, it.table)
		if _, err := db.Exec(update, converted, now, it.id); err != nil {
			continue
		}
		fixed++
	}
	return fixed, nil
}
