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

// TestOnlineBookUsesNativeReader verifies that a virtual online book flows
// through the same /api/comics endpoints the local reader consumes, and that
// progress lands in UserComicState through the existing update path.
func TestOnlineBookUsesNativeReader(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/atom+xml")
		switch {
		case r.URL.Path == "/opds":
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Root</title><link rel="search" type="application/atom+xml" href="%s/search?q={searchTerms}"/></feed>`, server.URL)
		case strings.HasPrefix(r.URL.Path, "/search"):
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Search</title><entry><title>在线小说</title><id>book-1</id><author><name>作者甲</name></author><link rel="alternate" href="%s/book/1"/></entry></feed>`, server.URL)
		case r.URL.Path == "/book/1":
			fmt.Fprint(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>在线小说</title><entry><title>在线小说</title><author><name>作者甲</name></author></entry><entry><title>第一章</title><id>ch-1</id><link rel="alternate" href="/chapter/1"/></entry><entry><title>第二章</title><id>ch-2</id><link rel="alternate" href="/chapter/2"/></entry></feed>`)
		case strings.HasPrefix(r.URL.Path, "/chapter/"):
			fmt.Fprint(w, `<html><body><p>在线章节正文</p></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	instance, err := source.SaveInstance(source.Instance{
		Provider: "opds",
		Name:     "测试在线源",
		BaseURL:  server.URL + "/opds",
		Enabled:  true,
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	t.Cleanup(func() { _ = source.DeleteInstance(instance.ID) })

	r := setupTestRouter(t)
	cookie := registerAndLogin(t, r)
	virtualID := source.VirtualID(instance.ID, server.URL+"/book/1")

	w := performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID, nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("detail failed: %d %s", w.Code, w.Body.String())
	}
	var detail struct {
		ID     string `json:"id"`
		Title  string `json:"title"`
		Author string `json:"author"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &detail); err != nil {
		t.Fatalf("decode detail: %v", err)
	}
	if detail.ID != virtualID || detail.Title != "在线小说" || detail.Author != "作者甲" {
		t.Fatalf("unexpected detail: %+v", detail)
	}

	w = performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID+"/pages", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("pages failed: %d %s", w.Code, w.Body.String())
	}
	var pages struct {
		TotalPages int  `json:"totalPages"`
		IsNovel    bool `json:"isNovel"`
		Pages      []struct {
			Index int    `json:"index"`
			URL   string `json:"url"`
			Title string `json:"title"`
		} `json:"pages"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &pages); err != nil {
		t.Fatalf("decode pages: %v", err)
	}
	if !pages.IsNovel || pages.TotalPages != 2 {
		t.Fatalf("unexpected pages: %+v", pages)
	}
	if !strings.Contains(pages.Pages[0].URL, "/chapter/0") {
		t.Fatalf("unexpected chapter URL: %s", pages.Pages[0].URL)
	}

	w = performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID+"/chapter/0", nil, cookie)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "在线章节正文") {
		t.Fatalf("chapter failed: %d %s", w.Code, w.Body.String())
	}

	w = performAuthedRequest(r, http.MethodPut, "/api/comics/"+virtualID+"/progress", map[string]int{"page": 1, "totalPages": 2}, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("progress failed: %d %s", w.Code, w.Body.String())
	}
	w = performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID, nil, cookie)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"lastReadPage":1`) {
		t.Fatalf("progress not persisted: %d %s", w.Code, w.Body.String())
	}
}

// TestOnlineComicUsesNativePages verifies the image path: an OPDS comic feed is
// mapped to /page/:i URLs and the raw image bytes are proxied through the
// source image handler, while the shadow Comic/progress flow stays identical.
func TestOnlineComicUsesNativePages(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/opds":
			w.Header().Set("Content-Type", "application/atom+xml")
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Root</title><link rel="search" type="application/atom+xml" href="%s/search?q={searchTerms}"/></feed>`, server.URL)
		case strings.HasPrefix(r.URL.Path, "/search"):
			w.Header().Set("Content-Type", "application/atom+xml")
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Search</title><entry><title>在线漫画</title><category term="comic"/><link rel="alternate" href="%s/comic/1"/></entry></feed>`, server.URL)
		case r.URL.Path == "/comic/1":
			w.Header().Set("Content-Type", "application/atom+xml")
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>在线漫画</title>`+
				`<entry><title>在线漫画</title><category term="comic"/></entry>`+
				`<entry><title>第1页</title><id>p1</id><link rel="http://opds-spec.org/image" href="%s/page/1.jpg"/><content type="image/jpeg"/></entry>`+
				`<entry><title>第2页</title><id>p2</id><link rel="http://opds-spec.org/image" href="%s/page/2.jpg"/><content type="image/jpeg"/></entry></feed>`, server.URL, server.URL)
		case strings.HasPrefix(r.URL.Path, "/page/"):
			w.Header().Set("Content-Type", "image/jpeg")
			_, _ = w.Write([]byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'O', 'N', 'W', 'E', 'N'})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	instance, err := source.SaveInstance(source.Instance{
		Provider: "opds",
		Name:     "测试漫画源",
		BaseURL:  server.URL + "/opds",
		Enabled:  true,
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	t.Cleanup(func() { _ = source.DeleteInstance(instance.ID) })

	r := setupTestRouter(t)
	cookie := registerAndLogin(t, r)
	virtualID := source.VirtualID(instance.ID, server.URL+"/comic/1")

	w := performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID+"/pages", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("pages failed: %d %s", w.Code, w.Body.String())
	}
	var pages struct {
		TotalPages int  `json:"totalPages"`
		IsNovel    bool `json:"isNovel"`
		Pages      []struct {
			Index int    `json:"index"`
			URL   string `json:"url"`
			Name  string `json:"name"`
		} `json:"pages"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &pages); err != nil {
		t.Fatalf("decode pages: %v", err)
	}
	if pages.IsNovel || pages.TotalPages != 2 {
		t.Fatalf("unexpected pages: %+v", pages)
	}
	if !strings.Contains(pages.Pages[0].URL, "/page/0") {
		t.Fatalf("unexpected page URL: %s", pages.Pages[0].URL)
	}

	// The proxy must return the raw JPEG bytes, not a JSON wrapper.
	w = performAuthedRequest(r, http.MethodGet, "/api/comics/"+virtualID+"/page/0", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("page image failed: %d %s", w.Code, w.Body.String())
	}
	if ct := w.Header().Get("Content-Type"); !strings.HasPrefix(ct, "image/") {
		t.Fatalf("unexpected content type: %s", ct)
	}
	if len(w.Body.Bytes()) == 0 || w.Body.Bytes()[0] != 0xFF {
		t.Fatalf("unexpected image bytes: %v", w.Body.Bytes())
	}
}
