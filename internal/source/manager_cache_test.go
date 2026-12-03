package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

// TestManagerDetailAndContentCache verifies that a reader page load does not
// fetch the same upstream page repeatedly, and that the explicit reload paths
// bypass the cache exactly once.
func TestManagerDetailAndContentCache(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var detailHits, contentHits int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/book":
			atomic.AddInt64(&detailHits, 1)
			fmt.Fprint(w, `<html><body><div class="title">缓存测试书</div>`+
				`<a class="chapter" href="/book/chapter/1">第一章</a></body></html>`)
		case "/book/chapter/1":
			atomic.AddInt64(&contentHits, 1)
			fmt.Fprint(w, `<html><body><div class="content">第一章正文</div></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	raw := fmt.Sprintf(`{"bookSourceName":"缓存测试源","bookSourceUrl":%q,`+
		`"ruleBookInfo":{"name":"@css:.title@text"},`+
		`"ruleToc":{"chapterList":"@css:.chapter","chapterName":"@css:.chapter@text",`+
		`"chapterUrl":"@css:.chapter@href"},`+
		`"ruleContent":{"content":"@css:.content@text"}}`, server.URL)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "缓存测试源",
		BaseURL:  server.URL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	defer func() { _ = DeleteInstance(instance.ID) }()

	manager := NewManager()
	ctx := context.Background()
	bookRef := server.URL + "/book"

	for i := 0; i < 3; i++ {
		book, err := manager.Detail(ctx, instance.ID, bookRef)
		if err != nil || book == nil || book.Title != "缓存测试书" {
			t.Fatalf("detail #%d: %v %+v", i, err, book)
		}
	}
	if got := atomic.LoadInt64(&detailHits); got != 1 {
		t.Fatalf("detail should hit upstream once, got %d", got)
	}
	if _, err := manager.RefreshDetail(ctx, instance.ID, bookRef); err != nil {
		t.Fatalf("refresh detail: %v", err)
	}
	if got := atomic.LoadInt64(&detailHits); got != 2 {
		t.Fatalf("refresh detail should fetch once more, got %d", got)
	}

	manifest, err := manager.Manifest(ctx, instance.ID, bookRef)
	if err != nil || len(manifest.Items) != 1 {
		t.Fatalf("manifest: %v %+v", err, manifest)
	}
	itemRef := manifest.Items[0].Ref
	for i := 0; i < 3; i++ {
		content, err := manager.Content(ctx, instance.ID, bookRef, itemRef)
		if err != nil || content == nil || content.Text != "第一章正文" {
			t.Fatalf("content #%d: %v %+v", i, err, content)
		}
	}
	if got := atomic.LoadInt64(&contentHits); got != 1 {
		t.Fatalf("content should hit upstream once, got %d", got)
	}
	if _, err := manager.RefreshContent(ctx, instance.ID, bookRef, itemRef); err != nil {
		t.Fatalf("refresh content: %v", err)
	}
	if got := atomic.LoadInt64(&contentHits); got != 2 {
		t.Fatalf("refresh content should fetch once more, got %d", got)
	}
}
