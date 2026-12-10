package source

import (
	"context"
	"fmt"
	"strings"
)

func (p *LegadoProvider) exploreCategories() []ExploreCategory {
	raw := strings.TrimSpace(p.source.ExploreURL)
	if containsJSRule(raw) {
		// A scripted exploreUrl builds its category list at runtime; the script
		// returns the JSON/text form ParseExploreURL already understands.
		if expanded := p.expandURLRule(raw, "", 1, context.Background(), nil); expanded != "" {
			raw = expanded
		}
	}
	categories, err := ParseExploreURL(raw)
	if err != nil {
		return nil
	}
	return categories
}

// ExploreCategories returns the discover categories declared by the source.
func (p *LegadoProvider) ExploreCategories() []ExploreCategory {
	return p.exploreCategories()
}

// Explore lists books in a discover/bangumi category. categoryURL is selected
// from exploreUrl; the same ruleSearch/ruleExplore rules parse the result.
func (p *LegadoProvider) Explore(ctx context.Context, categoryURL string, page int) ([]Book, error) {
	if strings.TrimSpace(categoryURL) == "" {
		return nil, fmt.Errorf("explore URL is required")
	}
	// Legado allows a trailing request-options object (",{\"charset\":\"gbk\"}")
	// and several alternative URLs. Keeping the options inside the URL makes the
	// request 404 on every site that uses that syntax.
	var target string
	var opts RequestOptions
	for _, candidate := range strings.FieldsFunc(categoryURL, func(r rune) bool { return r == '\n' || r == '|' }) {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" {
			continue
		}
		if containsJSRule(candidate) {
			candidate = p.expandURLRule(candidate, "", page, ctx, nil)
			if strings.TrimSpace(candidate) == "" {
				continue
			}
		}
		parsed, requestOptions := splitURLAndOptions(fillTemplateWithBase(candidate, "", page, p.source.BookSourceURL))
		target = p.resolve(parsed)
		if target != "" {
			opts = requestOptions
			if opts.Method == "POST" {
				opts.Body = fillRequestTemplate(opts.Body, "", page)
			}
			break
		}
	}
	if target == "" {
		return nil, fmt.Errorf("explore URL is required")
	}
	listCtx, err := p.fetchWithOptions(ctx, target, p.source.BookSourceURL, opts)
	if err != nil {
		return nil, err
	}
	rules := p.source.RuleExplore
	if strings.TrimSpace(rules.BookList) == "" {
		rules = p.source.RuleSearch
	}
	books := p.parseBooks(listCtx, rules.BookList, rules, page)
	// An empty list is a legitimate answer: a category can be empty, or a
	// site may have changed its markup. Raising an error here made the whole
	// discover page report "加载失败" instead of simply showing no books.
	return books, nil
}

// categoryIndex is a helper for the HTTP layer to address a category by index.
func (p *LegadoProvider) categoryURL(index int) (string, error) {
	categories := p.exploreCategories()
	if index < 0 || index >= len(categories) {
		return "", fmt.Errorf("category index out of range")
	}
	return categories[index].URL, nil
}
