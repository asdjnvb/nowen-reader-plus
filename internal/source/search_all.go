package source

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
)

// errSearchSkipped marks a source that never got a worker slot before the
// overall budget expired. It is not a real source failure: the result it would
// have produced is simply unknown, so such a run must not be cached.
var errSearchSkipped = errors.New("搜索超时，已跳过")

// Aggregated search runs the same keyword across every enabled source. Results
// that share a normalized title *and* author are merged into one work so the
// user sees a single card with several interchangeable sources.

const (
	// searchAllConcurrency caps parallel upstream requests. Public book sites
	// are slow and rate limited; a dozen and a half in flight keeps latency
	// reasonable without looking like a scraper.
	searchAllConcurrency = 16
	// searchAllTimeout bounds one source. A dead site must not stall the page.
	searchAllTimeout = 12 * time.Second
	// searchAllBudget is only a last-resort circuit breaker. Because results
	// stream in as sources answer, cutting the tail short buys nothing: it just
	// discards the slow half of the list. The budget therefore has to cover
	// every wave, not the first few seconds. 200 sources / 16 in flight is 13
	// waves, so 13*12s = 156s; the cap sits just above that.
	searchAllBudget = 160 * time.Second
	// crossSourceTimeout is the budget for the "换源" lookup.
	crossSourceTimeout = 15 * time.Second
	// searchAllMaxGroups keeps one page of aggregated results renderable even
	// when a large source list returns thousands of works.
	searchAllMaxGroups = 200
	// queryIgnoreThreshold is how many results a source must return before we
	// treat "none of them mention the keyword" as proof that the site ignored
	// the query. Magazine/latest-update style rules do this: they answer every
	// search with their front page, which would otherwise bury real matches.
	queryIgnoreThreshold = 8
)

// SourceHit is one source's copy of a work.
type SourceHit struct {
	InstanceID   string `json:"instanceId"`
	InstanceName string `json:"instanceName"`
	Book         Book   `json:"book"`
	InLibrary    bool   `json:"inLibrary"`

	// LatestChapter and ChapterCount are filled by the switch-source panel,
	// which reads the table of contents. Search results leave them empty
	// because the list page never knows the latest chapter.
	LatestChapter string `json:"latestChapter,omitempty"`
	ChapterCount  int    `json:"chapterCount,omitempty"`

	// LatencyMS is the source's recent average response time, taken from the
	// health records. 0 means the source has never answered, so its speed is
	// unknown and it must sort after every measured source.
	LatencyMS int `json:"latencyMs,omitempty"`
}

// SortHitsByLatency orders candidates fastest first. Sources without a latency
// record keep their relative order and go last: an unmeasured source must not
// outrank a measured one just because it happened to be listed first.
func SortHitsByLatency(hits []SourceHit) {
	sort.SliceStable(hits, func(i, j int) bool {
		left, right := hits[i].LatencyMS, hits[j].LatencyMS
		if left == 0 {
			return false
		}
		if right == 0 {
			return true
		}
		return left < right
	})
}

// RefreshHitLatency re-reads every candidate's latency from the health records
// and orders them fastest first. Cached snapshots and cross-source lists are
// built at different moments, so the order has to be recomputed on the way out
// instead of trusting the order they were stored in.
func RefreshHitLatency(hits []SourceHit) {
	for i := range hits {
		hits[i].LatencyMS = LatencyOf(hits[i].InstanceID)
	}
	SortHitsByLatency(hits)
}

// BookGroup merges the same work across sources.
type BookGroup struct {
	Key         string      `json:"key"`
	Title       string      `json:"title"`
	Author      string      `json:"author,omitempty"`
	Description string      `json:"description,omitempty"`
	CoverURL    string      `json:"coverUrl,omitempty"`
	Type        string      `json:"type"`
	Sources     []SourceHit `json:"sources"`

	// Relevance is "low" when neither the title nor the author mentions the
	// keyword — the fuzzy hits a site's own search returns. The UI puts those
	// behind a divider instead of on the first screen.
	Relevance string `json:"relevance,omitempty"`

	// rank is the relevance tier used for ordering. It is never serialized.
	rank int
}

// SourceFailure reports a source that could not answer the aggregated query.
type SourceFailure struct {
	InstanceID   string `json:"instanceId"`
	InstanceName string `json:"instanceName"`
	Message      string `json:"message"`
}

// keyIgnoredRunes are decoration characters that publishers add inconsistently:
// 《剑来》/[剑来]/（精校版） all describe the same work.
var keyIgnoredRunes = map[rune]bool{
	'《': true, '》': true, '〈': true, '〉': true,
	'「': true, '」': true, '『': true, '』': true,
	'【': true, '】': true, '[': true, ']': true,
	'（': true, '）': true, '(': true, ')': true,
	'·': true, '・': true, '•': true,
	'，': true, ',': true, '。': true, '.': true,
	'!': true, '！': true, '?': true, '？': true,
	':': true, '：': true, '-': true, '_': true,
}

// authorDecorations are suffixes that differ between sources for one author.
var authorPrefixes = []string{"作者：", "作者:", "著者：", "著者:"}
var authorSuffixes = []string{"著", "编著", "编", "译", "原作", "原作：", "(著)", "（著）"}

func stripAuthor(raw string) string {
	value := strings.TrimSpace(raw)
	for _, prefix := range authorPrefixes {
		if strings.HasPrefix(value, prefix) {
			value = strings.TrimSpace(strings.TrimPrefix(value, prefix))
		}
	}
	for _, suffix := range authorSuffixes {
		if strings.HasSuffix(value, suffix) {
			value = strings.TrimSpace(strings.TrimSuffix(value, suffix))
		}
	}
	return value
}

// htmlTagPattern matches a whole tag including attributes. Summaries regularly
// arrive as a fragment ("<p class=\"book-desc\">…</p>") rather than plain text,
// because the intro rule points at a container element instead of a text node.
var htmlTagPattern = regexp.MustCompile(`(?s)<[^>]*>`)

// htmlEntityReplacer covers the entities book sites actually emit in intros.
var htmlEntityReplacer = strings.NewReplacer(
	"&nbsp;", " ", "&amp;", "&",
	"&lt;", "<", "&gt;", ">", "&quot;", `"`, "&apos;", "'", "&#39;", "'",
	"&ldquo;", "“", "&rdquo;", "”", "&hellip;", "…", "&mdash;", "—",
	"&middot;", "·",
)

// cleanBookSummary turns an intro rule result into single-line plain text so the
// UI never shows markup or run-together whitespace.
func cleanBookSummary(raw string) string {
	value := strings.TrimSpace(raw)
	if value == "" {
		return ""
	}
	if strings.Contains(value, "<") {
		value = htmlTagPattern.ReplaceAllString(value, " ")
	}
	if strings.Contains(value, "&") {
		value = htmlEntityReplacer.Replace(value)
		// Entities can hide the markup themselves (&lt;p&gt;…&lt;/p&gt;), so strip
		// whatever the unescaping just exposed.
		if strings.Contains(value, "<") {
			value = htmlTagPattern.ReplaceAllString(value, " ")
		}
	}
	value = strings.Join(strings.Fields(value), " ")
	if runes := []rune(value); len(runes) > 500 {
		value = strings.TrimSpace(string(runes[:500])) + "…"
	}
	return value
}

// stripTitleDecorations removes bracketed volume/edition markers and the most
// common trailing marketing words. Content is only merged when the authors also
// match, so slightly aggressive title cleanup cannot merge different works.
func stripTitleDecorations(raw string) string {
	value := strings.TrimSpace(raw)
	var builder strings.Builder
	depth := 0
	for _, r := range value {
		switch r {
		case '【', '[', '（', '(':
			depth++
			continue
		case '】', ']', '）', ')':
			if depth > 0 {
				depth--
				continue
			}
		}
		if depth > 0 {
			continue
		}
		builder.WriteRune(r)
	}
	cleaned := builder.String()
	// "[剑来]" is a decoration around the whole title, not a removable segment.
	if strings.TrimSpace(cleaned) == "" {
		cleaned = value
	}
	for _, suffix := range []string{"全文阅读", "全集", "全本", "精校版", "校对版", "完结版", "无删减"} {
		cleaned = strings.TrimSuffix(strings.TrimSpace(cleaned), suffix)
	}
	return strings.TrimSpace(cleaned)
}

func normalizeForKey(raw string) string {
	var builder strings.Builder
	for _, r := range strings.ToLower(stripTitleDecorations(raw)) {
		if unicode.IsSpace(r) || keyIgnoredRunes[r] {
			continue
		}
		builder.WriteRune(r)
	}
	return builder.String()
}

// NormalizeBookKey builds the merge key used by both aggregated search and the
// detail page, so a work keeps the same identity across requests.
func NormalizeBookKey(title, author string) string {
	return normalizeForKey(title) + "\x00" + normalizeForKey(stripAuthor(author))
}

// authorsCompatible decides whether two results may still be the same work.
// Plenty of sources leave the author field empty, and refusing to merge those
// splits one novel into "剑来 (7 源)" plus "剑来 (1 源)". An empty author is
// therefore compatible with anything; two *different* non-empty authors are not.
func authorsCompatible(left, right string) bool {
	leftKey := normalizeForKey(stripAuthor(left))
	rightKey := normalizeForKey(stripAuthor(right))
	if leftKey == "" || rightKey == "" {
		return true
	}
	return leftKey == rightKey
}

// plausibleBookTitle rejects list entries whose name rule fell back to a URL,
// a bare domain or an empty string. Those rows would otherwise show up as their
// own "works" and pollute the merged result.
// PlausibleBookTitle reports whether a title looks like a real book name rather
// than a web address. Detail pages of some sources fall back to the book URL
// when their title rule cannot match, so callers must not let such a value
// overwrite the title that search already resolved correctly.
func PlausibleBookTitle(title string) bool {
	return plausibleBookTitle(title)
}

func plausibleBookTitle(title string) bool {
	trimmed := TrimTitleNoise(title)
	if trimmed == "" {
		return false
	}
	return !LooksLikeWebAddress(trimmed)
}

// LooksLikeSiteName lives in title_guard.go: it has to tolerate the zero-width
// characters and generic suffixes that make a site name look like a book title.

func sourceHitLabel(instance Instance) string {
	if strings.TrimSpace(instance.Name) != "" {
		return instance.Name
	}
	return instance.ID
}

// Relevance tiers, best first. Book sites answer a keyword with loosely related
// works ("剑来" → "来吻我"), so the tier — not the source count — has to decide
// the order or a fuzzy hit carried by ten sites buries the real book.
const (
	relevanceExact     = 0 // the title *is* the keyword
	relevancePrefix    = 1 // the title starts with the keyword
	relevanceContains  = 2 // the keyword appears inside the title
	relevanceAuthor    = 3 // only the author matches
	relevanceUnrelated = 4 // neither: fuzzy result from the site's own search
)

// relevanceRank tiers a result against the keyword so a page of search hits is
// ordered by how well it answers the query, not only by source count.
func relevanceRank(query, title, author string) int {
	needle := normalizeForKey(query)
	if needle == "" {
		return relevanceUnrelated
	}
	hayTitle := normalizeForKey(title)
	switch {
	case hayTitle == needle:
		return relevanceExact
	case strings.HasPrefix(hayTitle, needle):
		return relevancePrefix
	case strings.Contains(hayTitle, needle):
		return relevanceContains
	case strings.Contains(normalizeForKey(stripAuthor(author)), needle):
		return relevanceAuthor
	}
	return relevanceUnrelated
}

// queryMatches reports whether one result mentions the keyword at all.
func queryMatches(query, title, author string) bool {
	return relevanceRank(query, title, author) < relevanceUnrelated
}

// SearchOptions tunes one aggregated search. Group restricts the query to a
// single source bucket; empty means every enabled source.
type SearchOptions struct {
	Page  int
	Group string
}

// searchAccumulator merges source results incrementally so a streaming search
// can emit groups the moment their first source answers, then keep enriching
// them as more sources reply.
type searchAccumulator struct {
	query  string
	groups []*BookGroup
	// titleKey -> groups sharing that title, so a source without an author can
	// still join the group that already knows the author.
	index    map[string][]*BookGroup
	byKey    map[string]*BookGroup
	failures []SourceFailure
}

func newSearchAccumulator(query string) *searchAccumulator {
	return &searchAccumulator{
		query: query,
		index: make(map[string][]*BookGroup, 32),
		byKey: make(map[string]*BookGroup, 32),
	}
}

// addSource merges one source's results and returns the groups that changed, so
// a streaming caller can re-emit just those cards.
func (a *searchAccumulator) addSource(instance Instance, books []Book, err error) []*BookGroup {
	if instance.ID == "" {
		return nil
	}
	if err != nil {
		a.failures = append(a.failures, SourceFailure{
			InstanceID:   instance.ID,
			InstanceName: sourceHitLabel(instance),
			Message:      err.Error(),
		})
		return nil
	}
	// A source whose search rule answers every keyword with its front page
	// (magazine indexes, "latest updates" lists) would otherwise fill the first
	// page with unrelated works. Drop it and say so.
	if len(books) >= queryIgnoreThreshold {
		matched := 0
		for _, book := range books {
			if queryMatches(a.query, book.Title, book.Author) {
				matched++
			}
		}
		if matched == 0 {
			a.failures = append(a.failures, SourceFailure{
				InstanceID:   instance.ID,
				InstanceName: sourceHitLabel(instance),
				Message:      fmt.Sprintf("返回 %d 条结果但都与「%s」无关，已忽略", len(books), a.query),
			})
			return nil
		}
	}
	latency := LatencyOf(instance.ID)
	changed := make([]*BookGroup, 0)
	seen := make(map[*BookGroup]bool)
	markChanged := func(group *BookGroup) {
		if group != nil && !seen[group] {
			seen[group] = true
			changed = append(changed, group)
		}
	}
	for _, book := range books {
		// The online library is novel-only. Book.Type is always set by the
		// provider; skip comic results so they never form a search group.
		if book.Type == "comic" {
			continue
		}
		title := TrimTitleNoise(book.Title)
		if !plausibleBookTitle(title) {
			continue
		}
		// A "result" that is really the site's own name (its search rule missed
		// and fell back to the site title) must not become a book: it would be
		// stored on the shelf with the site name as the title.
		if LooksLikeSiteName(title, instance.Name) {
			continue
		}
		book.Title = title
		titleKey := normalizeForKey(title)
		if titleKey == "" {
			continue
		}
		var group *BookGroup
		for _, candidate := range a.index[titleKey] {
			if authorsCompatible(candidate.Author, book.Author) {
				group = candidate
				break
			}
		}
		if group == nil {
			group = &BookGroup{
				Key:    NormalizeBookKey(title, book.Author),
				Title:  title,
				Author: strings.TrimSpace(book.Author),
				Type:   book.Type,
				rank:   relevanceRank(a.query, title, book.Author),
			}
			a.index[titleKey] = append(a.index[titleKey], group)
			a.groups = append(a.groups, group)
			a.byKey[group.Key] = group
		} else if group.Author == "" && strings.TrimSpace(book.Author) != "" {
			// The first source did not know the author; adopt the one that does.
			delete(a.byKey, group.Key)
			group.Author = strings.TrimSpace(book.Author)
			group.Key = NormalizeBookKey(group.Title, group.Author)
			group.rank = relevanceRank(a.query, group.Title, group.Author)
			a.byKey[group.Key] = group
		}
		// One source contributes at most one copy per work: two entries with the
		// same title and author on the same site are the same reading target, and
		// counting them twice would fake a "N 源" badge.
		duplicate := false
		for _, hit := range group.Sources {
			if hit.InstanceID == instance.ID {
				duplicate = true
				break
			}
		}
		if duplicate {
			continue
		}
		if group.Description == "" && strings.TrimSpace(book.Description) != "" {
			group.Description = book.Description
		}
		if group.CoverURL == "" && strings.TrimSpace(book.CoverURL) != "" {
			group.CoverURL = book.CoverURL
		}
		if book.Type == "novel" {
			group.Type = "novel"
		}
		if group.Type == "" {
			group.Type = "comic"
		}
		group.Sources = append(group.Sources, SourceHit{
			InstanceID:   instance.ID,
			InstanceName: sourceHitLabel(instance),
			Book:         book,
			LatencyMS:    latency,
		})
		markChanged(group)
	}
	return changed
}

// sorted returns groups ordered by relevance, then source count, then title.
func (a *searchAccumulator) sorted() []BookGroup {
	groups := make([]*BookGroup, len(a.groups))
	copy(groups, a.groups)
	sort.SliceStable(groups, func(i, j int) bool {
		// Relevance first: an exact title match on one site is a better answer
		// than a fuzzy hit that ten sites happen to return.
		if groups[i].rank != groups[j].rank {
			return groups[i].rank < groups[j].rank
		}
		// Then breadth: a work available on five sites is a better reading
		// target than one a single site carries.
		if len(groups[i].Sources) != len(groups[j].Sources) {
			return len(groups[i].Sources) > len(groups[j].Sources)
		}
		return groups[i].Title < groups[j].Title
	})
	merged := make([]BookGroup, 0, len(groups))
	for _, group := range groups {
		if len(merged) >= searchAllMaxGroups {
			break
		}
		if group.rank >= relevanceUnrelated {
			group.Relevance = "low"
		}
		// The fastest source becomes the first entry, which is the one the UI
		// opens and shelves by default.
		SortHitsByLatency(group.Sources)
		merged = append(merged, *group)
	}
	return merged
}

func (a *searchAccumulator) sortedFailures() []SourceFailure {
	if a.failures == nil {
		return []SourceFailure{}
	}
	return a.failures
}

// eligibleInstances returns the enabled instances, optionally narrowed to one
// group. An empty group means "all groups".
// groupMatches reports whether a source belongs to the requested group.
// An empty filter means "any group"; UngroupedFilter means "only the sources
// that were never assigned to a group".
func groupMatches(instanceGroup, filter string) bool {
	value := strings.TrimSpace(instanceGroup)
	if filter == "" {
		return true
	}
	if filter == UngroupedFilter {
		return value == ""
	}
	return value == filter
}

func eligibleInstances(group string) ([]Instance, error) {
	instances, err := ListInstances()
	if err != nil {
		return nil, err
	}
	intersect := make([]Instance, 0, len(instances))
	group = strings.TrimSpace(group)
	for _, instance := range instances {
		if !instance.Enabled {
			continue
		}
		if !groupMatches(instance.Group, group) {
			continue
		}
		intersect = append(intersect, instance)
	}
	return intersect, nil
}

// SearchAll queries every enabled source in parallel and merges identical
// works. Sources that fail are reported separately so the UI can explain the
// partial result instead of hiding it.
func (m *Manager) SearchAll(ctx context.Context, query string, page int) ([]BookGroup, []SourceFailure) {
	return m.SearchAllInGroup(ctx, query, SearchOptions{Page: page})
}

// SearchAllInGroup is SearchAll restricted to one source group.
func (m *Manager) SearchAllInGroup(ctx context.Context, query string, opts SearchOptions) ([]BookGroup, []SourceFailure) {
	query = strings.TrimSpace(query)
	if query == "" {
		return nil, []SourceFailure{{Message: "搜索关键词不能为空"}}
	}
	if opts.Page < 1 {
		opts.Page = 1
	}
	instances, err := eligibleInstances(opts.Group)
	if err != nil {
		return nil, []SourceFailure{{Message: err.Error()}}
	}
	instances, parked := partitionForFanOut(instances)
	budgetedCtx, cancelBudget := context.WithTimeout(ctx, searchAllBudget)
	defer cancelBudget()

	outcomes := make([]searchOutcome, len(instances))
	sem := make(chan struct{}, searchAllConcurrency)
	var wg sync.WaitGroup
	for i, instance := range instances {
		wg.Add(1)
		go func(slot int, instance Instance) {
			defer wg.Done()
			outcomes[slot] = m.searchOne(budgetedCtx, sem, instance, query, opts.Page)
		}(i, instance)
	}
	wg.Wait()

	acc := newSearchAccumulator(query)
	for _, out := range outcomes {
		acc.addSource(out.instance, out.books, out.err)
	}
	return acc.sorted(), append(parked, acc.sortedFailures()...)
}

// searchOutcome is one source's reply to an aggregated search.
type searchOutcome struct {
	instance Instance
	books    []Book
	err      error
}

// searchOne performs a single-source search under the shared concurrency and
// budget limits.
func (m *Manager) searchOne(ctx context.Context, sem chan struct{}, instance Instance, query string, page int) searchOutcome {
	type outcome = searchOutcome
	select {
	case sem <- struct{}{}:
		defer func() { <-sem }()
	case <-ctx.Done():
		return outcome{instance: instance, err: errSearchSkipped}
	}
	_, provider, resolveErr := m.Resolve(instance.ID)
	if resolveErr != nil {
		return outcome{instance: instance, err: resolveErr}
	}
	if !Supports(provider, CapSearch) {
		return outcome{instance: instance, err: fmt.Errorf("该书源未配置搜索规则")}
	}
	searchCtx, cancel := context.WithTimeout(ctx, searchAllTimeout)
	defer cancel()
	started := time.Now()
	books, searchErr := provider.Search(searchCtx, query, page)
	// Health only learns from real errors: "no books found" says nothing about
	// whether the site works, so RecordSourceResult ignores it.
	RecordSourceResult(instance.ID, searchErr == nil, time.Since(started), searchErr)
	return outcome{instance: instance, books: books, err: searchErr}
}

// partitionForFanOut splits the candidate sources into the ones worth querying
// and the ones parked for repeated failures. A parked source is reported as a
// failure instead of vanishing, so the UI can explain the smaller source count.
func partitionForFanOut(instances []Instance) ([]Instance, []SourceFailure) {
	kept := make([]Instance, 0, len(instances))
	parked := make([]SourceFailure, 0)
	for _, instance := range instances {
		if !ShouldSkipSource(instance.ID) {
			kept = append(kept, instance)
			continue
		}
		parked = append(parked, SourceFailure{
			InstanceID:   instance.ID,
			InstanceName: sourceHitLabel(instance),
			Message:      "连续失败，已暂不参与搜索（可在书源设置里重新校验）",
		})
	}
	return kept, parked
}

// SearchEvent is one streaming update: a group that appeared or grew, a source
// failure, or the final "done" marker.
type SearchEvent struct {
	Kind    string         `json:"kind"` // "group" | "failure" | "done"
	Group   *BookGroup     `json:"group,omitempty"`
	Failure *SourceFailure `json:"failure,omitempty"`
	Total   int            `json:"total,omitempty"`
}

// StreamSearch runs the aggregated search and calls emit the moment each source
// answers, so the UI can render progressively instead of waiting for the
// slowest site. Cached results replay instantly.
func (m *Manager) StreamSearch(ctx context.Context, query string, opts SearchOptions, emit func(SearchEvent)) []BookGroup {
	query = strings.TrimSpace(query)
	if query == "" {
		emit(SearchEvent{Kind: "done"})
		return nil
	}
	if opts.Page < 1 {
		opts.Page = 1
	}
	cacheKey := searchCacheKey(query, opts)

	// Cache hit: replay the whole result immediately.
	if groups, failures, ok := m.loadSearchCache(cacheKey); ok {
		for _, failure := range failures {
			f := failure
			emit(SearchEvent{Kind: "failure", Failure: &f})
		}
		for i := range groups {
			group := groups[i]
			// The snapshot may be minutes old; latency moves, so re-order.
			RefreshHitLatency(group.Sources)
			emit(SearchEvent{Kind: "group", Group: &group})
		}
		emit(SearchEvent{Kind: "done", Total: len(groups)})
		return groups
	}

	instances, err := eligibleInstances(opts.Group)
	if err != nil {
		emit(SearchEvent{Kind: "failure", Failure: &SourceFailure{Message: err.Error()}})
		emit(SearchEvent{Kind: "done"})
		return nil
	}
	instances, parked := partitionForFanOut(instances)
	for i := range parked {
		failure := parked[i]
		emit(SearchEvent{Kind: "failure", Failure: &failure})
	}
	budgetedCtx, cancelBudget := context.WithTimeout(ctx, searchAllBudget)
	defer cancelBudget()

	acc := newSearchAccumulator(query)
	sem := make(chan struct{}, searchAllConcurrency)
	results := make(chan searchOutcome, len(instances))
	for _, instance := range instances {
		go func(instance Instance) {
			results <- m.searchOne(budgetedCtx, sem, instance, query, opts.Page)
		}(instance)
	}

	skipped := 0
	for range instances {
		out := <-results
		if out.instance.ID == "" {
			continue
		}
		if errors.Is(out.err, errSearchSkipped) {
			skipped++
		}
		changed := acc.addSource(out.instance, out.books, out.err)
		for _, group := range changed {
			g := *group
			SortHitsByLatency(g.Sources)
			emit(SearchEvent{Kind: "group", Group: &g})
		}
		if out.err != nil {
			failure := SourceFailure{
				InstanceID:   out.instance.ID,
				InstanceName: sourceHitLabel(out.instance),
				Message:      out.err.Error(),
			}
			emit(SearchEvent{Kind: "failure", Failure: &failure})
		}
	}

	final := acc.sorted()
	failures := acc.sortedFailures()
	// Emit the failures the accumulator recorded (e.g. "all results irrelevant")
	// that were not already reported as a plain error above.
	for _, failure := range failures {
		if failure.InstanceID == "" {
			f := failure
			emit(SearchEvent{Kind: "failure", Failure: &f})
		}
	}
	// A run that cut sources off has an unknown result set: caching it would
	// serve an incomplete list for the whole TTL, so retries stay live.
	if skipped == 0 {
		m.storeSearchCache(cacheKey, final, append(append([]SourceFailure{}, parked...), failures...))
	}
	emit(SearchEvent{Kind: "done", Total: len(final)})
	return final
}

// CrossSource looks for the same work on every other enabled source. It is used
// by the detail page and the reader's "换源" panel, so it must be resilient:
// individual failures are simply omitted from the result.
func (m *Manager) CrossSource(ctx context.Context, title, author, excludeInstanceID string, limit int) []SourceHit {
	title = strings.TrimSpace(title)
	if title == "" {
		return nil
	}
	if limit <= 0 {
		limit = 8
	}
	targetTitle := normalizeForKey(title)
	if targetTitle == "" {
		return nil
	}
	instances, err := ListInstances()
	if err != nil {
		return nil
	}
	budgetedCtx, cancelBudget := context.WithTimeout(ctx, crossSourceTimeout)
	defer cancelBudget()

	type outcome struct {
		instance Instance
		books    []Book
	}
	outcomes := make([]outcome, len(instances))
	sem := make(chan struct{}, searchAllConcurrency)
	var wg sync.WaitGroup
	for i, instance := range instances {
		if !instance.Enabled || instance.ID == excludeInstanceID {
			continue
		}
		wg.Add(1)
		go func(slot int, instance Instance) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-budgetedCtx.Done():
				return
			}
			_, provider, resolveErr := m.Resolve(instance.ID)
			if resolveErr != nil || !Supports(provider, CapSearch) {
				return
			}
			searchCtx, cancel := context.WithTimeout(budgetedCtx, crossSourceTimeout)
			defer cancel()
			books, searchErr := provider.Search(searchCtx, title, 1)
			if searchErr != nil {
				return
			}
			outcomes[slot] = outcome{instance: instance, books: books}
		}(i, instance)
	}
	wg.Wait()

	hits := make([]SourceHit, 0, len(outcomes))
	for _, out := range outcomes {
		if out.instance.ID == "" {
			continue
		}
		for _, book := range out.books {
			// Novel-only: never offer a comic source as a switch target.
			if book.Type == "comic" {
				continue
			}
			if !plausibleBookTitle(book.Title) {
				continue
			}
			if normalizeForKey(book.Title) != targetTitle {
				continue
			}
			if !authorsCompatible(author, book.Author) {
				continue
			}
			hits = append(hits, SourceHit{
				InstanceID:   out.instance.ID,
				InstanceName: sourceHitLabel(out.instance),
				Book:         book,
				LatencyMS:    LatencyOf(out.instance.ID),
			})
			break
		}
	}
	// Every source that carries the work is collected first, so the limit keeps
	// the fastest ones instead of whichever sources happened to answer first.
	SortHitsByLatency(hits)
	if len(hits) > limit {
		hits = hits[:limit]
	}
	return hits
}
