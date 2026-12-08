package store

import "strings"

func init() {
	Migrations = append(Migrations, Migration{
		Version:     61,
		Description: "Add covering index for library-scoped shelf and facet queries",
		SQL: strings.Join([]string{
			// 书库范围查询（列表计数、筛选行 facets 的 base CTE）只需要
			// libraryId / contentType / id / publisher 四列。没有覆盖索引时
			// 每行都要回表，11600 本的 Calibre 书库上 facets 要 0.65s；
			// 覆盖后同一查询降到 0.17s，列表 seriesView 也由 0.32s 降到 0.14s。
			`CREATE INDEX IF NOT EXISTS "Comic_lib_content_publisher_idx" ON "Comic"("libraryId", "contentType", "id", "publisher");`,
		}, "\n"),
	})
}
