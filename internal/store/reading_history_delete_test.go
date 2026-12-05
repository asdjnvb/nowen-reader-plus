package store

import "testing"

// ensureTestUser 插入 UserComicState 前置的用户行（UserComicState.userId 有外键）。
func ensureTestUser(t *testing.T, userID string) {
	t.Helper()
	if _, err := db.Exec(`
		INSERT INTO "User" ("id", "username", "password", "role") VALUES (?, ?, 'x', 'user')`,
		userID, userID); err != nil {
		t.Fatalf("insert user failed: %v", err)
	}
}

func TestClearReadingHistoryEntryResetsProgress(t *testing.T) {
	setupTestDB(t)
	ensureTestUser(t, "u-1")

	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "relativePath", "lastReadPage", "lastReadAt", "totalReadTime", "readingStatus")
		VALUES ('c-local', 'a.cbz', '本地书', 'comic', 'lib-1', 'a.cbz', 10, '2026-12-05 10:00:00', 3600, 'finished')`); err != nil {
		t.Fatalf("insert comic failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "UserComicState" ("userId", "comicId", "lastReadPage", "lastReadAt", "totalReadTime", "readingStatus")
		VALUES ('u-1', 'c-local', 10, '2026-12-05 10:00:00', 3600, 'finished')`); err != nil {
		t.Fatalf("insert user state failed: %v", err)
	}

	if err := ClearReadingHistoryEntry("u-1", "c-local"); err != nil {
		t.Fatalf("ClearReadingHistoryEntry failed: %v", err)
	}

	var lastReadPage, totalReadTime int
	var lastReadAt *string
	var readingStatus string
	if err := db.QueryRow(`
		SELECT COALESCE("lastReadPage", 0), "lastReadAt", COALESCE("totalReadTime", 0), COALESCE("readingStatus", '')
		FROM "Comic" WHERE "id" = 'c-local'`,
	).Scan(&lastReadPage, &lastReadAt, &totalReadTime, &readingStatus); err != nil {
		t.Fatalf("query comic failed: %v", err)
	}
	if lastReadAt != nil {
		t.Fatalf("Comic.lastReadAt should be cleared, got %v", *lastReadAt)
	}
	if lastReadPage != 0 || totalReadTime != 0 || readingStatus != "" {
		t.Fatalf("Comic progress should be reset, got page=%d time=%d status=%q", lastReadPage, totalReadTime, readingStatus)
	}

	var stateLastReadAt *string
	var statePage, stateTime int
	var stateStatus string
	if err := db.QueryRow(`
		SELECT "lastReadAt", COALESCE("lastReadPage", 0), COALESCE("totalReadTime", 0), COALESCE("readingStatus", '')
		FROM "UserComicState" WHERE "userId" = 'u-1' AND "comicId" = 'c-local'`,
	).Scan(&stateLastReadAt, &statePage, &stateTime, &stateStatus); err != nil {
		t.Fatalf("query user state failed: %v", err)
	}
	if stateLastReadAt != nil || statePage != 0 || stateTime != 0 || stateStatus != "" {
		t.Fatalf("UserComicState should be reset, got at=%v page=%d time=%d status=%q",
			stateLastReadAt, statePage, stateTime, stateStatus)
	}
}

func TestClearReadingHistoryEntryOnlineClearsSiblingSources(t *testing.T) {
	setupTestDB(t)
	ensureTestUser(t, "u-1")

	// 同一本在线书换源后留下两个虚拟 ID，另有一本不同的在线书。
	if _, err := db.Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "contentType", "lastReadAt")
		VALUES ('online:inst-a:aaa', '赘婿', '赘婿', 'novel', 'online', '2026-12-05 10:00:00'),
		       ('online:inst-b:bbb', '赘婿', '赘婿', 'novel', 'online', '2026-12-04 09:00:00'),
		       ('online:inst-a:ccc', '剑来', '剑来', 'novel', 'online', '2026-12-03 08:00:00')`); err != nil {
		t.Fatalf("insert online comics failed: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO "UserComicState" ("userId", "comicId", "lastReadAt")
		VALUES ('u-1', 'online:inst-a:aaa', '2026-12-05 10:00:00'),
		       ('u-1', 'online:inst-a:ccc', '2026-12-03 08:00:00')`); err != nil {
		t.Fatalf("insert online user state failed: %v", err)
	}

	if err := ClearReadingHistoryEntry("u-1", "online:inst-a:aaa"); err != nil {
		t.Fatalf("ClearReadingHistoryEntry failed: %v", err)
	}

	var remaining int
	if err := db.QueryRow(`
		SELECT COUNT(*) FROM "Comic"
		WHERE "contentType" = 'online'
		  AND lower(TRIM("title")) = '赘婿'
		  AND "lastReadAt" IS NOT NULL`).Scan(&remaining); err != nil {
		t.Fatalf("count sibling rows failed: %v", err)
	}
	if remaining != 0 {
		t.Fatalf("sibling online rows should be cleared, %d left", remaining)
	}

	var kept int
	if err := db.QueryRow(`
		SELECT COUNT(*) FROM "Comic"
		WHERE "id" = 'online:inst-a:ccc' AND "lastReadAt" IS NOT NULL`).Scan(&kept); err != nil {
		t.Fatalf("count other book failed: %v", err)
	}
	if kept != 1 {
		t.Fatal("unrelated online book should keep its lastReadAt")
	}

	var stateCount int
	if err := db.QueryRow(`
		SELECT COUNT(*) FROM "UserComicState"
		WHERE "userId" = 'u-1' AND "comicId" = 'online:inst-a:aaa' AND "lastReadAt" IS NOT NULL`).Scan(&stateCount); err != nil {
		t.Fatalf("count cleared user state failed: %v", err)
	}
	if stateCount != 0 {
		t.Fatal("UserComicState.lastReadAt should be cleared for the removed book")
	}
}
