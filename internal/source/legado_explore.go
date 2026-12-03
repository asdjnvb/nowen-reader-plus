package source

import (
	"context"
	"fmt"
	"strings"
)

func (p *LegadoProvider) exploreCategories() []ExploreCategory {
	categories, err := ParseExploreURL(p.source.ExploreURL)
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
	target := p.resolve(fillTemplate(categoryURL, "", page))
	listCtx, err := p.fetchAndContext(ctx, target, p.source.BookSourceURL)
	if err != nil {
		return nil, err
	}
	rules := p.source.RuleExplore
	if strings.TrimSpace(rules.BookList) == "" {
		rules = p.source.RuleSearch
	}
	books := p.parseBooks(listCtx, rules.BookList, rules, page)
	if len(books) == 0 {
		return nil, fmt.Errorf("no books found in category")
	}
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
