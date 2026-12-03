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

// legadoInstance saves a Legado (开源阅读 3.0) source instance pointing at a
// local fixture server, using CSS rules the rule engine can parse.
func legadoInstance(t *testing.T, name, baseURL, sourceJSON string) source.Instance {
	t.Helper()
	instance, err := source.SaveInstance(source.Instance{
		Provider: "legado",
		Name:     name,
		BaseURL:  baseURL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": sourceJSON},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	t.Cleanup(func() { _ = source.DeleteInstance(instance.ID) })
	return instance
}

// TestOnlineBookUsesNativeReader verifies that a virtual online novel flows
// through the same /api/comics endpoints the local reader consumes, and that
// progress lands in UserComicState through the existing update path.
func TestOnlineBookUsesNativeReader(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch {
		case strings.HasPrefix(r.URL.Path, "/chapter/"):
			fmt.Fprint(w, `<html><body><div id="content"><p>在线章节正文</p></div></body></html>`)
		case r.URL.Path == "/book/1":
			fmt.Fprint(w, `<html><body><h1 id="title">在线小说</h1><p id="author">作者甲</p>`+
				`<a class="chap" href="/chapter/1">第一章</a><a class="chap" href="/chapter/2">第二章</a></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	sourceJSON := fmt.Sprintf(`{
		"bookSourceName":"测试在线源","bookSourceUrl":"%s","bookSourceType":0,"enabled":true,
		"ruleBookInfo":{"name":"@css:#title@text","author":"@css:#author@text"},
		"ruleToc":{"chapterList":"@css:.chap","chapterName":"@css:a@text","chapterUrl":"@css:a@href"},
		"ruleContent":{"content":"@css:#content@html"}
	}`, server.URL)
	instance := legadoInstance(t, "测试在线源", server.URL, sourceJSON)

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

// TestOnlineComicUsesNativePages verifies the image path: a Legado comic
// source's content rule yields image URLs that are proxied as raw bytes.
func TestOnlineComicUsesNativePages(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasPrefix(r.URL.Path, "/page/"):
			w.Header().Set("Content-Type", "image/jpeg")
			_, _ = w.Write([]byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'O', 'N', 'W', 'E', 'N'})
		case strings.HasPrefix(r.URL.Path, "/chapter/"):
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprintf(w, `<html><body><img class="pic" src="%s/page/1.jpg"/><img class="pic" src="%s/page/2.jpg"/></body></html>`, server.URL, server.URL)
		case r.URL.Path == "/comic/1":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprint(w, `<html><body><h1 id="title">在线漫画</h1>`+
				`<a class="chap" href="/chapter/1">第1话</a><a class="chap" href="/chapter/2">第2话</a></body></html>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	sourceJSON := fmt.Sprintf(`{
		"bookSourceName":"测试漫画源","bookSourceUrl":"%s","bookSourceType":1,"enabled":true,
		"ruleBookInfo":{"name":"@css:#title@text"},
		"ruleToc":{"chapterList":"@css:.chap","chapterName":"@css:a@text","chapterUrl":"@css:a@href"},
		"ruleContent":{"content":"@css:img.pic@src"}
	}`, server.URL)
	instance := legadoInstance(t, "测试漫画源", server.URL, sourceJSON)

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
