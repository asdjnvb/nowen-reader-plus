package source

import (
	"fmt"
	"sort"
	"time"
)

// searchResultTTL keeps a finished aggregated result warm for a few minutes so
// switching tabs, going back to a result page, or retrying the same keyword
// does not re-hit every upstream site.
const searchResultTTL = 10 * time.Minute

// maxSearchCacheEntries bounds the in-memory snapshot cache.
const maxSearchCacheEntries = 64

// cachedSearch is one stored aggregated result.
type cachedSearch struct {
	groups   []BookGroup
	failures []SourceFailure
	at       time.Time
}

// searchCacheKey identifies one result snapshot. The group is part of the key so
// "all sources" and "only group X" never collide.
func searchCacheKey(query string, opts SearchOptions) string {
	return fmt.Sprintf("%s|%d|%s", query, opts.Page, opts.Group)
}

// loadSearchCache returns a still-fresh snapshot, if any.
func (m *Manager) loadSearchCache(key string) ([]BookGroup, []SourceFailure, bool) {
	m.searchMu.Lock()
	defer m.searchMu.Unlock()
	entry, ok := m.searchCache[key]
	if !ok {
		return nil, nil, false
	}
	if time.Since(entry.at) > searchResultTTL {
		delete(m.searchCache, key)
		return nil, nil, false
	}
	return entry.groups, entry.failures, true
}

// storeSearchCache saves a finished result, evicting expired entries first.
func (m *Manager) storeSearchCache(key string, groups []BookGroup, failures []SourceFailure) {
	m.searchMu.Lock()
	defer m.searchMu.Unlock()
	if m.searchCache == nil {
		m.searchCache = map[string]cachedSearch{}
	}
	for k, entry := range m.searchCache {
		if time.Since(entry.at) > searchResultTTL {
			delete(m.searchCache, k)
		}
	}
	if len(m.searchCache) >= maxSearchCacheEntries {
		// Drop the oldest entry; the cache is a convenience, not a source of truth.
		var oldestKey string
		var oldestAt time.Time
		for k, entry := range m.searchCache {
			if oldestKey == "" || entry.at.Before(oldestAt) {
				oldestKey, oldestAt = k, entry.at
			}
		}
		if oldestKey != "" {
			delete(m.searchCache, oldestKey)
		}
	}
	m.searchCache[key] = cachedSearch{groups: groups, failures: failures, at: time.Now()}
}

// FindInCachedSearch returns every source copy of one work that a recent
// aggregated search already found. The switch-source panel uses it so a result
// the user has just paid for is reused instead of querying every site again.
// Snapshots are searched newest first; at reports how fresh the hit is.
func (m *Manager) FindInCachedSearch(title, author string, limit int) ([]SourceHit, time.Time, bool) {
	titleKey := normalizeForKey(title)
	if titleKey == "" {
		return nil, time.Time{}, false
	}
	if limit <= 0 {
		limit = 8
	}

	m.searchMu.Lock()
	snapshots := make([]cachedSearch, 0, len(m.searchCache))
	for _, entry := range m.searchCache {
		if time.Since(entry.at) <= searchResultTTL {
			snapshots = append(snapshots, entry)
		}
	}
	m.searchMu.Unlock()
	if len(snapshots) == 0 {
		return nil, time.Time{}, false
	}
	sort.SliceStable(snapshots, func(i, j int) bool { return snapshots[i].at.After(snapshots[j].at) })

	seen := make(map[string]bool, limit)
	hits := make([]SourceHit, 0, limit)
	var at time.Time
	for _, snapshot := range snapshots {
		for _, group := range snapshot.groups {
			if normalizeForKey(group.Title) != titleKey {
				continue
			}
			if !authorsCompatible(author, group.Author) {
				continue
			}
			if at.IsZero() {
				at = snapshot.at
			}
			for _, hit := range group.Sources {
				// Same rule as CrossSource: never offer a comic as the target
				// of a novel's "switch source".
				if hit.Book.Type == "comic" || seen[hit.InstanceID] {
					continue
				}
				seen[hit.InstanceID] = true
				hits = append(hits, hit)
			}
		}
	}
	// The snapshot's order is whatever it was when it was stored; the switch
	// source panel wants the fastest source first, as of now.
	RefreshHitLatency(hits)
	if len(hits) > limit {
		hits = hits[:limit]
	}
	return hits, at, len(hits) > 0
}

// ClearSearchCache drops every snapshot. Called when sources change so stale
// results from a disabled source do not linger.
func (m *Manager) ClearSearchCache() {
	m.searchMu.Lock()
	defer m.searchMu.Unlock()
	m.searchCache = map[string]cachedSearch{}
}
