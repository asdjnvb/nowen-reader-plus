package source

import (
	"context"
	"encoding/xml"
	"fmt"
	"net/url"
	"regexp"
	"strings"
)

// OPDS adapter reads Atom feeds (OPDS 1.x/2.x). A chapter or page is an Atom
// entry; its alternate link is used as the normalized item reference.
type opdsProvider struct {
	instance Instance
	base     *url.URL
}

type atomLink struct {
	Rel  string `xml:"rel,attr"`
	Href string `xml:"href,attr"`
	Type string `xml:"type,attr"`
}

type atomAuthor struct {
	Name string `xml:"name"`
}

type atomContent struct {
	Type  string `xml:"type,attr"`
	Src   string `xml:"src,attr"`
	Value string `xml:",chardata"`
}

type atomCategory struct {
	Term string `xml:"term,attr"`
}

type atomEntry struct {
	XMLName    xml.Name       `xml:"entry"`
	Title      string         `xml:"title"`
	ID         string         `xml:"id"`
	Links      []atomLink     `xml:"link"`
	Author     atomAuthor     `xml:"author"`
	Summary    string         `xml:"summary"`
	Content    atomContent    `xml:"content"`
	Categories []atomCategory `xml:"category"`
}

type atomFeed struct {
	XMLName xml.Name    `xml:"feed"`
	Title   string      `xml:"title"`
	Links   []atomLink  `xml:"link"`
	Entries []atomEntry `xml:"entry"`
}

type openSearchDescription struct {
	URLs []struct {
		Type     string `xml:"type,attr"`
		Template string `xml:"template,attr"`
	} `xml:"Url"`
}

var opdsTagRe = regexp.MustCompile(`<[^>]+>`)

func newOPDSProvider(instance Instance) (Provider, error) {
	base, err := url.Parse(strings.TrimRight(instance.BaseURL, "/") + "/")
	if err != nil {
		return nil, fmt.Errorf("invalid base URL: %w", err)
	}
	return opdsProvider{instance: instance, base: base}, nil
}

func (p opdsProvider) Descriptor() Descriptor {
	return Descriptor{
		ID:           "opds",
		Name:         "OPDS 目录",
		Version:      "1.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage},
		Adult:        p.instance.Adult,
	}
}

func (p opdsProvider) resolve(raw string) string {
	if raw == "" {
		return ""
	}
	ref, err := url.Parse(raw)
	if err != nil {
		return raw
	}
	return p.base.ResolveReference(ref).String()
}

func parseAtomFeed(data []byte) (*atomFeed, error) {
	var feed atomFeed
	if err := xml.Unmarshal(data, &feed); err == nil && feed.XMLName.Local == "feed" {
		return &feed, nil
	}
	var entry atomEntry
	if err := xml.Unmarshal(data, &entry); err == nil && entry.XMLName.Local == "entry" {
		return &atomFeed{Entries: []atomEntry{entry}}, nil
	}
	return nil, fmt.Errorf("response is not an Atom feed or entry")
}

func firstLink(entry atomEntry, rels ...string) string {
	for _, rel := range rels {
		for _, link := range entry.Links {
			if strings.EqualFold(link.Rel, rel) && link.Href != "" {
				return link.Href
			}
		}
	}
	return ""
}

func alternateLink(entry atomEntry) string {
	if href := firstLink(entry, "alternate"); href != "" {
		return href
	}
	for _, link := range entry.Links {
		if link.Href != "" && link.Rel == "" {
			return link.Href
		}
	}
	return entry.ID
}

func entryType(entry atomEntry) string {
	for _, link := range entry.Links {
		if strings.HasPrefix(strings.ToLower(link.Type), "image/") {
			return "comic"
		}
	}
	for _, category := range entry.Categories {
		term := strings.ToLower(category.Term)
		if strings.Contains(term, "comic") || strings.Contains(term, "manga") {
			return "comic"
		}
	}
	return "novel"
}

func (p opdsProvider) entryToBook(entry atomEntry) Book {
	cover := firstLink(entry, "http://opds-spec.org/image", "http://opds-spec.org/image/thumbnail", "image")
	return Book{
		ID:          p.resolve(alternateLink(entry)),
		Title:       strings.TrimSpace(entry.Title),
		Author:      strings.TrimSpace(entry.Author.Name),
		Description: strings.TrimSpace(opdsTagRe.ReplaceAllString(entry.Summary, " ")),
		CoverURL:    p.resolve(cover),
		Type:        entryType(entry),
		SourceID:    p.instance.ID,
	}
}

func (p opdsProvider) searchURL(ctx context.Context, query string, page int) (string, error) {
	feedData, _, err := Fetch(ctx, p.instance.BaseURL, p.instance.BaseURL, DefaultMaxPageBytes)
	if err != nil {
		return "", err
	}
	feed, err := parseAtomFeed(feedData)
	if err != nil {
		return "", err
	}
	for _, link := range feed.Links {
		if !strings.EqualFold(link.Rel, "search") {
			continue
		}
		if strings.Contains(strings.ToLower(link.Type), "opensearchdescription") {
			descData, _, err := Fetch(ctx, p.resolve(link.Href), p.instance.BaseURL, DefaultMaxPageBytes)
			if err != nil {
				return "", err
			}
			var desc openSearchDescription
			if err := xml.Unmarshal(descData, &desc); err == nil {
				for _, candidate := range desc.URLs {
					if strings.Contains(candidate.Type, "atom") && candidate.Template != "" {
						return p.fillTemplate(candidate.Template, query, page), nil
					}
				}
			}
			continue
		}
		if strings.Contains(strings.ToLower(link.Type), "atom") && link.Href != "" {
			template := link.Href
			if !strings.Contains(template, "{") {
				separator := "?"
				if strings.Contains(template, "?") {
					separator = "&"
				}
				template += separator + "q={searchTerms}"
			}
			return p.fillTemplate(template, query, page), nil
		}
	}
	separator := "?"
	if strings.Contains(p.instance.BaseURL, "?") {
		separator = "&"
	}
	return p.instance.BaseURL + separator + "q=" + url.QueryEscape(query), nil
}

func (p opdsProvider) fillTemplate(template, query string, page int) string {
	start := ""
	if page > 1 {
		start = fmt.Sprintf("%d", (page-1)*20)
	}
	replacer := strings.NewReplacer(
		"{searchTerms}", url.QueryEscape(query),
		"{page}", fmt.Sprintf("%d", page),
		"{startIndex}", start,
		"{count}", "20",
		"{searchType}", "title",
	)
	return p.resolve(replacer.Replace(template))
}

func (p opdsProvider) Search(ctx context.Context, query string, page int) ([]Book, error) {
	if strings.TrimSpace(query) == "" {
		return nil, fmt.Errorf("search query is required")
	}
	searchURL, err := p.searchURL(ctx, query, page)
	if err != nil {
		return nil, err
	}
	data, _, err := Fetch(ctx, searchURL, p.instance.BaseURL, DefaultMaxPageBytes)
	if err != nil {
		return nil, err
	}
	feed, err := parseAtomFeed(data)
	if err != nil {
		return nil, err
	}
	books := make([]Book, 0, len(feed.Entries))
	for _, entry := range feed.Entries {
		book := p.entryToBook(entry)
		if book.Title != "" {
			books = append(books, book)
		}
	}
	return books, nil
}

func (p opdsProvider) Detail(ctx context.Context, ref string) (*Book, error) {
	target := p.resolve(ref)
	data, _, err := Fetch(ctx, target, p.instance.BaseURL, DefaultMaxPageBytes)
	if err != nil {
		return nil, err
	}
	feed, err := parseAtomFeed(data)
	if err != nil {
		return nil, err
	}
	if len(feed.Entries) == 0 {
		return nil, fmt.Errorf("no book entry at %s", target)
	}
	book := p.entryToBook(feed.Entries[0])
	if book.ID == "" {
		book.ID = target
	}
	book.SourceID = p.instance.ID
	return &book, nil
}

func (p opdsProvider) Manifest(ctx context.Context, ref string) (*Manifest, error) {
	target := p.resolve(ref)
	data, _, err := Fetch(ctx, target, p.instance.BaseURL, DefaultMaxPageBytes)
	if err != nil {
		return nil, err
	}
	feed, err := parseAtomFeed(data)
	if err != nil {
		return nil, err
	}
	items := make([]ManifestItem, 0, len(feed.Entries))
	for _, entry := range feed.Entries {
		itemRef := ""
		if cover := firstLink(entry, "http://opds-spec.org/image", "image"); cover != "" {
			itemRef = cover
		} else {
			itemRef = alternateLink(entry)
		}
		if itemRef == "" {
			continue
		}
		kind := "chapter"
		if strings.HasPrefix(strings.ToLower(firstLink(entry, "http://opds-spec.org/image", "image")), "http") ||
			strings.HasPrefix(strings.ToLower(entry.Content.Type), "image/") {
			kind = "page"
		}
		items = append(items, ManifestItem{
			Seq:       len(items) + 1,
			ID:        entry.ID,
			Title:     strings.TrimSpace(entry.Title),
			Ref:       p.resolve(itemRef),
			Kind:      kind,
			MediaType: entry.Content.Type,
		})
	}
	if len(items) == 0 {
		return nil, fmt.Errorf("no chapters or pages found")
	}
	return &Manifest{Items: items, Version: feed.Title}, nil
}

func (p opdsProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	target := p.resolve(itemRef)
	data, contentType, err := Fetch(ctx, target, p.resolve(bookRef), DefaultMaxPageBytes)
	if err != nil {
		return nil, err
	}
	if strings.HasPrefix(strings.ToLower(contentType), "image/") {
		return &Content{Images: []string{target}, MediaType: contentType}, nil
	}
	feed, err := parseAtomFeed(data)
	if err != nil {
		// Plain XHTML/HTML chapter: strip tags and keep readable text.
		return &Content{Text: strings.TrimSpace(opdsTagRe.ReplaceAllString(string(data), "\n")), MediaType: contentType}, nil
	}
	if len(feed.Entries) == 0 {
		return nil, fmt.Errorf("no content entry at %s", target)
	}
	entry := feed.Entries[0]
	body := entry.Content.Value
	if entry.Content.Src != "" {
		src := p.resolve(entry.Content.Src)
		imageData, mediaType, err := Fetch(ctx, src, target, DefaultMaxPageBytes)
		if err == nil && strings.HasPrefix(strings.ToLower(mediaType), "image/") {
			return &Content{Images: []string{src}, MediaType: mediaType}, nil
		}
		_ = imageData
	}
	if body == "" {
		body = entry.Summary
	}
	return &Content{
		Text:      strings.TrimSpace(opdsTagRe.ReplaceAllString(body, "\n")),
		MediaType: entry.Content.Type,
	}, nil
}

func (p opdsProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	if referer == "" {
		referer = p.instance.BaseURL
	}
	return Fetch(ctx, p.resolve(rawURL), referer, DefaultMaxImageBytes)
}

func init() {
	_ = RegisterFactory("opds", Descriptor{
		ID:           "opds",
		Name:         "OPDS 目录",
		Version:      "1.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage},
	}, newOPDSProvider)
}
