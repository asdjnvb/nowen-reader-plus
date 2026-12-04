package store

import "database/sql"

// GetAppSetting 读取应用级配置；不存在时返回空字符串。
func GetAppSetting(key string) (string, error) {
	var value string
	err := db.QueryRow(`SELECT "value" FROM "AppSetting" WHERE "key" = ?`, key).Scan(&value)
	if err == sql.ErrNoRows {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return value, nil
}

// SetAppSetting 写入（或覆盖）应用级配置。
func SetAppSetting(key, value string) error {
	_, err := db.Exec(`
		INSERT INTO "AppSetting" ("key", "value", "updatedAt")
		VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT("key") DO UPDATE SET "value" = excluded."value", "updatedAt" = CURRENT_TIMESTAMP
	`, key, value)
	return err
}

// appSettingCategoriesSeeded 记录默认分类是否已经播种过。
// 一旦播种过，即使分类被全部删除，也不会再自动补回默认分类。
const appSettingCategoriesSeeded = "categories.seeded"
