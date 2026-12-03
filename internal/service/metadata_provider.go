package service

import "sync"

// MetadataProvider is the common contract for metadata sources. Search returns
// a partial metadata list; the existing relevance sort and apply logic consume
// it unchanged. Providers declare a content type so generic callers can avoid
// querying novel-only or comic-only sources.
type MetadataProvider interface {
	ID() string
	DisplayName() string
	ContentType() string // "comic" | "novel" | "both"
	Enabled() bool
	Search(query, lang string) []ComicMetadata
}

type funcMetadataProvider struct {
	id          string
	displayName string
	contentType string
	enabled     func() bool
	search      func(query, lang string) []ComicMetadata
}

func (p funcMetadataProvider) ID() string                           { return p.id }
func (p funcMetadataProvider) DisplayName() string                  { return p.displayName }
func (p funcMetadataProvider) ContentType() string                  { return p.contentType }
func (p funcMetadataProvider) Enabled() bool                        { return p.enabled == nil || p.enabled() }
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
