package handler

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/source"
)

// TestAddToLibraryKeepsSearchTitle guards the "书名变成网站名字" bug.
//
// Some sources answer the detail page without a usable name rule. The parser
// used to fall back to the book URL and then to bookSourceName, which looks
// like a perfectly good title, so adding to the shelf replaced the real book
// name (resolved by the search rule) with the site's own name.
func TestAddToLibraryKeepsSearchTitle(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch {
		case strings.HasPrefix(r.URL.Path, "/chapter/"):
			fmt.Fprint(w, `<html><body><div id="content"><p>正文</p></div></body></html>`)
		case r.URL.Path == "/book/1":
			// Detail page deliberately has no element a name rule could match.
			fmt.Fprint(w, `<html><body><p class="author">天蚕土豆</p>`+
				`<a class="chap" href="/chapter/1">第一章</a></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	// No ruleBookInfo.name at all: this is what makes the old code substitute
	// the source name.
	sourceJSON := fmt.Sprintf(`{
		"bookSourceName":"快读小说网","bookSourceUrl":"%s","bookSourceType":0,"enabled":true,
		"ruleBookInfo":{"author":"@css:.author@text"},
		"ruleToc":{"chapterList":"@css:.chap","chapterName":"@css:a@text","chapterUrl":"@css:a@href"},
		"ruleContent":{"content":"@css:#content@html"}
	}`, server.URL)
	instance := legadoInstance(t, "快读小说网", server.URL, sourceJSON)

	r := setupTestRouter(t)
	cookie := registerAndLogin(t, r)
	virtualID := source.VirtualID(instance.ID, server.URL+"/book/1")

	w := performAuthedRequest(r, http.MethodPut, "/api/sources/library/"+virtualID, map[string]any{
		"inLibrary": true,
		"title":     "斗破苍穹",
		"author":    "天蚕土豆",
		"type":      "novel",
	}, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("add to library failed: %d %s", w.Code, w.Body.String())
	}
	var added struct {
		Meta struct {
			Title        string `json:"title"`
			InstanceName string `json:"instanceName"`
		} `json:"meta"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &added); err != nil {
		t.Fatalf("decode add response: %v", err)
	}
	if added.Meta.Title != "斗破苍穹" {
		t.Fatalf("shelf meta title was overwritten: got %q (source name %q)",
			added.Meta.Title, added.Meta.InstanceName)
	}

	// The shadow Comic row is what the shelf actually renders.
	w = performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID, nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("detail failed: %d %s", w.Code, w.Body.String())
	}
	var detail struct {
		Title string `json:"title"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &detail); err != nil {
		t.Fatalf("decode detail: %v", err)
	}
	if detail.Title != "斗破苍穹" {
		t.Fatalf("shelf row title is wrong: got %q", detail.Title)
	}
}
