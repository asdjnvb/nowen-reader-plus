package source

import (
	"context"
	"fmt"
	"net/url"
	"regexp"
	"strings"

	"golang.org/x/net/html"
)

// Generic adapter reads static HTML pages using configurable selectors.
// It never executes JavaScript; sites that require rendering are unsupported.
type genericProvider struct {
	instance Instance
	base     *url.URL
	rules    genericRules
}

type genericRules struct {
	SearchURL string

	SearchItem  string
	SearchTitle string
	SearchLink  string
	SearchCover string

	DetailTitle       string
	DetailAuthor      string
	DetailCover       string
	DetailDescription string

	ManifestItem  string
	ManifestTitle string
	ManifestLink  string

	ContentText  string
	ContentImage string
	ImageAttr    string
}

func genericRulesFrom(instance Instance) genericRules {
	opt := func(key, fallback string) string {
		if value := strings.TrimSpace(instance.Options[key]); value != "" {
			return value
		}
		return fallback
	}
	return genericRules{
		SearchURL:         opt("searchUrl", ""),
		SearchItem:        opt("searchItem", ""),
		SearchTitle:       opt("searchTitle", "a"),
		SearchLink:        opt("searchLink", "a"),
		SearchCover:       opt("searchCover", "img"),
		DetailTitle:       opt("detailTitle", "h1"),
		DetailAuthor:      opt("detailAuthor", ""),
		DetailCover:       opt("detailCover", "img"),
		DetailDescription: opt("detailDescription", ""),
		ManifestItem:      opt("manifestItem", ""),
		ManifestTitle:     opt("manifestTitle", "a"),
		ManifestLink:      opt("manifestLink", "a"),
		ContentText:       opt("contentText", ""),
		ContentImage:      opt("contentImage", "img"),
		ImageAttr:         opt("imageAttr", "src"),
	}
}

func newGenericProvider(instance Instance) (Provider, error) {
	base, err := url.Parse(strings.TrimRight(instance.BaseURL, "/") + "/")
	if err != nil {
		return nil, fmt.Errorf("invalid base URL: %w", err)
	}
	return genericProvider{instance: instance, base: base, rules: genericRulesFrom(instance)}, nil
}

func (p genericProvider) Descriptor() Descriptor {
	return Descriptor{
		ID:           "generic",
		Name:         "通用 HTML 规则",
		Version:      "1.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage},
		Adult:        p.instance.Adult,
	}
}

var (
	partRe     = regexp.MustCompile(`^([a-zA-Z0-9_-]+)?((?:\.[a-zA-Z0-9_-]+)*)(?:#([a-zA-Z0-9_-]+))?(?:\[([a-zA-Z0-9_-]+)(?:=([^\]]+))?\])?$`)
	selectorRe = regexp.MustCompile(`\s+`)
	htmlTagRe  = regexp.MustCompile(`<[^>]+>`)
)

type selectorPart struct {
	tag       string
	classes   []string
	id        string
	attr      string
	attrValue string
}

func parsePart(raw string) (selectorPart, bool) {
	match := partRe.FindStringSubmatch(strings.TrimSpace(raw))
	if match == nil {
		return selectorPart{}, false
	}
	part := selectorPart{tag: match[1], id: match[3], attr: match[4], attrValue: match[5]}
	if match[2] != "" {
		for _, cls := range strings.Split(match[2], ".") {
			if cls != "" {
				part.classes = append(part.classes, cls)
			}
		}
	}
	if part.tag == "" && len(part.classes) == 0 && part.id == "" && part.attr == "" {
		return selectorPart{}, false
	}
	return part, true
}

func nodeAttr(node *html.Node, key string) string {
	for _, attr := range node.Attr {
		if strings.EqualFold(attr.Key, key) {
			return attr.Val
		}
	}
	return ""
}

func hasClass(node *html.Node, class string) bool {
	for _, candidate := range strings.Fields(nodeAttr(node, "class")) {
		if candidate == class {
			return true
		}
	}
	return false
}

func matchPart(node *html.Node, part selectorPart) bool {
	if node.Type != html.ElementNode {
		return false
	}
	if part.tag != "" && !strings.EqualFold(node.Data, part.tag) {
		return false
	}
	for _, class := range part.classes {
		if !hasClass(node, class) {
			return false
		}
	}
	if part.id != "" && nodeAttr(node, "id") != part.id {
		return false
	}
	if part.attr != "" {
		value := nodeAttr(node, part.attr)
		if value == "" && part.attr != "href" && part.attr != "src" {
			return false
		}
		if part.attrValue != "" && value != part.attrValue {
			return false
		}
	}
	return true
}

// selectNodes supports a practical CSS subset: tag, .class, #id, [attr=value]
// and descendant combinators. Complex pseudo selectors are intentionally out.
func selectNodes(root *html.Node, selector string) []*html.Node {
	if strings.TrimSpace(selector) == "" || root == nil {
		return nil
	}
	parts := selectorRe.Split(strings.TrimSpace(selector), -1)
	parsed := make([]selectorPart, 0, len(parts))
	for _, raw := range parts {
		part, ok := parsePart(raw)
		if !ok {
			return nil
		}
		parsed = append(parsed, part)
	}
	current := []*html.Node{root}
	for _, part := range parsed {
		next := []*html.Node{}
		for _, node := range current {
			var walk func(*html.Node)
			walk = func(candidate *html.Node) {
				if candidate != node && matchPart(candidate, part) {
					next = append(next, candidate)
				}
				for child := candidate.FirstChild; child != nil; child = child.NextSibling {
					walk(child)
				}
			}
			walk(node)
		}
		current = next
		if len(current) == 0 {
			return nil
		}
	}
	return current
}

func nodeText(node *html.Node) string {
	if node == nil {
		return ""
	}
	if node.Type == html.TextNode {
		return node.Data
	}
	var builder strings.Builder
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		builder.WriteString(nodeText(child))
	}
	return builder.String()
}

func firstText(nodes []*html.Node) string {
	for _, node := range nodes {
		if text := strings.TrimSpace(nodeText(node)); text != "" {
			return text
		}
	}
	return ""
}

func firstAttr(nodes []*html.Node, keys ...string) string {
	for _, node := range nodes {
		for _, key := range keys {
			if value := strings.TrimSpace(nodeAttr(node, key)); value != "" {
				return value
			}
		}
	}
	return ""
}

func (p genericProvider) resolve(raw string) string {
	if raw == "" {
		return ""
	}
	ref, err := url.Parse(raw)
	if err != nil {
		return raw
	}
	return p.base.ResolveReference(ref).String()
}

func (p genericProvider) parsePage(ctx context.Context, rawURL string) (*html.Node, string, error) {
	target := p.resolve(rawURL)
	data, _, err := Fetch(ctx, target, p.instance.BaseURL, DefaultMaxPageBytes)
	if err != nil {
		return nil, "", err
	}
	doc, err := html.Parse(strings.NewReader(string(data)))
	if err != nil {
		return nil, "", fmt.Errorf("parse HTML: %w", err)
	}
	return doc, target, nil
}

func (p genericProvider) Search(ctx context.Context, query string, page int) ([]Book, error) {
	if p.rules.SearchURL == "" || p.rules.SearchItem == "" {
		return nil, fmt.Errorf("generic source needs searchUrl and searchItem options")
	}
	if strings.TrimSpace(query) == "" {
		return nil, fmt.Errorf("search query is required")
	}
	template := strings.NewReplacer(
		"{query}", url.QueryEscape(query),
		"{page}", fmt.Sprintf("%d", page),
	).Replace(p.rules.SearchURL)
	doc, pageURL, err := p.parsePage(ctx, template)
	if err != nil {
		return nil, err
	}
	books := []Book{}
	for _, item := range selectNodes(doc, p.rules.SearchItem) {
		title := firstText(selectNodes(item, p.rules.SearchTitle))
		link := firstAttr(selectNodes(item, p.rules.SearchLink), "href")
		if title == "" || link == "" {
			continue
		}
		cover := firstAttr(selectNodes(item, p.rules.SearchCover), p.rules.ImageAttr, "src", "data-src")
		books = append(books, Book{
			ID:       p.resolve(link),
			Title:    title,
			CoverURL: p.resolve(cover),
			Type:     p.optionType(),
			SourceID: p.instance.ID,
		})
	}
	_ = pageURL
	return books, nil
}

func (p genericProvider) optionType() string {
	if strings.EqualFold(p.instance.Options["type"], "comic") {
		return "comic"
	}
	return "novel"
}

func (p genericProvider) Detail(ctx context.Context, ref string) (*Book, error) {
	doc, _, err := p.parsePage(ctx, ref)
	if err != nil {
		return nil, err
	}
	title := firstText(selectNodes(doc, p.rules.DetailTitle))
	if title == "" {
		return nil, fmt.Errorf("detail title not found")
	}
	author := ""
	if p.rules.DetailAuthor != "" {
		author = firstText(selectNodes(doc, p.rules.DetailAuthor))
	}
	cover := firstAttr(selectNodes(doc, p.rules.DetailCover), p.rules.ImageAttr, "src", "data-src")
	description := ""
	if p.rules.DetailDescription != "" {
		description = firstText(selectNodes(doc, p.rules.DetailDescription))
	}
	return &Book{
		ID:          p.resolve(ref),
		Title:       title,
		Author:      author,
		Description: strings.TrimSpace(htmlTagRe.ReplaceAllString(description, " ")),
		CoverURL:    p.resolve(cover),
		Type:        p.optionType(),
		SourceID:    p.instance.ID,
	}, nil
}

func (p genericProvider) Manifest(ctx context.Context, ref string) (*Manifest, error) {
	if p.rules.ManifestItem == "" {
		return nil, fmt.Errorf("generic source needs manifestItem option")
	}
	doc, _, err := p.parsePage(ctx, ref)
	if err != nil {
		return nil, err
	}
	items := []ManifestItem{}
	for _, node := range selectNodes(doc, p.rules.ManifestItem) {
		title := firstText(selectNodes(node, p.rules.ManifestTitle))
		link := firstAttr(selectNodes(node, p.rules.ManifestLink), "href", "src", "data-src")
		if link == "" {
			continue
		}
		if title == "" {
			title = fmt.Sprintf("第 %d 章", len(items)+1)
		}
		kind := "chapter"
		if p.optionType() == "comic" {
			kind = "page"
		}
		items = append(items, ManifestItem{
			Seq:   len(items) + 1,
			Title: title,
			Ref:   p.resolve(link),
			Kind:  kind,
		})
	}
	if len(items) == 0 {
		return nil, fmt.Errorf("no chapters or pages found")
	}
	return &Manifest{Items: items}, nil
}

func (p genericProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	doc, _, err := p.parsePage(ctx, itemRef)
	if err != nil {
		return nil, err
	}
	if images := selectNodes(doc, p.rules.ContentImage); len(images) > 0 {
		raw := firstAttr(images, p.rules.ImageAttr, "src", "data-src")
		if raw != "" {
			return &Content{Images: []string{p.resolve(raw)}}, nil
		}
	}
	if p.rules.ContentText != "" {
		var builder strings.Builder
		for _, node := range selectNodes(doc, p.rules.ContentText) {
			builder.WriteString(nodeText(node))
			builder.WriteString("\n")
		}
		if text := strings.TrimSpace(builder.String()); text != "" {
			return &Content{Text: text}, nil
		}
	}
	return &Content{Text: strings.TrimSpace(nodeText(doc))}, nil
}

func (p genericProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	if referer == "" {
		referer = p.instance.BaseURL
	}
	return Fetch(ctx, p.resolve(rawURL), referer, DefaultMaxImageBytes)
}

func init() {
	_ = RegisterFactory("generic", Descriptor{
		ID:           "generic",
		Name:         "通用 HTML 规则",
		Version:      "1.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage},
	}, newGenericProvider)
}
