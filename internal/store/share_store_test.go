package store

import (
	"testing"
	"time"
)

func TestComicShareLifecycle(t *testing.T) {
	setupTestDB(t)

	// 准备一本漫画与一个用户
	if _, err := DB().Exec(
		`INSERT INTO "Comic" ("id","filename","title","type","libraryId","author") VALUES (?,?,?,?,?,?)`,
		"comic-1", "a.cbz", "测试作品", "comic", "lib-1", "作者A",
	); err != nil {
		t.Fatalf("insert comic: %v", err)
	}
	if _, err := DB().Exec(
		`INSERT INTO "User" ("id","username","password","role") VALUES (?,?,?,?)`,
		"user-1", "alice", "x", "admin",
	); err != nil {
		t.Fatalf("insert user: %v", err)
	}

	// 永久分享（不允许下载）
	s1, err := CreateComicShare("comic-1", "user-1", false, nil)
	if err != nil {
		t.Fatalf("create share: %v", err)
	}
	if s1.ID == "" || s1.ExpiresAt != nil || !s1.Enabled || s1.AllowDownload {
		t.Fatalf("unexpected share: %+v", s1)
	}

	// 带过期时间且允许下载
	exp := time.Now().UTC().Add(time.Hour).Truncate(time.Second)
	s2, err := CreateComicShare("comic-1", "user-1", true, &exp)
	if err != nil {
		t.Fatalf("create expiring share: %v", err)
	}
	if !s2.AllowDownload {
		t.Fatalf("allowDownload not persisted: %+v", s2)
	}

	// GetComicShare 按 token 读取
	got, err := GetComicShare(s1.ID)
	if err != nil || got == nil {
		t.Fatalf("get share: %v", err)
	}
	if got.ComicID != "comic-1" || !got.Enabled || got.AllowDownload || got.ExpiresAt != nil {
		t.Fatalf("unexpected get result: %+v", got)
	}
	if n, _ := GetComicShare("sh_missing"); n != nil {
		t.Fatalf("missing token should return nil, got %+v", n)
	}

	// 列表含联表字段
	list, err := ListComicSharesByComic("comic-1")
	if err != nil || len(list) != 2 {
		t.Fatalf("list by comic: len=%d err=%v", len(list), err)
	}
	if list[0].ComicTitle != "测试作品" || list[0].ComicAuthor != "作者A" || list[0].CreatedByName != "alice" || !list[0].ComicAvailable {
		t.Fatalf("list missing joined info: %+v", list[0])
	}
	// 最新的在前
	if list[0].ID != s2.ID {
		t.Fatalf("expected newest share first, got %s", list[0].ID)
	}

	all, err := ListAllComicShares(100)
	if err != nil || len(all) != 2 {
		t.Fatalf("list all: len=%d err=%v", len(all), err)
	}

	// 记录浏览
	if err := RecordComicShareView(s1.ID); err != nil {
		t.Fatalf("record view: %v", err)
	}
	got, _ = GetComicShare(s1.ID)
	if got.ViewCount != 1 || got.LastViewedAt == nil {
		t.Fatalf("view not recorded: %+v", got)
	}

	// 停用、关闭下载并清空过期时间
	ok, err := UpdateComicShare(s2.ID, false, false, nil)
	if err != nil || !ok {
		t.Fatalf("update share: ok=%v err=%v", ok, err)
	}
	got2, _ := GetComicShare(s2.ID)
	if got2.Enabled || got2.AllowDownload || got2.ExpiresAt != nil {
		t.Fatalf("update not applied: %+v", got2)
	}
	// 再打开下载权限
	ok, err = UpdateComicShare(s2.ID, true, true, nil)
	if err != nil || !ok {
		t.Fatalf("update allowDownload: ok=%v err=%v", ok, err)
	}
	got2, _ = GetComicShare(s2.ID)
	if !got2.Enabled || !got2.AllowDownload {
		t.Fatalf("allowDownload not applied: %+v", got2)
	}

	// 删除单条
	ok, err = DeleteComicShare(s1.ID)
	if err != nil || !ok {
		t.Fatalf("delete share: ok=%v err=%v", ok, err)
	}
	// 按漫画清空剩余
	n, err := DeleteComicSharesByComic("comic-1")
	if err != nil || n != 1 {
		t.Fatalf("delete by comic: n=%d err=%v", n, err)
	}
	if list, _ := ListComicSharesByComic("comic-1"); len(list) != 0 {
		t.Fatalf("expected empty list after delete, got %d", len(list))
	}
}
