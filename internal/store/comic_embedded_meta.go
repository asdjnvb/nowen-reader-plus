package store

import (
	"fmt"
	"strings"
)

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

// EmbeddedMetaCandidate 是「已入库但还没有内嵌元数据来源」的作品，
// 用于启动时的一次性回填。
type EmbeddedMetaCandidate struct {
	ID        string
	Filename  string
	LibraryID string
}

// ListComicsMissingEmbeddedMetadata 列出 metadataSource 为空、且文件仍是压缩包/epub 的作品。
// 图片文件夹条目的 filename 以 "/" 结尾，在线书籍以 "online:" 开头，两者直接排除。
func ListComicsMissingEmbeddedMetadata() ([]EmbeddedMetaCandidate, error) {
	rows, err := db.Query(`
		SELECT "id", "filename", COALESCE("libraryId", '')
		FROM "Comic"
		WHERE TRIM(COALESCE("metadataSource", '')) = ''
		  AND "filename" NOT LIKE 'online:%'
		  AND "filename" NOT LIKE '%/'
		  AND "missingSince" IS NULL
		ORDER BY "addedAt" DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []EmbeddedMetaCandidate
	for rows.Next() {
		var c EmbeddedMetaCandidate
		if err := rows.Scan(&c.ID, &c.Filename, &c.LibraryID); err != nil {
			continue
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// FillEmbeddedComicMetadataMissingFields 回填历史作品的内嵌元数据：
// 只填补当前为空的字段，绝不覆盖已有内容，也不改标题（标题是用户可能已经整理过的）。
// 返回是否发生了实际写入。
func FillEmbeddedComicMetadataMissingFields(comicID string, m EmbeddedComicMetadata) (bool, error) {
	if strings.TrimSpace(comicID) == "" {
		return false, nil
	}
	sets := make([]string, 0, 8)
	args := make([]interface{}, 0, 9)

	addIfEmpty := func(column, value string) {
		if strings.TrimSpace(value) == "" {
			return
		}
		sets = append(sets, fmt.Sprintf(
			`"%s" = CASE WHEN TRIM(COALESCE("%s", '')) = '' THEN ? ELSE "%s" END`,
			column, column, column))
		args = append(args, value)
	}

	addIfEmpty("author", m.Author)
	addIfEmpty("publisher", m.Publisher)
	addIfEmpty("description", m.Description)
	addIfEmpty("language", m.Language)
	addIfEmpty("genre", m.Genre)
	addIfEmpty("metadataSource", m.Source)
	if m.Year != nil && *m.Year > 0 {
		sets = append(sets, `"year" = CASE WHEN COALESCE("year", 0) = 0 THEN ? ELSE "year" END`)
		args = append(args, *m.Year)
	}
	if len(sets) == 0 {
		return false, nil
	}
	sets = append(sets, `"updatedAt" = CURRENT_TIMESTAMP`)
	args = append(args, comicID)

	res, err := db.Exec(`UPDATE "Comic" SET `+strings.Join(sets, ", ")+` WHERE "id" = ?`, args...)
	if err != nil {
		return false, err
	}
	affected, _ := res.RowsAffected()
	return affected > 0, nil
}
