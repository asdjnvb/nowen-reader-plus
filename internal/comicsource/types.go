// Package comicsource implements the built-in comic providers (Bika / JM)
// used exclusively for **downloading** comics into the local library.
//
// It is intentionally independent from internal/source (Legado online reading
// engine): no instances, no virtual ids, no online reader, no Legado search
// aggregation. Credentials and proxy switches come from the existing site
// settings (metadata scope), so users configure them once under
// 「元数据与翻译」.
package comicsource

import (
	"context"
	"errors"
	"strings"
)

const (
	SourceBika = "bika"
	SourceJM   = "jm"
)

// Book is the provider-neutral search/detail result. Extra metadata fields are
// used when writing ComicInfo.xml and tagging the imported local book.
type Book struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Author      string `json:"author,omitempty"`
	Description string `json:"description,omitempty"`
	CoverURL    string `json:"coverUrl,omitempty"`
	Type        string `json:"type"` // always "comic"
	SourceID    string `json:"sourceId"`

	Categories   []string `json:"categories,omitempty"`
	Tags         []string `json:"tags,omitempty"`
	ChineseTeam  string   `json:"chineseTeam,omitempty"`
	PageCount    int      `json:"pageCount,omitempty"`
	EpisodeCount int      `json:"episodeCount,omitempty"`
	Finished     bool     `json:"finished,omitempty"`
	UpdatedAt    string   `json:"updatedAt,omitempty"`
}

type ManifestItem struct {
	Seq       int    `json:"seq"`
	ID        string `json:"id"`
	Title     string `json:"title"`
	Ref       string `json:"ref"`
	Kind      string `json:"kind"` // "page"
	MediaType string `json:"mediaType,omitempty"`
	Volume    string `json:"volume,omitempty"` // chapter title / label
}

type Manifest struct {
	Items   []ManifestItem `json:"items"`
	Version string         `json:"version,omitempty"`
}

type Content struct {
	Text      string   `json:"text,omitempty"`
	Images    []string `json:"images,omitempty"`
	MediaType string   `json:"mediaType,omitempty"`
}

// Provider is implemented by each built-in download source.
type Provider interface {
	ID() string
	Search(ctx context.Context, query string, page int) ([]Book, error)
	Detail(ctx context.Context, ref string) (*Book, error)
	// Manifest returns every page of the comic in reading order. ManifestItem.Volume
	// carries the chapter label so the downloader can split chapters into files.
	Manifest(ctx context.Context, ref string) (*Manifest, error)
	// Image fetches a page/cover URL (already validated by the provider) and
	// returns bytes plus content type. JM pages are de-scrambled and re-encoded.
	Image(ctx context.Context, rawURL, referer string) ([]byte, string, error)
}

// Instance mirrors the small subset of the online-source instance that the
// provider constructors needed. Built-in comic sources no longer use instances.
type Instance struct {
	BaseURL string
}

// ErrUnknownSource is returned for unsupported source identifiers.
var ErrUnknownSource = errors.New("comicsource: 未知的漫画源")

// New creates a provider by source id ("bika" | "jm").
func New(source string) (Provider, error) {
	switch strings.ToLower(strings.TrimSpace(source)) {
	case SourceBika:
		return newBikaProvider(Instance{})
	case SourceJM:
		return newJMProvider(Instance{})
	}
	return nil, ErrUnknownSource
}

// All returns all supported source ids.
func All() []string { return []string{SourceBika, SourceJM} }

// NormalizeSource validates and lowercases a source identifier.
func NormalizeSource(source string) (string, bool) {
	switch strings.ToLower(strings.TrimSpace(source)) {
	case SourceBika:
		return SourceBika, true
	case SourceJM:
		return SourceJM, true
	}
	return "", false
}
