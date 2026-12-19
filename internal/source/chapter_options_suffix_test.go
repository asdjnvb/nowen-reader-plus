package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

// A chapter item ref can carry a Legado request-option suffix such as
// `,{"webView":true}` (added by ruleToc.chapterUrl). It must be stripped before
// the URL is resolved, otherwise the options get glued onto the path and the
// upstream answers 404 — this is why 倚天中文网 chapters returned "not found".
func TestContentStripsWebViewOptionSuffix(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	var gotPath string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch r.URL.Path {
		case "/book":
			fmt.Fprint(w, `<html><body><a class="chapter" href="/chapter/1">第一章</a></body></html>`)
		case "/chapter/1":
			fmt.Fprint(w, `<html><body><div class="content">正文内容在这里</div></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	raw := fmt.Sprintf(`{"bookSourceName":"后缀测试源","bookSourceUrl":%q,`+
		`"ruleToc":{"chapterList":"@css:.chapter","chapterName":"@css:.chapter@text",`+
		`"chapterUrl":`+strconv.Quote(`@css:.chapter@href##$##,{"webView":true}`)+`},`+
		`"ruleContent":{"content":"@css:.content@text"}}`, server.URL)
	inst := Instance{Provider: "legado", Name: "后缀测试源", BaseURL: server.URL, Enabled: true,
		Options: map[string]string{"legadoJson": raw}}
	p, err := newLegadoProvider(inst)
	if err != nil {
		t.Fatalf("new provider: %v", err)
	}

	// First: the manifest must store a clean ref (no percent-encoded braces).
	manifest, err := p.Manifest(context.Background(), server.URL+"/book")
	if err != nil {
		t.Fatalf("manifest: %v", err)
	}
	if len(manifest.Items) != 1 {
		t.Fatalf("expected 1 chapter, got %d", len(manifest.Items))
	}
	cleanRef := manifest.Items[0].Ref
	if strings.Contains(cleanRef, "webView") || strings.Contains(cleanRef, "%7B") {
		t.Fatalf("manifest ref still carries encoded options suffix: %q", cleanRef)
	}

	item := cleanRef
	content, err := p.Content(context.Background(), server.URL+"/book", item)
	if err != nil {
		t.Fatalf("content with webView suffix failed: %v", err)
	}
	if content == nil || !strings.Contains(content.Text, "正文内容在这里") {
		t.Fatalf("unexpected content: %+v", content)
	}
	if gotPath != "/chapter/1" {
		t.Fatalf("requested wrong path %q — options suffix not stripped", gotPath)
	}
}
