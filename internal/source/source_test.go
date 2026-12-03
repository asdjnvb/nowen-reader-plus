package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestFetchRejectsPrivateHostByDefault(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "")
	_, _, err := Fetch(context.Background(), "http://127.0.0.1:18080/chapter", "", DefaultMaxPageBytes)
	if err == nil {
		t.Fatal("expected private host to be rejected")
	}
}

func TestFetchWorksWithLocalOptIn(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, "chapter text")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	data, mediaType, err := Fetch(context.Background(), server.URL+"/chapter", server.URL, DefaultMaxPageBytes)
	if err != nil {
		t.Fatalf("fetch failed: %v", err)
	}
	if string(data) != "chapter text" || mediaType == "" {
		t.Fatalf("unexpected response: %q %q", data, mediaType)
	}
}

func TestFetchWithHeadersOverridesDefaults(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("User-Agent") != "LegadoAgent/1.0" {
			t.Errorf("User-Agent = %q", r.Header.Get("User-Agent"))
		}
		if r.Header.Get("X-Custom") != "yes" {
			t.Errorf("X-Custom = %q", r.Header.Get("X-Custom"))
		}
		fmt.Fprint(w, "ok")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	data, _, err := FetchWithHeaders(context.Background(), server.URL, "", DefaultMaxPageBytes, map[string]string{
		"User-Agent": "LegadoAgent/1.0",
		"X-Custom":   "yes",
	})
	if err != nil || string(data) != "ok" {
		t.Fatalf("fetch failed: %v %q", err, data)
	}
}

func TestCachePutGetExpireAndClear(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "source-cache")
	cache := NewCache(dir, 40*time.Millisecond)
	if err := cache.Put("provider/book/1", []byte("manifest")); err != nil {
		t.Fatalf("put failed: %v", err)
	}
	data, ok := cache.Get("provider/book/1")
	if !ok || string(data) != "manifest" {
		t.Fatalf("cache miss after put: %q %v", data, ok)
	}
	count, size := cache.Stats()
	if count != 1 || size <= 0 {
		t.Fatalf("unexpected cache stats: %d %d", count, size)
	}
	time.Sleep(60 * time.Millisecond)
	if _, ok := cache.Get("provider/book/1"); ok {
		t.Fatal("expired cache entry was returned")
	}
	if err := cache.Put("another", []byte("x")); err != nil {
		t.Fatalf("put failed: %v", err)
	}
	if err := cache.Clear(); err != nil {
		t.Fatalf("clear failed: %v", err)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatalf("cache not empty after clear: %v %v", entries, err)
	}
}

type stubProvider struct{}

func (stubProvider) Descriptor() Descriptor {
	return Descriptor{ID: "stub", Name: "Stub", Capabilities: []string{CapSearch, CapContent}}
}
func (stubProvider) Search(context.Context, string, int) ([]Book, error) { return nil, nil }
func (stubProvider) Detail(context.Context, string) (*Book, error)       { return nil, nil }
func (stubProvider) Manifest(context.Context, string) (*Manifest, error) { return nil, nil }
func (stubProvider) Content(context.Context, string, string) (*Content, error) {
	return nil, nil
}
func (stubProvider) Image(context.Context, string, string) ([]byte, string, error) {
	return nil, "", nil
}

func TestRegistryAndCapabilities(t *testing.T) {
	provider := stubProvider{}
	if err := RegisterProvider(provider); err != nil {
		t.Fatalf("register failed: %v", err)
	}
	if err := RegisterProvider(provider); err == nil {
		t.Fatal("duplicate provider id was accepted")
	}
	got, ok := GetProvider("stub")
	if !ok || got.Descriptor().ID != "stub" {
		t.Fatalf("provider lookup failed: %v %v", got, ok)
	}
	if !Supports(got, CapSearch) || Supports(got, CapImage) {
		t.Fatal("capability check is wrong")
	}
	if len(AllDescriptors()) == 0 {
		t.Fatal("expected at least one descriptor")
	}
}
