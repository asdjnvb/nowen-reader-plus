package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestOPDSAdapterSearchManifestContent(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/atom+xml")
		switch {
		case r.URL.Path == "/opds":
			fmt.Fprintf(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Root</title><link rel="search" type="application/atom+xml" href="%s/search?q={searchTerms}"/></feed>`, server.URL)
		case strings.HasPrefix(r.URL.Path, "/search"):
			fmt.Fprint(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Search</title><entry><title>测试小说</title><id>book-1</id><author><name>作者甲</name></author><link rel="alternate" href="/book/1"/><link rel="http://opds-spec.org/image" href="/cover.jpg"/></entry></feed>`)
		case r.URL.Path == "/book/1":
			fmt.Fprint(w, `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>测试小说</title><entry><title>第一章</title><id>ch-1</id><link rel="alternate" href="/chapter/1"/></entry><entry><title>第二章</title><id>ch-2</id><link rel="alternate" href="/chapter/2"/></entry></feed>`)
		case r.URL.Path == "/chapter/1":
			fmt.Fprint(w, `<html><body><p>正文内容</p></body></html>`)
		case r.URL.Path == "/cover.jpg":
			w.Header().Set("Content-Type", "image/jpeg")
			w.Write([]byte{0xFF, 0xD8, 0xFF, 0x00})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	provider, err := newOPDSProvider(Instance{ID: "opds-test", BaseURL: server.URL + "/opds"})
	if err != nil {
		t.Fatalf("provider init: %v", err)
	}
	books, err := provider.Search(context.Background(), "测试", 1)
	if err != nil {
		t.Fatalf("search: %v", err)
	}
	if len(books) != 1 || books[0].Title != "测试小说" || books[0].Author != "作者甲" {
		t.Fatalf("unexpected books: %+v", books)
	}

	manifest, err := provider.Manifest(context.Background(), books[0].ID)
	if err != nil {
		t.Fatalf("manifest: %v", err)
	}
	if len(manifest.Items) != 2 || manifest.Items[0].Seq != 1 || !strings.HasSuffix(manifest.Items[0].Ref, "/chapter/1") {
		t.Fatalf("unexpected manifest: %+v", manifest)
	}

	content, err := provider.Content(context.Background(), books[0].ID, manifest.Items[0].Ref)
	if err != nil {
		t.Fatalf("content: %v", err)
	}
	if !strings.Contains(content.Text, "正文内容") {
		t.Fatalf("unexpected content: %+v", content)
	}

	image, mediaType, err := provider.Image(context.Background(), books[0].CoverURL, "")
	if err != nil || !strings.HasPrefix(mediaType, "image/") || len(image) == 0 {
		t.Fatalf("image proxy failed: %v %q", err, mediaType)
	}
}

func TestGenericAdapterRules(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		switch {
		case strings.HasPrefix(r.URL.Path, "/search"):
			fmt.Fprint(w, `<div class="book-item"><a class="title" href="/book/2">规则小说</a><img data-src="/cover2.jpg"/></div>`)
		case r.URL.Path == "/book/2":
			fmt.Fprint(w, `<h1>规则小说</h1><div class="author">作者乙</div><div class="intro">简介文字</div><ul><li><a href="/chapter/1">序章</a></li><li><a href="/chapter/2">第二章</a></li></ul>`)
		case strings.HasPrefix(r.URL.Path, "/chapter/"):
			fmt.Fprint(w, `<article id="content">章节正文</article>`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	provider, err := newGenericProvider(Instance{
		ID:      "generic-test",
		BaseURL: server.URL,
		Options: map[string]string{
			"type":              "novel",
			"searchUrl":         server.URL + "/search?q={query}",
			"searchItem":        ".book-item",
			"searchTitle":       "a.title",
			"searchLink":        "a",
			"searchCover":       "img",
			"imageAttr":         "data-src",
			"detailTitle":       "h1",
			"detailAuthor":      ".author",
			"detailDescription": ".intro",
			"manifestItem":      "li",
			"manifestTitle":     "a",
			"manifestLink":      "a",
			"contentText":       "#content",
			"contentImage":      ".no-such-image",
		},
	})
	if err != nil {
		t.Fatalf("provider init: %v", err)
	}
	books, err := provider.Search(context.Background(), "规则", 1)
	if err != nil || len(books) != 1 || books[0].Title != "规则小说" {
		t.Fatalf("search failed: %+v %v", books, err)
	}
	book, err := provider.Detail(context.Background(), books[0].ID)
	if err != nil || book.Author != "作者乙" || book.Description != "简介文字" {
		t.Fatalf("detail failed: %+v %v", book, err)
	}
	manifest, err := provider.Manifest(context.Background(), books[0].ID)
	if err != nil || len(manifest.Items) != 2 || manifest.Items[0].Title != "序章" {
		t.Fatalf("manifest failed: %+v %v", manifest, err)
	}
	content, err := provider.Content(context.Background(), books[0].ID, manifest.Items[0].Ref)
	if err != nil || !strings.Contains(content.Text, "章节正文") {
		t.Fatalf("content failed: %+v %v", content, err)
	}
}

func TestRefRoundTripAndImageHostPolicy(t *testing.T) {
	ref := "https://example.com/books/一?x=1&y=2"
	encoded := EncodeRef(ref)
	decoded, err := DecodeRef(encoded)
	if err != nil || decoded != ref || strings.Contains(encoded, "/") {
		t.Fatalf("ref round trip failed: %q %q %v", encoded, decoded, err)
	}
	instance := Instance{BaseURL: "https://example.com/books", Options: map[string]string{"allowedHosts": "cdn.example.org, *.img.example.net"}}
	for _, candidate := range []string{"https://example.com/a.jpg", "https://cdn.example.org/a.jpg", "https://static.img.example.net/a.jpg"} {
		if !imageHostAllowed(instance, candidate) {
			t.Fatalf("expected host to be allowed: %s", candidate)
		}
	}
	for _, candidate := range []string{"https://evil.com/a.jpg", "https://img.example.net.evil.com/a.jpg"} {
		if imageHostAllowed(instance, candidate) {
			t.Fatalf("expected host to be rejected: %s", candidate)
		}
	}
}
