package source

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// Manager wraps providers with policy checks and caching. HTTP handlers should
// always go through it rather than calling a Provider directly.
type Manager struct {
	details   *Cache
	manifests *Cache
	contents  *Cache
	images    *Cache

	// searchCache keeps the last aggregated result per (query, page, group) so
	// clicking back and forth does not re-hit every upstream site. It is a short
	// TTL: results are a snapshot, not a durable index.
	searchMu    sync.Mutex
	searchCache map[string]cachedSearch
}

// DefaultManager is shared by the API handlers.
var DefaultManager = NewManager()

func NewManager() *Manager {
	root := filepath.Join(config.DataDir(), "source-cache")
	return &Manager{
		details:     NewCache(filepath.Join(root, "detail"), 30*time.Minute),
		manifests:   NewCache(filepath.Join(root, "manifest"), 30*time.Minute),
		contents:    NewCache(filepath.Join(root, "content"), time.Hour),
		images:      NewCache(filepath.Join(root, "image"), 12*time.Hour),
		searchCache: map[string]cachedSearch{},
	}
}

// EncodeRef makes an arbitrary provider reference safe for a URL path segment.
func EncodeRef(ref string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(ref))
}

// DecodeRef reverses EncodeRef.
func DecodeRef(encoded string) (string, error) {
	data, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return "", fmt.Errorf("invalid book reference: %w", err)
	}
	return string(data), nil
}

// Resolve validates an instance and builds its provider. Adult instances stay
// inaccessible until the admin explicitly enables adult sources.
func (m *Manager) Resolve(id string) (Instance, Provider, error) {
	instance, ok, err := GetInstance(id)
	if err != nil {
		return Instance{}, nil, err
	}
	if !ok {
		return Instance{}, nil, fmt.Errorf("source instance not found")
	}
	if !instance.Enabled {
		return Instance{}, nil, fmt.Errorf("source instance is disabled")
	}
	provider, err := NewProvider(instance)
	if err != nil {
		return Instance{}, nil, err
	}
	if (instance.Adult || provider.Descriptor().Adult) && !config.IsAdultSourcesEnabled() {
		return Instance{}, nil, fmt.Errorf("adult sources are disabled in site settings")
	}
	return instance, provider, nil
}

func cacheKindKey(kind, instanceID string, refs ...string) string {
	parts := append([]string{kind, instanceID}, refs...)
	return strings.Join(parts, "\x00")
}

func (m *Manager) Search(ctx context.Context, id, query string, page int) ([]Book, error) {
	_, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapSearch) {
		return nil, fmt.Errorf("source does not support search")
	}
	return provider.Search(ctx, query, page)
}

// ExploreCategories returns the discover categories of a source, if supported.
func (m *Manager) ExploreCategories(ctx context.Context, id string) ([]ExploreCategory, error) {
	_, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapExplore) {
		return nil, fmt.Errorf("source does not support explore")
	}
	legado, ok := provider.(*LegadoProvider)
	if !ok {
		return nil, fmt.Errorf("source does not support explore")
	}
	return legado.ExploreCategories(), nil
}

// Explore lists books in a discover category by index.
func (m *Manager) Explore(ctx context.Context, id string, categoryIndex, page int) ([]Book, error) {
	_, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapExplore) {
		return nil, fmt.Errorf("source does not support explore")
	}
	legado, ok := provider.(*LegadoProvider)
	if !ok {
		return nil, fmt.Errorf("source does not support explore")
	}
	categoryURL, err := legado.categoryURL(categoryIndex)
	if err != nil {
		return nil, err
	}
	return legado.Explore(ctx, categoryURL, page)
}

// Detail caches book metadata. A single reader page load asks for the same
// book from three different handlers, so an uncached Detail meant three
// separate upstream requests (5-15s each on slow sources).
func (m *Manager) Detail(ctx context.Context, id, ref string) (*Book, error) {
	instance, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapDetail) {
		return nil, fmt.Errorf("source does not support detail")
	}
	key := cacheKindKey("detail", instance.ID, ref)
	if data, ok := m.details.Get(key); ok {
		var cached Book
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	book, err := provider.Detail(ctx, ref)
	if err != nil {
		return nil, err
	}
	if data, err := json.Marshal(book); err == nil {
		_ = m.details.Put(key, data)
	}
	return book, nil
}

// RefreshDetail bypasses the cache once, replacing a stale or broken snapshot.
func (m *Manager) RefreshDetail(ctx context.Context, id, ref string) (*Book, error) {
	instance, _, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	_ = m.details.Delete(cacheKindKey("detail", instance.ID, ref))
	return m.Detail(ctx, id, ref)
}

func (m *Manager) Manifest(ctx context.Context, id, ref string) (*Manifest, error) {
	instance, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapManifest) {
		return nil, fmt.Errorf("source does not support manifest")
	}
	key := cacheKindKey("manifest", instance.ID, ref)
	if data, ok := m.manifests.Get(key); ok {
		var cached Manifest
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	manifest, err := provider.Manifest(ctx, ref)
	if err != nil {
		return nil, err
	}
	if data, err := json.Marshal(manifest); err == nil {
		_ = m.manifests.Put(key, data)
	}
	return manifest, nil
}

func (m *Manager) Content(ctx context.Context, id, bookRef, itemRef string) (*Content, error) {
	instance, provider, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	if !Supports(provider, CapContent) {
		return nil, fmt.Errorf("source does not support content")
	}
	key := cacheKindKey("content", instance.ID, bookRef, itemRef)
	if data, ok := m.contents.Get(key); ok {
		var cached Content
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	content, err := provider.Content(ctx, bookRef, itemRef)
	if err != nil {
		return nil, err
	}
	if data, err := json.Marshal(content); err == nil {
		_ = m.contents.Put(key, data)
	}
	return content, nil
}

// RefreshContent forces one upstream fetch for a chapter, dropping the cached
// copy first. Used by the reader's "重新加载本章" action.
func (m *Manager) RefreshContent(ctx context.Context, id, bookRef, itemRef string) (*Content, error) {
	instance, _, err := m.Resolve(id)
	if err != nil {
		return nil, err
	}
	_ = m.contents.Delete(cacheKindKey("content", instance.ID, bookRef, itemRef))
	return m.Content(ctx, id, bookRef, itemRef)
}

func imageHostAllowed(instance Instance, rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Host == "" {
		return false
	}
	base, err := url.Parse(instance.BaseURL)
	if err == nil && strings.EqualFold(parsed.Hostname(), base.Hostname()) {
		return true
	}
	extra := instance.Options["allowedHosts"]
	for _, candidate := range strings.Split(extra, ",") {
		host := strings.TrimSpace(candidate)
		if host == "" {
			continue
		}
		if strings.HasPrefix(host, "*.") {
			if strings.HasSuffix(strings.ToLower(parsed.Hostname()), strings.ToLower(host[1:])) {
				return true
			}
			continue
		}
		if strings.EqualFold(parsed.Hostname(), host) {
			return true
		}
	}
	return false
}

// Image proxies a remote image through the server so browsers never need to
// call the source directly. Hosts are restricted to the instance or explicit
// allowedHosts entries.
func (m *Manager) Image(ctx context.Context, id, rawURL, referer string) ([]byte, string, error) {
	instance, provider, err := m.Resolve(id)
	if err != nil {
		return nil, "", err
	}
	if !Supports(provider, CapImage) {
		return nil, "", fmt.Errorf("source does not support image proxy")
	}
	if !imageHostAllowed(instance, rawURL) {
		return nil, "", fmt.Errorf("image host is not allowed for this source")
	}
	key := cacheKindKey("image", instance.ID, rawURL)
	if data, ok := m.images.Get(key); ok {
		return data, imageMediaType(data), nil
	}
	data, mediaType, err := provider.Image(ctx, rawURL, referer)
	if err != nil {
		return nil, "", err
	}
	_ = m.images.Put(key, data)
	return data, mediaType, nil
}

func imageMediaType(data []byte) string {
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return "image/jpeg"
	}
	if len(data) >= 8 && string(data[:8]) == "\x89PNG\r\n\x1a\n" {
		return "image/png"
	}
	if len(data) >= 6 && (string(data[:6]) == "GIF87a" || string(data[:6]) == "GIF89a") {
		return "image/gif"
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return "image/webp"
	}
	return "application/octet-stream"
}

// CacheStats exposes cache size for the admin API.
func (m *Manager) CacheStats() map[string]interface{} {
	details, detailBytes := m.details.Stats()
	manifests, manifestBytes := m.manifests.Stats()
	contents, contentBytes := m.contents.Stats()
	images, imageBytes := m.images.Stats()
	return map[string]interface{}{
		"details":   map[string]interface{}{"entries": details, "bytes": detailBytes},
		"manifests": map[string]interface{}{"entries": manifests, "bytes": manifestBytes},
		"contents":  map[string]interface{}{"entries": contents, "bytes": contentBytes},
		"images":    map[string]interface{}{"entries": images, "bytes": imageBytes},
	}
}

// ClearCache drops all cached online content.
func (m *Manager) ClearCache() error {
	for _, cache := range []*Cache{m.details, m.manifests, m.contents, m.images} {
		if err := cache.Clear(); err != nil {
			return err
		}
	}
	return nil
}
