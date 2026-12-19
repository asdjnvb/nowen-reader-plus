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
// normalized Provider contract. JavaScript rules are executed by a sandboxed
// engine (see jsengine.go) that implements the java/source/book/cookie API the
// sources expect.
type LegadoProvider struct {
	instance Instance
	source   LegadoSource
	base     *url.URL
	headers  map[string]string
	// jsStateHolder keeps the per-source variable and the cookie jar scripts
	// read and write; it lives as long as the provider does.
	jsStateHolder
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

// cookieStoreEnabled reports whether this source opted into persistent cookie
// storage. Off by default: sources that do not need a challenge cookie keep the
// plain, cookie-free request path.
func (p *LegadoProvider) cookieStoreEnabled() bool {
	return cookieStoreEnabled(p.instance)
}

// cookieStoreEnabled is the package-level form used by non-provider callers
// (e.g. the site-reachability verification step).
func cookieStoreEnabled(instance Instance) bool {
	value := strings.TrimSpace(instance.Options["cookieStore"])
	return value == "1" || strings.EqualFold(value, "true") || strings.EqualFold(value, "yes")
}

// legadoHeaderOf extracts the raw Legado "header" JSON string from a source
// instance, tolerant of non-legado providers (which return an empty string).
func legadoHeaderOf(instance Instance) string {
	raw := strings.TrimSpace(instance.Options["legadoJson"])
	if raw == "" {
		return ""
	}
	var book struct {
		Header string `json:"header"`
	}
	if json.Unmarshal([]byte(raw), &book) != nil {
		return ""
	}
	return book.Header
}

// requestContext tags a request with this source so the fetch layer can attach
// its cookie jar and handle a 403 challenge.
func (p *LegadoProvider) requestContext(ctx context.Context) context.Context {
	return WithCookieContext(ctx, p.instance.ID, p.cookieStoreEnabled())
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
	p.jsStateHolder = jsStateHolder{vars: map[string]string{}, cookies: map[string]map[string]string{}}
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
	ctx := newEvalContext(guessContentType(parent, item), item, parent.baseURL)
	if parent != nil {
		ctx.host = parent.host
	}
	return ctx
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
// ",{...}" request description (method/body/headers); it is honoured here so
// every rule-driven request benefits, not just search.
func (p *LegadoProvider) fetchAndContext(ctx context.Context, rawURL, referer string) (*evalContext, error) {
	return p.fetchAndContextWith(ctx, rawURL, referer, "", 0)
}

// fetchAndContextWith also expands {{key}}/{{page}} inside a POST body.
func (p *LegadoProvider) fetchAndContextWith(ctx context.Context, rawURL, referer, query string, page int) (*evalContext, error) {
	target, opts := splitURLAndOptions(rawURL)
	return p.fetchAndContextOpts(ctx, target, opts, referer, query, page)
}

// fetchAndContextOpts is the shared fetch used by every rule-driven request.
// It takes an already-split target + options so callers that hold a raw
// ",{...}"-suffixed URL (notably chapter items) can strip the suffix before
// resolving instead of resolving a URL with the options glued onto its path.
func (p *LegadoProvider) fetchAndContextOpts(ctx context.Context, target string, opts RequestOptions, referer, query string, page int) (*evalContext, error) {
	if target == "" {
		return nil, fmt.Errorf("empty request URL")
	}
	if opts.Method == "POST" {
		opts.Body = fillRequestTemplate(opts.Body, query, page)
	}
	resolved := p.resolve(target)
	data, contentType, err := FetchWithOptions(p.requestContext(ctx), resolved, referer, DefaultMaxPageBytes, p.headers, opts)
	if err != nil {
		return nil, err
	}
	parsed := newEvalContext(contentType, string(data), resolved)
	parsed.host = &jsEnv{provider: p, request: ctx, page: page, book: map[string]string{"url": resolved}}
	return parsed, nil
}

// stripRequestOptions removes Legado's ",{...}" request-option suffix.
func stripRequestOptions(raw string) string {
	target, _ := splitURLAndOptions(raw)
	return target
}

// searchRequest resolves the search URL for this page, keeping the request
// options (POST body/headers) the source declared after the URL.
func (p *LegadoProvider) searchRequest(ctx context.Context, query string, page int) (string, RequestOptions, error) {
	raw := strings.TrimSpace(p.source.SearchURL)
	if raw == "" {
		return "", RequestOptions{}, fmt.Errorf("source does not support search")
	}
	// A source may define several URLs separated by "||" or newlines; the first
	// usable one wins, exactly like Legado's sequential fallback. A scripted
	// searchUrl must not be split: "||" is a JavaScript operator there.
	candidates := []string{raw}
	if !containsJSRule(raw) {
		candidates = strings.FieldsFunc(raw, func(r rune) bool { return r == '\n' || r == '|' })
	}
	for _, candidate := range candidates {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" {
			continue
		}
		if containsJSRule(candidate) {
			candidate = p.expandURLRule(candidate, query, page, ctx, nil)
			if strings.TrimSpace(candidate) == "" {
				continue
			}
		}
		target, opts := splitURLAndOptions(candidate)
		target = p.resolve(fillTemplateWithBase(target, query, page, p.source.BookSourceURL))
		if opts.Method == "POST" {
			opts.Body = fillRequestTemplate(opts.Body, query, page)
		}
		return target, opts, nil
	}
	return "", RequestOptions{}, fmt.Errorf("no usable search URL")
}

// containsJSRule reports whether a rule string embeds JavaScript.
func containsJSRule(raw string) bool {
	if raw == "" {
		return false
	}
	lowered := strings.ToLower(raw)
	return strings.Contains(lowered, "@js:") || strings.Contains(lowered, "<js")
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
			// Legado falls back to the link the result item itself carries when
			// the source declares no bookUrl rule. Using the *name* rule here
			// turned a title ("斗破苍穹") into a relative URL, and every detail
			// request for that book then 404'd.
			if href := queryRule("tag.a@href", child).first(); href != "" {
				ref = href
			} else if href := queryRule("a@href", child).first(); href != "" {
				ref = href
			} else {
				ref = first(rules.Name)
			}
		}
		bookType := "novel"
		if p.source.BookSourceType == 1 {
			bookType = "comic"
		}
		book := Book{
			Title:       title,
			Author:      stripAuthor(strings.TrimSpace(first(rules.Author))),
			Description: cleanBookSummary(first(rules.Intro)),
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
	searchURL, opts, err := p.searchRequest(ctx, query, page)
	if err != nil {
		return nil, err
	}
	listCtx, err := p.fetchWithOptions(ctx, searchURL, p.source.BookSourceURL, opts)
	if err != nil {
		return nil, err
	}
	books := p.parseBooks(listCtx, p.source.RuleSearch.BookList, p.source.RuleSearch, page)
	if len(books) == 0 {
		return nil, fmt.Errorf("no books found")
	}
	return books, nil
}

// fetchWithOptions runs one request whose options were resolved by the caller.
func (p *LegadoProvider) fetchWithOptions(ctx context.Context, target, referer string, opts RequestOptions) (*evalContext, error) {
	data, contentType, err := FetchWithOptions(p.requestContext(ctx), target, referer, DefaultMaxPageBytes, p.headers, opts)
	if err != nil {
		return nil, err
	}
	parsed := newEvalContext(contentType, string(data), target)
	parsed.host = &jsEnv{provider: p, request: ctx, book: map[string]string{"url": target}}
	return parsed, nil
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
		Description: cleanBookSummary(first(rules.Intro)),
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
	// the book URL itself when absent. The detail page is fetched once and kept
	// so a tocUrl that points back at the book page does not download the same
	// URL twice.
	tocURL := bookRef
	var detailCtx *evalContext
	if rule := strings.TrimSpace(p.source.RuleBookInfo.ToCURL); rule != "" {
		fetched, err := p.fetchAndContext(ctx, bookRef, p.source.BookSourceURL)
		if err == nil {
			detailCtx = fetched
			if resolved := queryRule(rule, detailCtx).first(); resolved != "" {
				tocURL = p.resolve(resolved)
			}
		}
	}
	var tocCtx *evalContext
	if detailCtx != nil && tocURL == bookRef {
		tocCtx = detailCtx
	} else {
		var err error
		tocCtx, err = p.fetchAndContext(ctx, tocURL, bookRef)
		if err != nil {
			return nil, err
		}
	}
	rules := p.source.RuleToc
	manifest := &Manifest{}
	seen := make(map[string]bool)
	// Long books are split across several catalog pages; nextTocUrl names the
	// pages that follow. Without following it the shelf silently stopped at the
	// first page's worth of chapters (often 20-100 out of thousands).
	//
	// nextTocUrl frequently points at the pagination box rather than "the next
	// page" ("class.gr@href" yields 上一页/下一页/页码 all at once), so every URL
	// it produces is queued and visited exactly once.
	type tocPage struct {
		ctx *evalContext
		url string
	}
	queue := []tocPage{{ctx: tocCtx, url: tocURL}}
	visited := map[string]bool{tocURL: true}
	for len(queue) > 0 && len(visited) <= maxTocPages {
		page := queue[0]
		queue = queue[1:]
		items := queryRule(rules.ChapterList, page.ctx)
		if len(items) == 0 && len(manifest.Items) == 0 && len(queue) == 0 {
			return nil, fmt.Errorf("no chapters found")
		}
		for _, item := range items {
			child := itemContext(page.ctx, item)
			name := queryRule(rules.ChapterName, child).first()
			if name == "" {
				name = queryRule("@css:a@text", child).first()
			}
			if name == "" {
				name = fmt.Sprintf("第%d章", len(manifest.Items)+1)
			}
			chapterRef := queryRule(rules.ChapterURL, child).first()
			if chapterRef == "" {
				chapterRef = queryRule("@css:a@href", child).first()
			}
			// Strip Legado's ",{...}" request-option suffix (e.g. the
			// `,{"webView":true}` that WebView-based sources append) before
			// resolving. url.Parse would percent-encode the braces into the
			// path, producing a chapter ref that 404s on fetch. The system
			// renders text natively, so the webView flag is intentionally
			// ignored; real options (POST/headers) are honoured at fetch time.
			chapterRef = stripRequestOptions(chapterRef)
			resolved := p.resolve(chapterRef)
			if resolved != "" && seen[resolved] {
				continue
			}
			if resolved != "" {
				seen[resolved] = true
			}
			manifest.Items = append(manifest.Items, ManifestItem{
				Seq:   len(manifest.Items) + 1,
				ID:    strconv.Itoa(len(manifest.Items)),
				Title: strings.TrimSpace(name),
				Ref:   resolved,
				Kind:  "chapter",
			})
		}
		for _, next := range p.nextPageURLs(rules.NextTocURL, page.ctx, page.url) {
			if visited[next] {
				continue
			}
			visited[next] = true
			nextCtx, nextErr := p.fetchAndContext(ctx, next, bookRef)
			if nextErr != nil {
				// Page one is still a valid catalog; a broken later page must
				// not throw the whole book away.
				continue
			}
			queue = append(queue, tocPage{ctx: nextCtx, url: next})
		}
	}
	if len(manifest.Items) == 0 {
		return nil, fmt.Errorf("no chapters found")
	}
	return manifest, nil
}

// maxTocPages caps catalog pagination so a source whose "next page" rule
// always answers with a link cannot spin forever.
const maxTocPages = 40

// nextPageURL evaluates a next-page rule (nextTocUrl/nextContentUrl) and
// returns every URL it produces, resolved against the page that produced them.
func (p *LegadoProvider) nextPageURLs(rule string, pageCtx *evalContext, currentURL string) []string {
	rule = strings.TrimSpace(rule)
	if rule == "" || pageCtx == nil {
		return nil
	}
	var urls []string
	for _, value := range queryRule(rule, pageCtx) {
		target, _ := splitURLAndOptions(strings.TrimSpace(value))
		target = strings.TrimSpace(target)
		if target == "" {
			continue
		}
		if resolved := p.resolveRelative(target, currentURL); resolved != "" {
			urls = append(urls, resolved)
		}
	}
	return urls
}

// nextPageURL returns only the first usable next-page address.
func (p *LegadoProvider) nextPageURL(rule string, pageCtx *evalContext, currentURL string) string {
	for _, candidate := range p.nextPageURLs(rule, pageCtx, currentURL) {
		if candidate != "" && candidate != currentURL {
			return candidate
		}
	}
	return ""
}

// resolveRelative makes a rule result absolute against the page that produced
// it, which matters because "next page" links are usually relative.
func (p *LegadoProvider) resolveRelative(raw, base string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "http://") || strings.HasPrefix(raw, "https://") {
		return raw
	}
	reference, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	if base != "" {
		if baseURL, baseErr := url.Parse(base); baseErr == nil {
			return baseURL.ResolveReference(reference).String()
		}
	}
	return p.resolve(raw)
}

func (p *LegadoProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	// A chapter ref may carry Legado's ",{...}" request-option suffix (e.g.
	// `,{"webView":true}`). Resolving it verbatim glues the options onto the
	// URL path and the upstream answers 404 — strip them first, then honour
	// any real options (method/body/headers) on the fetch.
	itemTarget, itemOpts := splitURLAndOptions(itemRef)
	if itemTarget == "" {
		return nil, fmt.Errorf("empty chapter URL")
	}
	target := p.resolve(itemTarget)
	contentCtx, err := p.fetchAndContextOpts(ctx, itemTarget, itemOpts, p.resolve(bookRef), "", 0)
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
	// Chapters split over several pages: ruleContent.nextContentUrl names the
	// page that follows. Reading only the first page left the chapter visibly
	// cut off mid-sentence, which is the most common "content is incomplete"
	// report for online books.
	body = p.appendContentPages(ctx, raw, body, contentCtx, target, p.resolve(bookRef))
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

// maxContentPages caps how many pages one chapter may span. A source whose
// "next page" rule keeps answering must not keep the request open forever.
const maxContentPages = 20

// appendContentPages follows ruleContent.nextContentUrl and appends every
// following page to the chapter body, in order.
func (p *LegadoProvider) appendContentPages(ctx context.Context, rule, body string, pageCtx *evalContext, pageURL, referer string) string {
	nextRule := strings.TrimSpace(p.source.RuleContent.NextContentURL)
	if nextRule == "" || pageCtx == nil {
		return body
	}
	visited := map[string]bool{pageURL: true}
	for page := 1; page < maxContentPages; page++ {
		next := p.nextPageURL(nextRule, pageCtx, pageURL)
		if next == "" || visited[next] {
			return body
		}
		visited[next] = true
		nextCtx, err := p.fetchAndContext(ctx, next, referer)
		if err != nil {
			return body
		}
		values := queryRule(rule, nextCtx)
		if len(values) == 0 {
			return body
		}
		extra := cleanContinuationPage(strings.Join(values, "\n"))
		if strings.TrimSpace(extra) == "" {
			return body
		}
		body = strings.TrimSpace(body) + "\n" + extra
		pageCtx = nextCtx
		pageURL = next
	}
	return body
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
	return FetchWithHeaders(p.requestContext(ctx), p.resolve(rawURL), referer, DefaultMaxImageBytes, p.headers)
}

func init() {
	_ = RegisterFactory("legado", Descriptor{
		ID:           "legado",
		Name:         "开源阅读 3.0 书源",
		Version:      "3.0",
		Capabilities: []string{CapSearch, CapDetail, CapManifest, CapContent, CapImage, CapExplore},
	}, newLegadoProvider)
}
