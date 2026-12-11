// Package source defines the normalized content model used by online books.
// Adapters differ in how they obtain data; the reader-facing layer only ever
// sees Book / Manifest / Content, which keeps the existing novel and comic
// readers unchanged.
package source

import "context"

const (
	CapSearch   = "search"
	CapDetail   = "detail"
	CapManifest = "manifest"
	CapContent  = "content"
	CapImage    = "image"
	CapExplore  = "explore"
)

type Descriptor struct {
	ID           string   `json:"id"`
	Name         string   `json:"name"`
	Version      string   `json:"version"`
	Capabilities []string `json:"capabilities"`
	Adult        bool     `json:"adult,omitempty"`
}

// Book is a provider-scoped reference, not a local library item.
type Book struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Author      string `json:"author,omitempty"`
	Description string `json:"description,omitempty"`
	CoverURL    string `json:"coverUrl,omitempty"`
	Type        string `json:"type"` // "comic" | "novel"
	SourceID    string `json:"sourceId"`
}

type ManifestItem struct {
	Seq       int    `json:"seq"`
	ID        string `json:"id"`
	Title     string `json:"title"`
	Ref       string `json:"ref"`
	Kind      string `json:"kind"` // "chapter" | "page"
	MediaType string `json:"mediaType,omitempty"`
	Volume    string `json:"volume,omitempty"`
}

type Manifest struct {
	Items   []ManifestItem `json:"items"`
	Version string         `json:"version,omitempty"`
}

// Content is the normalized payload for a chapter or a single page.
type Content struct {
	Text      string   `json:"text,omitempty"`
	Images    []string `json:"images,omitempty"`
	MediaType string   `json:"mediaType,omitempty"`
}

// Provider is the capability contract all online sources implement.
// Methods for unsupported capabilities should return an error.
type Provider interface {
	Descriptor() Descriptor
	Search(ctx context.Context, query string, page int) ([]Book, error)
	Detail(ctx context.Context, ref string) (*Book, error)
	Manifest(ctx context.Context, ref string) (*Manifest, error)
	Content(ctx context.Context, bookRef, itemRef string) (*Content, error)
	Image(ctx context.Context, rawURL, referer string) ([]byte, string, error)
}

// ImageHostValidator is an optional Provider capability: the adapter itself
// decides whether an image host may be proxied. Built-in sources (Bika / JM)
// rotate image CDN domains at runtime, so the instance-level allowlist in
// Options cannot describe them; they keep their own set of hosts they have
// actually seen and reject everything else.
type ImageHostValidator interface {
	ValidateImageHost(rawURL string) bool
}

func hasCapability(descriptor Descriptor, capability string) bool {
	for _, name := range descriptor.Capabilities {
		if name == capability {
			return true
		}
	}
	return false
}

func Supports(provider Provider, capability string) bool {
	return provider != nil && hasCapability(provider.Descriptor(), capability)
}
