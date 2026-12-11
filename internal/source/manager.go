package source

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// Manager wraps providers with policy checks and caching. HTTP handlers should
// always go through it rather than calling a Provider directly.
type Manager struct {
	details   *Cache
	manifests *Cache
	contents  *Cache
	images    *Cache

	// Shelf books get a durable copy as well: detail, table of contents and
	// chapter text live in a per-book shard that never expires, so opening a
	// book from 在线书库 does not wait for the source to answer again. The
	// shard is removed together with the book.
	bookDetails   *Cache
	bookManifests *Cache
	bookContents  *Cache

	// flights dedupes concurrent upstream fetches of the same cache key, which
	// also covers background refreshes of stale shelf manifests.
	flightMu sync.Mutex
	flights  map[string]*fetchFlight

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
		details:       NewCache(filepath.Join(root, "detail"), 30*time.Minute),
		manifests:     NewCache(filepath.Join(root, "manifest"), 30*time.Minute),
		contents:      NewCache(filepath.Join(root, "content"), time.Hour),
		images:        NewCache(filepath.Join(root, "image"), 12*time.Hour),
		bookDetails:   NewCache(filepath.Join(root, "book", "detail"), 0),
		bookManifests: NewCache(filepath.Join(root, "book", "manifest"), 0),
		bookContents:  NewCache(filepath.Join(root, "book", "content"), 0),
		flights:       map[string]*fetchFlight{},
		searchCache:   map[string]cachedSearch{},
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

// manifestRefreshAfter is how old a shelf book's table of contents may get
// before it is refreshed in the background. The stale copy is still served, so
// the wait happens off the critical path.
const manifestRefreshAfter = 12 * time.Hour

// bookOwner hashes one book's identity into a single path segment.
func bookOwner(instanceID, ref string) string {
	sum := sha256.Sum256([]byte(instanceID + "\x00" + ref))
	return hex.EncodeToString(sum[:])[:24]
}

// bookShard reports the durable shard of a shelf book. Books that are only
// being browsed keep using the shared TTL cache: a stray click must not leave
// permanent files behind.
func (m *Manager) bookShard(instanceID, ref string) (string, bool) {
	if instanceID == "" || ref == "" {
		return "", false
	}
	inLibrary, err := store.OnlineComicInLibrary(VirtualID(instanceID, ref))
	if err != nil || !inLibrary {
		return "", false
	}
	return bookOwner(instanceID, ref), true
}

// fetchFlight is one in-flight upstream fetch that other callers wait on.
type fetchFlight struct {
	done chan struct{}
	val  any
	err  error
}

// fetchOnce runs fn at most once per key: the first caller downloads the page
// and everybody else waits for that same result. A reader page load asks for
// the same book from several handlers at once, so without this the slow source
// answers two or three identical requests.
//
// The leader's request context is detached: one tab navigating away must not
// cancel a fetch other callers are still waiting for.
func (m *Manager) fetchOnce(ctx context.Context, key string, fn func(context.Context) (any, error)) (any, error) {
	m.flightMu.Lock()
	if m.flights == nil {
		m.flights = map[string]*fetchFlight{}
	}
	if flight, ok := m.flights[key]; ok {
		m.flightMu.Unlock()
		select {
		case <-flight.done:
			return flight.val, flight.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	flight := &fetchFlight{done: make(chan struct{})}
	m.flights[key] = flight
	m.flightMu.Unlock()

	fetchCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 90*time.Second)
	val, err := fn(fetchCtx)
	cancel()
	flight.val, flight.err = val, err
	close(flight.done)

	m.flightMu.Lock()
	delete(m.flights, key)
	m.flightMu.Unlock()
	return val, err
}

// storeSnapshot writes one snapshot into the durable shard or the shared cache.
func (m *Manager) storeSnapshot(durable bool, shard string, lib, shared *Cache, key string, data []byte) {
	if durable {
		_ = lib.PutIn(shard, key, data)
		return
	}
	_ = shared.Put(key, data)
}

// DropBook removes every durable snapshot of one online book. It is called when
// the book is deleted so the cache cannot outlive the shelf row.
func (m *Manager) DropBook(instanceID, ref string) {
	if instanceID == "" || ref == "" {
		return
	}
	owner := bookOwner(instanceID, ref)
	for _, cache := range []*Cache{m.bookDetails, m.bookManifests, m.bookContents} {
		_ = cache.RemoveOwner(owner)
	}
	// Short-lived copies of the same book go too, so a deleted book cannot be
	// resurrected from cache by a stale tab.
	_ = m.details.Delete(cacheKindKey("detail", instanceID, ref))
	_ = m.manifests.Delete(cacheKindKey("manifest", instanceID, ref))
}

// DropBookContents drops only the cached chapter bodies of one book, which is
// what the reader's "清空本书缓存" action asks for.
func (m *Manager) DropBookContents(instanceID, ref string) {
	if instanceID == "" || ref == "" {
		return
	}
	_ = m.bookContents.RemoveOwner(bookOwner(instanceID, ref))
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
	shard, durable := m.bookShard(instance.ID, ref)
	if durable {
		if data, ok := m.bookDetails.GetIn(shard, key); ok {
			var cached Book
			if json.Unmarshal(data, &cached) == nil {
				return &cached, nil
			}
		}
		// Promote the snapshot taken while the book was only being browsed, so
		// adding it to the shelf does not cost one more upstream fetch.
		if data, ok := m.details.Get(key); ok {
			var cached Book
			if json.Unmarshal(data, &cached) == nil {
				_ = m.bookDetails.PutIn(shard, key, data)
				return &cached, nil
			}
		}
	} else if data, ok := m.details.Get(key); ok {
		var cached Book
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	value, err := m.fetchOnce(ctx, key, func(fetchCtx context.Context) (any, error) {
		book, err := provider.Detail(fetchCtx, ref)
		if err != nil {
			return nil, err
		}
		if data, err := json.Marshal(book); err == nil {
			m.storeSnapshot(durable, shard, m.bookDetails, m.details, key, data)
		}
		return book, nil
	})
	if err != nil {
		return nil, err
	}
	book, _ := value.(*Book)
	if book == nil {
		return nil, fmt.Errorf("source returned no book metadata")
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
	if shard, durable := m.bookShard(instance.ID, ref); durable {
		// A refresh means "re-read this book", so the durable copies go too;
		// the table of contents is dropped as well so new chapters show up.
		_ = m.bookDetails.DeleteIn(shard, cacheKindKey("detail", instance.ID, ref))
		_ = m.bookManifests.DeleteIn(shard, cacheKindKey("manifest", instance.ID, ref))
	}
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
	shard, durable := m.bookShard(instance.ID, ref)
	if durable {
		if data, age, ok := m.bookManifests.GetInWithAge(shard, key); ok {
			var cached Manifest
			if json.Unmarshal(data, &cached) == nil {
				// Serve the shelf copy at once and let a slow catalog refresh
				// happen in the background, so re-opening never blocks on the
				// source site again.
				if age > manifestRefreshAfter {
					m.refreshManifest(shard, instance.ID, ref, key)
				}
				return &cached, nil
			}
		}
		if data, ok := m.manifests.Get(key); ok {
			var cached Manifest
			if json.Unmarshal(data, &cached) == nil {
				_ = m.bookManifests.PutIn(shard, key, data)
				return &cached, nil
			}
		}
	} else if data, ok := m.manifests.Get(key); ok {
		var cached Manifest
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	value, err := m.fetchOnce(ctx, key, func(fetchCtx context.Context) (any, error) {
		manifest, err := provider.Manifest(fetchCtx, ref)
		if err != nil {
			return nil, err
		}
		if data, err := json.Marshal(manifest); err == nil {
			m.storeSnapshot(durable, shard, m.bookManifests, m.manifests, key, data)
		}
		return manifest, nil
	})
	if err != nil {
		return nil, err
	}
	manifest, _ := value.(*Manifest)
	if manifest == nil {
		return nil, fmt.Errorf("source returned no table of contents")
	}
	return manifest, nil
}

// refreshManifest re-reads a shelf book's table of contents in the background.
// At most one refresh per book runs at a time; a failure keeps the copy that is
// already on disk.
func (m *Manager) refreshManifest(shard, instanceID, ref, key string) {
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		_, provider, err := m.Resolve(instanceID)
		if err != nil {
			return
		}
		// fetchOnce keeps this from racing with a reader that opened the book
		// in the same moment, and from firing again while it is still running.
		_, _ = m.fetchOnce(ctx, key, func(fetchCtx context.Context) (any, error) {
			manifest, err := provider.Manifest(fetchCtx, ref)
			if err != nil || manifest == nil || len(manifest.Items) == 0 {
				return nil, err
			}
			if data, err := json.Marshal(manifest); err == nil {
				_ = m.bookManifests.PutIn(shard, key, data)
			}
			return manifest, nil
		})
	}()
}

// WarmBook pre-reads a freshly shelved book in the background so the first open
// does not have to wait for the source. Failures are ignored: the reader simply
// falls back to a live fetch.
func (m *Manager) WarmBook(instanceID, ref string) {
	if instanceID == "" || ref == "" {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		if _, err := m.Detail(ctx, instanceID, ref); err != nil {
			return
		}
		_, _ = m.Manifest(ctx, instanceID, ref)
	}()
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
	shard, durable := m.bookShard(instance.ID, bookRef)
	if durable {
		if data, ok := m.bookContents.GetIn(shard, key); ok {
			var cached Content
			if json.Unmarshal(data, &cached) == nil {
				return &cached, nil
			}
		}
	} else if data, ok := m.contents.Get(key); ok {
		var cached Content
		if json.Unmarshal(data, &cached) == nil {
			return &cached, nil
		}
	}
	value, err := m.fetchOnce(ctx, key, func(fetchCtx context.Context) (any, error) {
		content, err := provider.Content(fetchCtx, bookRef, itemRef)
		if err != nil {
			return nil, err
		}
		if data, err := json.Marshal(content); err == nil {
			m.storeSnapshot(durable, shard, m.bookContents, m.contents, key, data)
		}
		return content, nil
	})
	if err != nil {
		return nil, err
	}
	content, _ := value.(*Content)
	if content == nil {
		return nil, fmt.Errorf("source returned no chapter content")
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
	if shard, durable := m.bookShard(instance.ID, bookRef); durable {
		_ = m.bookContents.DeleteIn(shard, cacheKindKey("content", instance.ID, bookRef, itemRef))
	}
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

// imageHostAllowedByProvider lets a built-in adapter (Bika / JM) validate the
// host itself. Their image CDNs rotate, so an instance-level allowlist cannot
// express them; the adapter keeps the set of hosts it has actually received.
func imageHostAllowedByProvider(provider Provider, rawURL string) bool {
	validator, ok := provider.(ImageHostValidator)
	return ok && validator.ValidateImageHost(rawURL)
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
	if !imageHostAllowed(instance, rawURL) && !imageHostAllowedByProvider(provider, rawURL) {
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
	// Shelf-book shards are counted with their kind: the admin panel shows one
	// number per kind and "清空缓存" clears both areas.
	for _, extra := range []struct {
		cache *Cache
		count *int
		size  *int64
	}{
		{m.bookDetails, &details, &detailBytes},
		{m.bookManifests, &manifests, &manifestBytes},
		{m.bookContents, &contents, &contentBytes},
	} {
		count, size := extra.cache.Stats()
		*extra.count += count
		*extra.size += size
	}
	return map[string]interface{}{
		"details":   map[string]interface{}{"entries": details, "bytes": detailBytes},
		"manifests": map[string]interface{}{"entries": manifests, "bytes": manifestBytes},
		"contents":  map[string]interface{}{"entries": contents, "bytes": contentBytes},
		"images":    map[string]interface{}{"entries": images, "bytes": imageBytes},
	}
}

// ClearCache drops all cached online content.
func (m *Manager) ClearCache() error {
	for _, cache := range []*Cache{m.details, m.manifests, m.contents, m.images,
		m.bookDetails, m.bookManifests, m.bookContents} {
		if err := cache.Clear(); err != nil {
			return err
		}
	}
	return nil
}
