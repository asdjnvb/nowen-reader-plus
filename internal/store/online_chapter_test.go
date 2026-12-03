package store

import (
	"fmt"
	"testing"
)

func TestOnlineChapterCachePersistence(t *testing.T) {
	setupTestDB(t)
	t.Setenv("DATA_DIR", t.TempDir())
	id := "online:test-instance:chapter-cache"

	payload := OnlineChapterPayload{Title: "第一章", Text: "正文内容", MediaType: "text/plain"}
	if err := SaveOnlineChapter(id, 0, payload); err != nil {
		t.Fatalf("save chapter: %v", err)
	}
	if err := SaveOnlineChapter(id, 1, OnlineChapterPayload{Title: "第二章", Text: "下一章"}); err != nil {
		t.Fatalf("save second chapter: %v", err)
	}

	loaded, ok := LoadOnlineChapter(id, 0)
	if !ok || loaded.Text != "正文内容" || loaded.CachedAt == "" {
		t.Fatalf("load chapter: ok=%v payload=%+v", ok, loaded)
	}
	if _, ok := LoadOnlineChapter(id, 99); ok {
		t.Fatal("uncached chapter must be a miss")
	}

	indexes, err := CachedChapterIndexes(id)
	if err != nil {
		t.Fatalf("cached indexes: %v", err)
	}
	if len(indexes) != 2 || !indexes[0] || !indexes[1] {
		t.Fatalf("cached indexes: %+v", indexes)
	}
	if count := CachedChapterCount(id); count != 2 {
		t.Fatalf("cached count = %d, want 2", count)
	}

	if err := DeleteOnlineChapter(id, 0); err != nil {
		t.Fatalf("delete chapter: %v", err)
	}
	if _, ok := LoadOnlineChapter(id, 0); ok {
		t.Fatal("deleted chapter must be a miss")
	}
	if err := ClearOnlineChapters(id); err != nil {
		t.Fatalf("clear chapters: %v", err)
	}
	if count := CachedChapterCount(id); count != 0 {
		t.Fatalf("cached count after clear = %d, want 0", count)
	}
}

func TestOnlineCacheJobProgress(t *testing.T) {
	setupTestDB(t)
	id := "online:test-instance:job-progress"
	started := "2026-12-03T00:00:00Z"
	job := OnlineCacheJob{
		ComicID: id, Kind: "all", Status: "running", Total: 100, Done: 25,
		StartedAt: started, UpdatedAt: started,
	}
	if err := SaveCacheJob(job); err != nil {
		t.Fatalf("save job: %v", err)
	}
	loaded, err := LoadCacheJob(id)
	if err != nil || loaded == nil {
		t.Fatalf("load job: %v %+v", err, loaded)
	}
	if loaded.Done != 25 || loaded.Total != 100 || loaded.Status != "running" {
		t.Fatalf("job progress mismatch: %+v", loaded)
	}

	job.Done = 100
	job.Status = "done"
	job.Message = fmt.Sprintf("%d chapters failed", 0)
	if err := SaveCacheJob(job); err != nil {
		t.Fatalf("update job: %v", err)
	}
	loaded, _ = LoadCacheJob(id)
	if loaded.Done != 100 || loaded.Status != "done" {
		t.Fatalf("updated job mismatch: %+v", loaded)
	}
	if err := ClearCacheJob(id); err != nil {
		t.Fatalf("clear job: %v", err)
	}
	if loaded, _ := LoadCacheJob(id); loaded != nil {
		t.Fatalf("cleared job still present: %+v", loaded)
	}
}
