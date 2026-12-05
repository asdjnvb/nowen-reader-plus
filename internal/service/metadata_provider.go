package service

import (
	"sort"
	"sync"
)

// MetadataProvider is the common contract for metadata sources. Search returns
// a partial metadata list; the existing relevance sort and apply logic consume
// it unchanged. Providers declare a content type so generic callers can avoid
// querying novel-only or comic-only sources.
type MetadataProvider interface {
	ID() string
	DisplayName() string
	ContentType() string // "comic" | "novel" | "both"
	Enabled() bool
	Adult() bool // 成人向数据源，前端据此分组展示
	Search(query, lang string) []ComicMetadata
}

type funcMetadataProvider struct {
	id          string
	displayName string
	contentType string
	enabled     func() bool
	search      func(query, lang string) []ComicMetadata
}

func (p funcMetadataProvider) ID() string          { return p.id }
func (p funcMetadataProvider) DisplayName() string { return p.displayName }
func (p funcMetadataProvider) ContentType() string { return p.contentType }
func (p funcMetadataProvider) Enabled() bool       { return p.enabled == nil || p.enabled() }
func (p funcMetadataProvider) Adult() bool         { return false }
func (p funcMetadataProvider) Search(query, lang string) []ComicMetadata {
	return p.search(query, lang)
}

var (
	metadataProvidersMu sync.RWMutex
	metadataProviders   = map[string]MetadataProvider{}
)

// RegisterMetadataProvider adds or replaces a provider by ID.
func RegisterMetadataProvider(provider MetadataProvider) {
	metadataProvidersMu.Lock()
	defer metadataProvidersMu.Unlock()
	metadataProviders[provider.ID()] = provider
}

func lookupMetadataProvider(id string) (MetadataProvider, bool) {
	metadataProvidersMu.RLock()
	defer metadataProvidersMu.RUnlock()
	provider, ok := metadataProviders[id]
	return provider, ok
}

// MetadataProviderIDs returns a stable snapshot of registered provider IDs.
func MetadataProviderIDs() []string {
	metadataProvidersMu.RLock()
	defer metadataProvidersMu.RUnlock()
	ids := make([]string, 0, len(metadataProviders))
	for id := range metadataProviders {
		ids = append(ids, id)
	}
	return ids
}

// MetadataProviderInfo 描述一个已注册的刮削数据源，供前端渲染可选源列表。
type MetadataProviderInfo struct {
	ID          string `json:"id"`
	DisplayName string `json:"displayName"`
	ContentType string `json:"contentType"`
	Enabled     bool   `json:"enabled"`
	Adult       bool   `json:"adult"`
}

// ListMetadataProviders 返回按 ID 排序的数据源快照。
func ListMetadataProviders() []MetadataProviderInfo {
	metadataProvidersMu.RLock()
	providers := make([]MetadataProvider, 0, len(metadataProviders))
	for _, p := range metadataProviders {
		providers = append(providers, p)
	}
	metadataProvidersMu.RUnlock()

	out := make([]MetadataProviderInfo, 0, len(providers))
	for _, p := range providers {
		out = append(out, MetadataProviderInfo{
			ID:          p.ID(),
			DisplayName: p.DisplayName(),
			ContentType: p.ContentType(),
			Enabled:     p.Enabled(),
			Adult:       p.Adult(),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

func init() {
	for _, provider := range []funcMetadataProvider{
		{id: "anilist", displayName: "AniList", contentType: "comic", search: SearchAniList},
		{id: "anilist_novel", displayName: "AniList (Novel)", contentType: "novel", search: SearchAniListNovel},
		{id: "bangumi", displayName: "Bangumi", contentType: "comic", search: SearchBangumi},
		{id: "bangumi_novel", displayName: "Bangumi (Novel)", contentType: "novel", search: SearchBangumiNovel},
		{id: "mangadex", displayName: "MangaDex", contentType: "comic", search: SearchMangaDex},
		{id: "mangaupdates", displayName: "MangaUpdates", contentType: "comic", search: SearchMangaUpdates},
		{id: "kitsu", displayName: "Kitsu", contentType: "comic", search: SearchKitsu},
		{id: "googlebooks", displayName: "Google Books", contentType: "novel", search: SearchGoogleBooks},
	} {
		RegisterMetadataProvider(provider)
	}
}
