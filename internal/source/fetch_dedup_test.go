package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/store"
)

// newDedupServer serves one book page whose catalog lives on the same URL.
func newDedupServer(t *testing.T, delay time.Duration) (*httptest.Server, *int64) {
	t.Helper()
	var pageHits int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/book":
			atomic.AddInt64(&pageHits, 1)
			if delay > 0 {
				time.Sleep(delay)
			}
			fmt.Fprint(w, `<html><body><div class="title">去重测试书</div>`+
				`<a class="toc" href="/book">目录</a>`+
				`<a class="chapter" href="/book/chapter/1">第一章</a></body></html>`)
		case "/book/chapter/1":
			fmt.Fprint(w, `<html><body><div class="content">第一章正文</div></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)
	return server, &pageHits
}

func newDedupInstance(t *testing.T, server *httptest.Server) Instance {
	t.Helper()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())
	raw := fmt.Sprintf(`{"bookSourceName":"去重测试源","bookSourceUrl":%q,`+
		`"ruleBookInfo":{"name":"@css:.title@text","tocUrl":"@css:.toc@href"},`+
		`"ruleToc":{"chapterList":"@css:.chapter","chapterName":"@css:.chapter@text",`+
		`"chapterUrl":"@css:.chapter@href"},`+
		`"ruleContent":{"content":"@css:.content@text"}}`, server.URL)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "去重测试源",
		BaseURL:  server.URL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	t.Cleanup(func() { _ = DeleteInstance(instance.ID) })
	return instance
}

// TestManifestReusesDetailPage pins the "省一跳" rule: when tocUrl resolves back
// to the book page, the catalog must not download that page a second time.
func TestManifestReusesDetailPage(t *testing.T) {
	server, pageHits := newDedupServer(t, 0)
	instance := newDedupInstance(t, server)
	manager := NewManager()

	manifest, err := manager.Manifest(context.Background(), instance.ID, server.URL+"/book")
	if err != nil || len(manifest.Items) != 1 {
		t.Fatalf("manifest: %v %+v", err, manifest)
	}
	if got := atomic.LoadInt64(pageHits); got != 1 {
		t.Fatalf("book page downloaded %d times, want 1", got)
	}
}

// TestConcurrentFetchesShareOneUpstreamRequest pins the single-flight rule: a
// reader page load asks for the same book from several handlers at once.
func TestConcurrentFetchesShareOneUpstreamRequest(t *testing.T) {
	server, pageHits := newDedupServer(t, 200*time.Millisecond)
	instance := newDedupInstance(t, server)
	manager := NewManager()

	const callers = 5
	var wg sync.WaitGroup
	errs := make([]error, callers)
	for i := 0; i < callers; i++ {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			_, errs[index] = manager.Detail(context.Background(), instance.ID, server.URL+"/book")
		}(i)
	}
	wg.Wait()
	for i, err := range errs {
		if err != nil {
			t.Fatalf("caller %d failed: %v", i, err)
		}
	}
	if got := atomic.LoadInt64(pageHits); got != 1 {
		t.Fatalf("book page downloaded %d times, want 1", got)
	}
}

// TestWarmBookFillsDurableShard pins the "入书库预热" rule: adding a book to the
// shelf pre-reads detail and catalog in the background.
func TestWarmBookFillsDurableShard(t *testing.T) {
	server, _ := newDedupServer(t, 0)
	instance := newDedupInstance(t, server)
	dataDir := os.Getenv("DATA_DIR")
	if err := store.InitDB(filepath.Join(dataDir, "warm.db")); err != nil {
		t.Fatalf("init db: %v", err)
	}
	defer store.CloseDB()

	bookRef := server.URL + "/book"
	virtualID := VirtualID(instance.ID, bookRef)
	if err := store.UpsertOnlineComic(virtualID, "去重测试书", "去重测试书", "", "", "", "novel", "去重测试源", 1); err != nil {
		t.Fatalf("upsert online comic: %v", err)
	}
	if err := store.SetOnlineComicInLibrary(virtualID, true); err != nil {
		t.Fatalf("add to shelf: %v", err)
	}

	manager := NewManager()
	manager.WarmBook(instance.ID, bookRef)

	shard := bookOwner(instance.ID, bookRef)
	deadline := time.Now().Add(3 * time.Second)
	for {
		entries, err := os.ReadDir(filepath.Join(dataDir, "source-cache", "book", "manifest", shard))
		if err == nil && len(entries) > 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("manifest shard was not warmed: %v", err)
		}
		time.Sleep(20 * time.Millisecond)
	}
}
