package source

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
)

// Aggregated search runs the same keyword across every enabled source. Results
// that share a normalized title *and* author are merged into one work so the
// user sees a single card with several interchangeable sources.

const (
	// searchAllConcurrency caps parallel upstream requests. Public book sites
	// are slow and rate limited; a dozen in flight keeps latency reasonable
	// without looking like a scraper.
	searchAllConcurrency = 12
	// searchAllTimeout bounds one source. A dead site must not stall the page.
	searchAllTimeout = 12 * time.Second
	// searchAllBudget bounds the whole aggregated query. Sources that have not
	// answered by then are reported as failures so the page can render partial
	// results instead of spinning.
	searchAllBudget = 30 * time.Second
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

// plausibleBookTitle rejects list entries whose name rule fell back to a URL or
// an empty string. Those rows would otherwise show up as their own "works" and
// pollute the merged result.
func plausibleBookTitle(title string) bool {
	trimmed := strings.TrimSpace(title)
	if trimmed == "" {
		return false
	}
	lowered := strings.ToLower(trimmed)
	if strings.HasPrefix(lowered, "http://") || strings.HasPrefix(lowered, "https://") {
		return false
	}
	if strings.Contains(trimmed, "://") {
		return false
	}
	return true
}

func sourceHitLabel(instance Instance) string {
	if strings.TrimSpace(instance.Name) != "" {
		return instance.Name
	}
	return instance.ID
}

// relevanceRank tiers a result against the keyword so a page of search hits is
// ordered by how well it answers the query, not only by source count:
// 0 = title is the keyword, 1 = keyword appears in title or author, 2 = neither.
func relevanceRank(query, title, author string) int {
	needle := normalizeForKey(query)
	if needle == "" {
		return 2
	}
	hayTitle := normalizeForKey(title)
	if hayTitle == needle {
		return 0
	}
	if strings.Contains(hayTitle, needle) {
		return 1
	}
	if strings.Contains(normalizeForKey(stripAuthor(author)), needle) {
		return 1
	}
	return 2
}

// queryMatches reports whether one result mentions the keyword at all.
func queryMatches(query, title, author string) bool {
	return relevanceRank(query, title, author) < 2
}

// SearchAll queries every enabled source in parallel and merges identical
// works. Sources that fail are reported separately so the UI can explain the
// partial result instead of hiding it.
func (m *Manager) SearchAll(ctx context.Context, query string, page int) ([]BookGroup, []SourceFailure) {
	query = strings.TrimSpace(query)
	if query == "" {
		return nil, []SourceFailure{{Message: "搜索关键词不能为空"}}
	}
	if page < 1 {
		page = 1
	}
	instances, err := ListInstances()
	if err != nil {
		return nil, []SourceFailure{{Message: err.Error()}}
	}
	budgetedCtx, cancelBudget := context.WithTimeout(ctx, searchAllBudget)
	defer cancelBudget()

	type outcome struct {
		instance Instance
		books    []Book
		err      error
	}
	outcomes := make([]outcome, len(instances))
	sem := make(chan struct{}, searchAllConcurrency)
	var wg sync.WaitGroup
	for i, instance := range instances {
		if !instance.Enabled {
			continue
		}
		wg.Add(1)
		go func(slot int, instance Instance) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-budgetedCtx.Done():
				outcomes[slot] = outcome{instance: instance, err: fmt.Errorf("搜索超时，已跳过")}
				return
			}
			_, provider, resolveErr := m.Resolve(instance.ID)
			if resolveErr != nil {
				outcomes[slot] = outcome{instance: instance, err: resolveErr}
				return
			}
			if !Supports(provider, CapSearch) {
				outcomes[slot] = outcome{instance: instance, err: fmt.Errorf("该书源未配置搜索规则")}
				return
			}
			searchCtx, cancel := context.WithTimeout(budgetedCtx, searchAllTimeout)
			defer cancel()
			books, searchErr := provider.Search(searchCtx, query, page)
			outcomes[slot] = outcome{instance: instance, books: books, err: searchErr}
		}(i, instance)
	}
	wg.Wait()

	groups := make([]*BookGroup, 0, 32)
	// titleKey -> the groups sharing that title, so a source without an author
	// can still join the group that already knows the author.
	index := make(map[string][]*BookGroup, 32)
	failures := make([]SourceFailure, 0)
	for _, out := range outcomes {
		if out.instance.ID == "" {
			continue
		}
		if out.err != nil {
			failures = append(failures, SourceFailure{
				InstanceID:   out.instance.ID,
				InstanceName: sourceHitLabel(out.instance),
				Message:      out.err.Error(),
			})
			continue
		}
		// A source whose search rule answers every keyword with its front page
		// (magazine indexes, "latest updates" lists) would otherwise fill the
		// first page with unrelated works. Drop it and say so.
		if len(out.books) >= queryIgnoreThreshold {
			matched := 0
			for _, book := range out.books {
				if queryMatches(query, book.Title, book.Author) {
					matched++
				}
			}
			if matched == 0 {
				failures = append(failures, SourceFailure{
					InstanceID:   out.instance.ID,
					InstanceName: sourceHitLabel(out.instance),
					Message:      fmt.Sprintf("返回 %d 条结果但都与「%s」无关，已忽略", len(out.books), query),
				})
				continue
			}
		}
		for _, book := range out.books {
			// The online library is novel-only. Book.Type is always set by the
			// provider; skip comic results so they never form a search group.
			if book.Type == "comic" {
				continue
			}
			title := strings.TrimSpace(book.Title)
			if !plausibleBookTitle(title) {
				continue
			}
			titleKey := normalizeForKey(title)
			if titleKey == "" {
				continue
			}
			var group *BookGroup
			for _, candidate := range index[titleKey] {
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
					rank:   relevanceRank(query, title, book.Author),
				}
				index[titleKey] = append(index[titleKey], group)
				groups = append(groups, group)
			} else if group.Author == "" && strings.TrimSpace(book.Author) != "" {
				// The first source did not know the author; adopt the one that does.
				group.Author = strings.TrimSpace(book.Author)
				group.Key = NormalizeBookKey(group.Title, group.Author)
				group.rank = relevanceRank(query, group.Title, group.Author)
			}
			// One source contributes at most one copy per work: two entries with
			// the same title and author on the same site are the same reading
			// target, and counting them twice would fake a "N 源" badge.
			duplicate := false
			for _, hit := range group.Sources {
				if hit.InstanceID == out.instance.ID {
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
				InstanceID:   out.instance.ID,
				InstanceName: sourceHitLabel(out.instance),
				Book:         book,
			})
		}
	}

	sort.SliceStable(groups, func(i, j int) bool {
		if groups[i].rank != groups[j].rank {
			return groups[i].rank < groups[j].rank
		}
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
		merged = append(merged, *group)
	}
	return merged, failures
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

	hits := make([]SourceHit, 0, limit)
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
			})
			break
		}
		if len(hits) >= limit {
			break
		}
	}
	return hits
}
