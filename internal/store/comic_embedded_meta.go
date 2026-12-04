package store

import "strings"

// EmbeddedComicMetadata 是从文件内嵌元数据（zip/cbz 的 ComicInfo.xml、epub 的 OPF）
// 读到的信息，用于入库时一次性写入 Comic 行。
type EmbeddedComicMetadata struct {
	Title       string
	Author      string
	Publisher   string
	Description string
	Language    string
	Genre       string
	Year        *int
	Source      string // comicinfo / epub_opf
}

// ApplyEmbeddedComicMetadata 把内嵌元数据写入刚入库的作品。
// 只覆盖有值的字段，空值不覆盖已有内容；标题变更会由触发器重算 titleSortKey。
func ApplyEmbeddedComicMetadata(comicID string, m EmbeddedComicMetadata) error {
	if strings.TrimSpace(comicID) == "" {
		return nil
	}
	sets := make([]string, 0, 8)
	args := make([]interface{}, 0, 9)

	add := func(column, value string) {
		if strings.TrimSpace(value) == "" {
			return
		}
		sets = append(sets, `"`+column+`" = ?`)
		args = append(args, value)
	}

	add("title", m.Title)
	add("author", m.Author)
	add("publisher", m.Publisher)
	add("description", m.Description)
	add("language", m.Language)
	add("genre", m.Genre)
	add("metadataSource", m.Source)
	if m.Year != nil && *m.Year > 0 {
		sets = append(sets, `"year" = ?`)
		args = append(args, *m.Year)
	}

	// 标题换成元数据标题时，顺手清掉靠文件名算出来的 sort key，让触发器重算
	if strings.TrimSpace(m.Title) != "" {
		sets = append(sets, `"titleSortKey" = ''`)
	}

	if len(sets) == 0 {
		return nil
	}
	sets = append(sets, `"updatedAt" = CURRENT_TIMESTAMP`)
	args = append(args, comicID)

	_, err := db.Exec(`UPDATE "Comic" SET `+strings.Join(sets, ", ")+` WHERE "id" = ?`, args...)
	return err
}
