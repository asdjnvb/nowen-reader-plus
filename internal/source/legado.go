package source

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"strconv"
	"strings"
)

// LegadoProvider adapts a 开源阅读 3.0 (Legado) book source JSON to the
// normalized Provider contract. JavaScript rules are not executed.
type LegadoProvider struct {
	instance Instance
	source   LegadoSource
	base     *url.URL
	headers  map[string]string
}

// parseLegadoHeaders decodes Legado's header field, which is a JSON object
// stored as a string. Malformed headers are ignored rather than blocking the
// whole source.
func parseLegadoHeaders(raw string) map[string]string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	var values map[string]json.RawMessage
	if err := json.Unmarshal([]byte(raw), &values); err != nil {
		return nil
	}
	headers := make(map[string]string, len(values))
	for name, encoded := range values {
		if strings.TrimSpace(name) == "" {
			continue
		}
		var text string
		if err := json.Unmarshal(encoded, &text); err == nil {
			headers[name] = text
			continue
		}
		headers[name] = strings.Trim(string(encoded), `"`)
	}
	return headers
}

func newLegadoProvider(instance Instance) (Provider, error) {
	raw := strings.TrimSpace(instance.Options["legadoJson"])
	if raw == "" {
		return nil, fmt.Errorf("legado source JSON is required in options.legadoJson")
	}
	var book LegadoSource
	if err := json.Unmarshal([]byte(raw), &book); err != nil {
		return nil, fmt.Errorf("invalid legado source JSON: %w", err)
	}
	if book.BookSourceURL == "" {
		book.BookSourceURL = instance.BaseURL
	}
	base, err := url.Parse(strings.TrimRight(book.BookSourceURL, "/") + "/")
	if err != nil {
		return nil, fmt.Errorf("invalid bookSourceUrl: %w", err)
	}
	p := &LegadoProvider{instance: instance, source: book, base: base, headers: parseLegadoHeaders(book.Header)}
	return p, nil
}

func (p *LegadoProvider) Descriptor() Descriptor {
	caps := []string{CapDetail, CapManifest, CapContent, CapImage}
	if strings.TrimSpace(p.source.SearchURL) != "" {
		caps = append(caps, CapSearch)
	}
	if len(p.exploreCategories()) > 0 {
		caps = append(caps, CapExplore)
	}
	return Descriptor{
		ID:           "legado",
		Name:         p.source.BookSourceName,
		Version:      "3.0",
		Capabilities: caps,
		Adult:        p.instance.Adult,
	}
}

func (p *LegadoProvider) resolve(raw string) string {
	if raw == "" {
		return ""
	}
	ref, err := url.Parse(raw)
	if err != nil {
		return raw
	}
	return p.base.ResolveReference(ref).String()
}

// itemContext builds a child evaluation context for one book-list item so
// per-item rules (name/author/coverUrl) only see that item's HTML/JSON.
func itemContext(parent *evalContext, item string) *evalContext {
	return newEvalContext(guessContentType(parent, item), item, parent.baseURL)
}

func guessContentType(parent *evalContext, raw string) string {
	if parent != nil && parent.jsonSource != "" {
		return "application/json"
	}
	trimmed := strings.TrimSpace(raw)
	if trimmed != "" && (trimmed[0] == '{' || trimmed[0] == '[') {
		return "application/json"
	}
	if strings.HasPrefix(strings.ToLower(trimmed), "<!doctype") || strings.HasPrefix(trimmed, "<") {
		return "text/html"
	}
	return "text/html"
}

// fetchAndContext fetches the URL (treating a URL-like rule as the address)
// and returns the parsed evaluation context. Legado rules can also embed a
// URL with a JSON request options suffix; only the leading URL is used.
func (p *LegadoProvider) fetchAndContext(ctx context.Context, rawURL, referer string) (*evalContext, error) {
	target := p.resolve(stripRequestOptions(rawURL))
	data, contentType, err := FetchWithHeaders(ctx, target, referer, DefaultMaxPageBytes, p.headers)
	if err != nil {
		return nil, err
	}
	return newEvalContext(contentType, string(data), target), nil
}

// stripRequestOptions removes Legado's ",{...}" request-option suffix.
func stripRequestOptions(raw string) string {
	if idx := strings.Index(raw, ",{"); idx > 0 {
		return raw[:idx]
	}
	return raw
}

func (p *LegadoProvider) searchURL(query string, page int) (string, error) {
	raw := strings.TrimSpace(p.source.SearchURL)
	if raw == "" {
		return "", fmt.Errorf("source does not support search")
	}
	// A source may define several URLs separated by "||" or newlines.
	for _, candidate := range strings.FieldsFunc(raw, func(r rune) bool { return r == '\n' || r == '|' }) {
		candidate = strings.TrimSpace(candidate)
		if candidate != "" {
			return p.resolve(fillTemplate(candidate, query, page)), nil
		}
	}
	return "", fmt.Errorf("no usable search URL")
}

func (p *LegadoProvider) parseBooks(listCtx *evalContext, listRule string, rules LegadoRuleSearch, page int) []Book {
	items := queryRule(listRule, listCtx)
	if len(items) == 0 {
		// Some sources use an AllInOne regex that yields capture groups; the
		// list rule itself may already carry the full match set.
		items = ruleResult{listCtx.raw}
	}
	books := make([]Book, 0, len(items))
	for _, item := range items {
		child := itemContext(listCtx, item)
		first := func(rules ...string) string {
			for _, rule := range rules {
				if strings.TrimSpace(rule) == "" {
					continue
				}
				if value := queryRule(rule, child).first(); value != "" {
					return value
				}
			}
			return ""
		}
		title := TrimTitleNoise(first(rules.Name))
		if title == "" {
			continue
		}
		// A list entry whose name rule grabbed the site's own name ("海棠书屋")
		// is not a book; keeping it would put the site name on the shelf.
		if !PlausibleBookTitle(title) || LooksLikeSiteName(title, p.source.BookSourceName, p.instance.Name) {
			continue
		}
		ref := first(rules.BookURL)
		if ref == "" {
			ref = first(rules.Name)
		}
		bookType := "novel"
		if p.source.BookSourceType == 1 {
			bookType = "comic"
		}
		book := Book{
			Title:       title,
			Author:      stripAuthor(strings.TrimSpace(first(rules.Author))),
			Description: strings.TrimSpace(first(rules.Intro)),
			CoverURL:    p.resolve(first(rules.CoverURL)),
			Type:        bookType,
			SourceID:    p.instance.ID,
		}
		if resolved := p.resolve(ref); resolved != "" {
			book.ID = resolved
		} else {
			book.ID = ref
		}
		books = append(books, book)
	}
	return books
}

func (p *LegadoProvider) Search(ctx context.Context, query string, page int) ([]Book, error) {
	searchURL, err := p.searchURL(query, page)
	if err != nil {
		return nil, err
	}
	listCtx, err := p.fetchAndContext(ctx, searchURL, p.source.BookSourceURL)
	if err != nil {
		return nil, err
	}
	books := p.parseBooks(listCtx, p.source.RuleSearch.BookList, p.source.RuleSearch, page)
	if len(books) == 0 {
		return nil, fmt.Errorf("no books found")
	}
	return books, nil
}

func (p *LegadoProvider) Detail(ctx context.Context, ref string) (*Book, error) {
	target := p.resolve(ref)
	detailCtx, err := p.fetchAndContext(ctx, target, p.source.BookSourceURL)
	if err != nil {
		return nil, err
	}
	rules := p.source.RuleBookInfo
	first := func(values ...string) string {
		for _, rule := range values {
			if strings.TrimSpace(rule) == "" {
				continue
			}
			if value := queryRule(rule, detailCtx).first(); value != "" {
				return value
			}
		}
		return ""
	}
	bookType := "novel"
	if p.source.BookSourceType == 1 {
		bookType = "comic"
	}
	title := TrimTitleNoise(first(rules.Name))
	// A missing name rule usually still leaves the book name in the page's own
	// metadata (og:title / og:novel:book_name / <title>). Try that before
	// giving up, otherwise the caller has nothing to show.
	if !PlausibleBookTitle(title) || LooksLikeSiteName(title, p.source.BookSourceName, p.instance.Name) {
		title = ""
		if guessed := guessDetailTitle(detailCtx); guessed != "" && !LooksLikeSiteName(guessed, p.source.BookSourceName, p.instance.Name) {
			title = guessed
		}
	}
	book := &Book{
		ID:          target,
		Title:       title,
		Author:      stripAuthor(strings.TrimSpace(first(rules.Author))),
		Description: strings.TrimSpace(first(rules.Intro)),
		CoverURL:    p.resolve(first(rules.CoverURL)),
		Type:        bookType,
		SourceID:    p.instance.ID,
	}
	// Deliberately no fallback to the book URL *or* bookSourceName: both read
	// as a real title on the shelf, and the caller already holds the title the
	// search page resolved. An empty title tells callers "unknown, use yours".
	return book, nil
}

// guessDetailTitle recovers the book name from the metadata nearly every book
// site ships: og:novel:book_name, og:title, or the document <title>. It is a
// last resort for sources whose own name rule is missing or only matches the
// site's name.
func guessDetailTitle(ctx *evalContext) string {
	if ctx == nil {
		return ""
	}
	for _, rule := range []string{
		`@css:meta[property="og:novel:book_name"]@content`,
		`@css:meta[property="og:title"]@content`,
		`@css:meta[name="og:novel:book_name"]@content`,
		`@css:meta[name="og:title"]@content`,
	} {
		if value := TrimTitleNoise(queryRule(rule, ctx).first()); value != "" && PlausibleBookTitle(value) {
			return value
		}
	}
	raw := TrimTitleNoise(queryRule(`@css:title@text`, ctx).first())
	return cleanDocumentTitle(raw)
}

// cleanDocumentTitle turns "《斗破苍穹》全文在线阅读_最新章节 - 红袖读书" into
// "斗破苍穹": prefer the bracketed name, otherwise cut at the usual separators.
func cleanDocumentTitle(title string) string {
	title = TrimTitleNoise(title)
	if title == "" {
		return ""
	}
	if start := strings.Index(title, "《"); start >= 0 {
		if end := strings.Index(title[start+len("《"):], "》"); end > 0 {
			if name := strings.TrimSpace(title[start+len("《") : start+len("《")+end]); name != "" {
				return name
			}
		}
	}
	cut := title
	for _, separator := range []string{"_", "|", "—", " - ", "，", ",", "作者：", "作者:", " 作者"} {
		if idx := strings.Index(cut, separator); idx > 0 {
			cut = cut[:idx]
		}
	}
	cut = strings.TrimSpace(cut)
	if !PlausibleBookTitle(cut) {
		return ""
	}
	return cut
}

func (p *LegadoProvider) Manifest(ctx context.Context, ref string) (*Manifest, error) {
	bookRef := p.resolve(ref)
	// Legado's tocUrl rule may point at a separate catalog page; fall back to
	// the book URL itself when absent.
	tocURL := bookRef
	if rule := strings.TrimSpace(p.source.RuleBookInfo.ToCURL); rule != "" {
		detailCtx, err := p.fetchAndContext(ctx, bookRef, p.source.BookSourceURL)
		if err == nil {
			if resolved := queryRule(rule, detailCtx).first(); resolved != "" {
				tocURL = p.resolve(resolved)
			}
		}
	}
	tocCtx, err := p.fetchAndContext(ctx, tocURL, bookRef)
	if err != nil {
		return nil, err
	}
	rules := p.source.RuleToc
	items := queryRule(rules.ChapterList, tocCtx)
	if len(items) == 0 {
		return nil, fmt.Errorf("no chapters found")
	}
	manifest := &Manifest{Items: make([]ManifestItem, 0, len(items))}
	for i, item := range items {
		child := itemContext(tocCtx, item)
		name := queryRule(rules.ChapterName, child).first()
		if name == "" {
			name = queryRule("@css:a@text", child).first()
		}
		if name == "" {
			name = fmt.Sprintf("第%d章", i+1)
		}
		chapterRef := queryRule(rules.ChapterURL, child).first()
		if chapterRef == "" {
			chapterRef = queryRule("@css:a@href", child).first()
		}
		manifest.Items = append(manifest.Items, ManifestItem{
			Seq:   i + 1,
			ID:    strconv.Itoa(i),
			Title: strings.TrimSpace(name),
			Ref:   p.resolve(chapterRef),
			Kind:  "chapter",
		})
	}
	return manifest, nil
}

func (p *LegadoProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	target := p.resolve(itemRef)
	contentCtx, err := p.fetchAndContext(ctx, target, p.resolve(bookRef))
	if err != nil {
		return nil, err
	}
	raw := strings.TrimSpace(p.source.RuleContent.Content)
	if raw == "" {
		raw = "all"
	}
	values := queryRule(raw, contentCtx)
	if len(values) == 0 {
		return nil, fmt.Errorf("no content found")
	}
	body := strings.Join(values, "\n")
	// A comic source's content rule typically yields image URLs; detect them.
	var images []string
	for _, line := range strings.Split(body, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "<img") {
			continue
		}
		if isImageURL(line) {
			images = append(images, p.resolve(line))
		}
	}
	if p.source.BookSourceType == 1 && len(images) > 0 {
		return &Content{Images: images, MediaType: "text/html"}, nil
	}
	if len(images) > 0 && strings.TrimSpace(body) == strings.Join(images, "\n") {
		return &Content{Images: images, MediaType: "text/html"}, nil
	}
	mediaType := "text/html"
	if strings.Contains(strings.ToLower(contentCtx.raw), "<html") {
		mediaType = "text/html"
	}
	return &Content{Text: body, MediaType: mediaType}, nil
}

func isImageURL(raw string) bool {
	lower := strings.ToLower(raw)
	for _, ext := range []string{".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp"} {
		if strings.HasSuffix(lower, ext) {
			return true
		}
	}
	return strings.Contains(lower, "image/")
}

func (p *LegadoProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	if referer == "" {
		referer = p.source.BookSourceURL
	}
	return FetchWithHeaders(ctx, p.resolve(rawURL), referer, DefaultMaxImageBytes, p.headers)
}

func init() {
	_ = RegisterFactory("legado", Descriptor{
		ID:           "legado",
		Name:         "开源阅读 3.0 书源",
		Version:      "3.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage, CapExplore},
	}, newLegadoProvider)
}
