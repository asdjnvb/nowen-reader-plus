package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/store"
)

// TestShelfBookCachePersistsUntilBookIsDeleted pins the "持久缓存" contract:
// a book on the online shelf gets a durable per-book shard that survives a
// restart and is removed together with the book, while a book that is only
// being browsed keeps the short-lived shared cache.
func TestShelfBookCachePersistsUntilBookIsDeleted(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	dataDir := t.TempDir()
	t.Setenv("DATA_DIR", dataDir)
	if err := store.InitDB(filepath.Join(dataDir, "cache-test.db")); err != nil {
		t.Fatalf("init db: %v", err)
	}
	defer store.CloseDB()

	var pageHits, contentHits int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/book":
			atomic.AddInt64(&pageHits, 1)
			fmt.Fprint(w, `<html><body><div class="title">持久缓存测试书</div>`+
				`<a class="chapter" href="/book/chapter/1">第一章</a></body></html>`)
		case "/book/chapter/1":
			atomic.AddInt64(&contentHits, 1)
			fmt.Fprint(w, `<html><body><div class="content">第一章正文</div></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	raw := fmt.Sprintf(`{"bookSourceName":"持久缓存源","bookSourceUrl":%q,`+
		`"ruleBookInfo":{"name":"@css:.title@text"},`+
		`"ruleToc":{"chapterList":"@css:.chapter","chapterName":"@css:.chapter@text",`+
		`"chapterUrl":"@css:.chapter@href"},`+
		`"ruleContent":{"content":"@css:.content@text"}}`, server.URL)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "持久缓存源",
		BaseURL:  server.URL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	defer func() { _ = DeleteInstance(instance.ID) }()

	ctx := context.Background()
	bookRef := server.URL + "/book"
	virtualID := VirtualID(instance.ID, bookRef)
	manager := NewManager()

	// 1. Only browsed: the shared TTL cache is used, no durable shard appears.
	if _, err := manager.Manifest(ctx, instance.ID, bookRef); err != nil {
		t.Fatalf("manifest: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dataDir, "source-cache", "book")); !os.IsNotExist(err) {
		t.Fatalf("a browsed book must not create a durable shard, stat err = %v", err)
	}
	if got := atomic.LoadInt64(&pageHits); got != 1 {
		t.Fatalf("book page hits = %d, want 1", got)
	}

	// 2. Added to the shelf: the snapshot is promoted instead of re-fetched.
	if err := store.UpsertOnlineComic(virtualID, "持久缓存测试书", "持久缓存测试书", "", "", "", "novel", "持久缓存源", 1); err != nil {
		t.Fatalf("upsert online comic: %v", err)
	}
	if err := store.SetOnlineComicInLibrary(virtualID, true); err != nil {
		t.Fatalf("add to shelf: %v", err)
	}
	manifest, err := manager.Manifest(ctx, instance.ID, bookRef)
	if err != nil || len(manifest.Items) != 1 {
		t.Fatalf("manifest after shelving: %v %+v", err, manifest)
	}
	if got := atomic.LoadInt64(&pageHits); got != 1 {
		t.Fatalf("promotion should reuse the browsed snapshot, page hits = %d", got)
	}

	if _, err := manager.Detail(ctx, instance.ID, bookRef); err != nil {
		t.Fatalf("detail: %v", err)
	}
	if _, err := manager.Content(ctx, instance.ID, bookRef, manifest.Items[0].Ref); err != nil {
		t.Fatalf("content: %v", err)
	}
	// Each kind keeps its own directory; inside it one shard per book.
	shardDir := func(kind string) string {
		return filepath.Join(dataDir, "source-cache", "book", kind, bookOwner(instance.ID, bookRef))
	}
	for _, kind := range []string{"detail", "manifest", "content"} {
		entries, err := os.ReadDir(shardDir(kind))
		if err != nil || len(entries) == 0 {
			t.Fatalf("%s shard missing: %v %v", kind, entries, err)
		}
	}

	// 3. A restart (fresh Manager, same data dir) must not touch the sources.
	if manager.bookManifests.TTL != 0 || manager.bookDetails.TTL != 0 {
		t.Fatal("durable shards must not expire")
	}
	restarted := NewManager()
	if _, err := restarted.Manifest(ctx, instance.ID, bookRef); err != nil {
		t.Fatalf("manifest after restart: %v", err)
	}
	if _, err := restarted.Content(ctx, instance.ID, bookRef, manifest.Items[0].Ref); err != nil {
		t.Fatalf("content after restart: %v", err)
	}
	if got := atomic.LoadInt64(&pageHits); got != 2 {
		t.Fatalf("book page refetched after restart, hits = %d, want 2 (manifest + detail)", got)
	}
	if got := atomic.LoadInt64(&contentHits); got != 1 {
		t.Fatalf("content refetched after restart, hits = %d", got)
	}

	// 4. Deleting the book drops the whole shard.
	restarted.DropBook(instance.ID, bookRef)
	for _, kind := range []string{"detail", "manifest", "content"} {
		if _, err := os.Stat(shardDir(kind)); !os.IsNotExist(err) {
			t.Fatalf("%s shard survived book deletion, stat err = %v", kind, err)
		}
	}
	if _, err := restarted.Manifest(ctx, instance.ID, bookRef); err != nil {
		t.Fatalf("manifest after drop: %v", err)
	}
	if got := atomic.LoadInt64(&pageHits); got != 3 {
		t.Fatalf("manifest should be fetched again after drop, page hits = %d", got)
	}
}
