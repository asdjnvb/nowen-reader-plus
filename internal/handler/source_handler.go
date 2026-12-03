package handler

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// SourceHandler exposes online book sources. All content calls go through the
// source.Manager so caching, adult gating and image host policy stay enforced.
// alternativesTTL keeps a "换源" lookup warm across panel opens. The list is
// derived from the aggregated search the user already ran, so a cache hit costs
// nothing at all; the TTL only bounds how stale that snapshot may be.
const alternativesTTL = 30 * time.Minute

// maxAlternativesEntries bounds the in-memory "换源" cache.
const maxAlternativesEntries = 64

type alternativesCacheEntry struct {
	hits []source.SourceHit
	at   time.Time
	// origin records where the list came from: "search" when an aggregated
	// search snapshot already knew the work, "cross" when it had to scan.
	origin string
}

type SourceHandler struct {
	manager  *source.Manager
	altMu    sync.Mutex
	altCache map[string]alternativesCacheEntry
}

func NewSourceHandler() *SourceHandler {
	return &SourceHandler{
		manager:  source.DefaultManager,
		altCache: make(map[string]alternativesCacheEntry),
	}
}

func sourceError(c *gin.Context, err error) {
	message := err.Error()
	status := http.StatusBadGateway
	switch {
	case strings.Contains(message, "not found"):
		status = http.StatusNotFound
	case strings.Contains(message, "disabled") || strings.Contains(message, "adult sources"):
		status = http.StatusForbidden
	case strings.Contains(message, "required") || strings.Contains(message, "unknown") ||
		strings.Contains(message, "invalid") || strings.Contains(message, "does not support"):
		status = http.StatusBadRequest
	}
	c.JSON(status, gin.H{"error": message})
}

func publicInstance(instance source.Instance) gin.H {
	capabilities := []string{}
	if provider, err := source.NewProvider(instance); err == nil {
		capabilities = provider.Descriptor().Capabilities
	}
	return gin.H{
		"id":           instance.ID,
		"name":         instance.Name,
		"provider":     instance.Provider,
		"baseUrl":      instance.BaseURL,
		"enabled":      instance.Enabled,
		"adult":        instance.Adult,
		"group":        instance.Group,
		"capabilities": capabilities,
	}
}

// SourceGroups lists the distinct non-empty groups plus a count, so the client
// can render a group filter without fetching every instance.
func (h *SourceHandler) SourceGroups(c *gin.Context) {
	instances, err := source.ListInstances()
	if err != nil {
		sourceError(c, err)
		return
	}
	counts := map[string]int{}
	ungrouped := 0
	for _, instance := range instances {
		if !instance.Enabled {
			continue
		}
		group := strings.TrimSpace(instance.Group)
		if group == "" {
			ungrouped++
			continue
		}
		counts[group]++
	}
	type groupInfo struct {
		Name  string `json:"name"`
		Count int    `json:"count"`
	}
	groups := make([]groupInfo, 0, len(counts))
	for name, count := range counts {
		groups = append(groups, groupInfo{Name: name, Count: count})
	}
	sort.Slice(groups, func(i, j int) bool { return groups[i].Name < groups[j].Name })
	c.JSON(http.StatusOK, gin.H{"groups": groups, "ungrouped": ungrouped})
}

// SetInstanceGroup moves one source into a group (empty string clears it).
func (h *SourceHandler) SetInstanceGroup(c *gin.Context) {
	var payload struct {
		Group string `json:"group"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	instance, ok, err := source.GetInstance(c.Param("id"))
	if err != nil {
		sourceError(c, err)
		return
	}
	if !ok {
		c.JSON(http.StatusNotFound, gin.H{"error": "source instance not found"})
		return
	}
	instance.Group = strings.TrimSpace(payload.Group)
	saved, err := source.SaveInstance(instance)
	if err != nil {
		sourceError(c, err)
		return
	}
	h.manager.ClearSearchCache()
	c.JSON(http.StatusOK, gin.H{"instance": saved})
}

// GET /api/sources — providers plus instances visible to the current user.
func (h *SourceHandler) List(c *gin.Context) {
	instances, err := source.ListInstances()
	if err != nil {
		sourceError(c, err)
		return
	}
	visible := make([]gin.H, 0, len(instances))
	for _, instance := range instances {
		if instance.Enabled {
			visible = append(visible, publicInstance(instance))
		}
	}
	c.JSON(http.StatusOK, gin.H{
		"providers": source.RegisteredProviders(),
		"instances": visible,
	})
}

func (h *SourceHandler) ListProviders(c *gin.Context) {
	c.JSON(http.StatusOK, gin.H{"providers": source.RegisteredProviders()})
}

type sourceBookResponse struct {
	source.Book
	InLibrary bool `json:"inLibrary"`
}

// enrichBooks adds each book's online-shelf membership so the source page can
// render "加入书库" vs "已在书库" without a second round trip.
func (h *SourceHandler) enrichBooks(instanceID string, books []source.Book) []sourceBookResponse {
	// The online library is novel-only: drop comic-type results from search and
	// discover before they ever reach the client. Book.Type is always set by the
	// provider ("novel"|"comic"), so an empty value is kept as a novel.
	ids := make([]string, 0, len(books))
	for _, book := range books {
		if book.Type == "comic" || book.ID == "" {
			continue
		}
		ids = append(ids, source.VirtualID(instanceID, book.ID))
	}
	status, err := store.OnlineLibraryStatus(ids)
	if err != nil {
		status = map[string]bool{}
	}
	result := make([]sourceBookResponse, 0, len(books))
	for _, book := range books {
		if book.Type == "comic" {
			continue
		}
		result = append(result, sourceBookResponse{
			Book:      book,
			InLibrary: status[source.VirtualID(instanceID, book.ID)],
		})
	}
	return result
}

func (h *SourceHandler) ListInstances(c *gin.Context) {
	instances, err := source.ListInstances()
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instances": instances})
}

func (h *SourceHandler) CreateInstance(c *gin.Context) {
	var payload source.Instance
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	user := middleware.GetCurrentUser(c)
	if user == nil && payload.ID != "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "id is assigned by the server"})
		return
	}
	payload.ID = ""
	instance, err := source.SaveInstance(payload)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instance": instance})
}

func (h *SourceHandler) UpdateInstance(c *gin.Context) {
	var payload source.Instance
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	payload.ID = c.Param("id")
	instance, err := source.SaveInstance(payload)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"instance": instance})
}

func (h *SourceHandler) DeleteInstance(c *gin.Context) {
	if err := source.DeleteInstance(c.Param("id")); err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

func (h *SourceHandler) Search(c *gin.Context) {
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	books, err := h.manager.Search(c.Request.Context(), c.Param("id"), c.Query("q"), page)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"books": h.enrichBooks(c.Param("id"), books)})
}

// SearchAll queries every enabled source and merges the same work across
// sources. The client renders one card per work with a source count.
func (h *SourceHandler) SearchAll(c *gin.Context) {
	query := strings.TrimSpace(c.Query("q"))
	if query == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "q is required"})
		return
	}
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	opts := source.SearchOptions{Page: page, Group: strings.TrimSpace(c.Query("group"))}
	groups, failures := h.manager.SearchAllInGroup(c.Request.Context(), query, opts)
	h.markGroupLibrary(groups)

	c.JSON(http.StatusOK, gin.H{
		"query":    query,
		"page":     page,
		"groups":   groups,
		"failures": failures,
	})
}

// markGroupLibrary fills each hit's InLibrary flag from the shelf membership
// table.
func (h *SourceHandler) markGroupLibrary(groups []source.BookGroup) {
	ids := make([]string, 0, len(groups)*2)
	for _, group := range groups {
		for _, hit := range group.Sources {
			ids = append(ids, source.VirtualID(hit.InstanceID, hit.Book.ID))
		}
	}
	status, err := store.OnlineLibraryStatus(ids)
	if err != nil {
		status = map[string]bool{}
	}
	for gi := range groups {
		for hi := range groups[gi].Sources {
			hit := &groups[gi].Sources[hi]
			hit.InLibrary = status[source.VirtualID(hit.InstanceID, hit.Book.ID)]
		}
	}
}

// SearchStream streams aggregated search results as each source answers, so the
// page fills in progressively instead of waiting for the slowest site.
func (h *SourceHandler) SearchStream(c *gin.Context) {
	query := strings.TrimSpace(c.Query("q"))
	if query == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "q is required"})
		return
	}
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	opts := source.SearchOptions{Page: page, Group: strings.TrimSpace(c.Query("group"))}

	c.Writer.Header().Set("Content-Type", "text/event-stream")
	c.Writer.Header().Set("Cache-Control", "no-cache")
	c.Writer.Header().Set("Connection", "keep-alive")
	c.Writer.Header().Set("X-Accel-Buffering", "no")
	c.Writer.Flush()

	// Library membership is per-hit, so resolve it lazily for the groups that
	// are actually streamed (cached replays included).
	h.manager.StreamSearch(c.Request.Context(), query, opts, func(event source.SearchEvent) {
		if event.Group != nil {
			if _, err := c.Writer.WriteString("event: group\n"); err != nil {
				return
			}
			group := *event.Group
			group.Sources = append([]source.SourceHit(nil), event.Group.Sources...)
			h.markGroupLibrary([]source.BookGroup{group})
			payload, _ := json.Marshal(group)
			fmt.Fprintf(c.Writer, "data: %s\n\n", payload)
			c.Writer.Flush()
			return
		}
		if event.Failure != nil {
			payload, _ := json.Marshal(event.Failure)
			fmt.Fprintf(c.Writer, "event: failure\ndata: %s\n\n", payload)
			c.Writer.Flush()
			return
		}
		payload, _ := json.Marshal(gin.H{"total": event.Total})
		fmt.Fprintf(c.Writer, "event: done\ndata: %s\n\n", payload)
		c.Writer.Flush()
	})
}

// untitledBookName is what the shelf shows when neither the source nor the
// cached snapshot knows the real name. It is deliberately not persisted as a
// source title: the next successful fetch should replace it.
const untitledBookName = "未命名作品"

func bookFromOnlineMeta(instanceID, bookRef string, meta *store.OnlineMeta) *source.Book {
	if meta == nil || strings.TrimSpace(meta.Title) == "" {
		return nil
	}
	return &source.Book{
		ID:          bookRef,
		Title:       meta.Title,
		Author:      meta.Author,
		Description: meta.Description,
		CoverURL:    meta.CoverURL,
		Type:        meta.Type,
		SourceID:    instanceID,
	}
}

// OnlineBook returns one online book's metadata. It reads the cached snapshot
// first and never searches other sources: the reader/detail page only asks for
// alternatives when the user opens the "换源" panel.
// ?refresh=1 deliberately re-fetches the upstream detail once.
func (h *SourceHandler) OnlineBook(c *gin.Context) {
	id := c.Param("id")
	instanceID, bookRef, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	instanceName := instanceID
	if instance, _, resolveErr := h.manager.Resolve(instanceID); resolveErr == nil {
		instanceName = instance.Name
	}
	inLibrary, _ := store.OnlineComicInLibrary(id)
	meta, _ := store.LoadOnlineMeta(id)
	refresh := c.Query("refresh") == "1"

	book := bookFromOnlineMeta(instanceID, bookRef, meta)
	// Remember which work the "换源" cache is keyed by before a refresh can
	// rewrite the title.
	previousAltKey := ""
	if book != nil {
		previousAltKey = source.NormalizeBookKey(book.Title, book.Author)
	} else if meta != nil {
		previousAltKey = source.NormalizeBookKey(meta.Title, meta.Author)
	}
	response := gin.H{
		"id":           id,
		"instanceId":   instanceID,
		"instanceName": instanceName,
		"inLibrary":    inLibrary,
		"meta":         meta,
	}

	// Older snapshots (and sources whose name rule missed) can carry the site's
	// own name as the title. Opening such a book is the natural moment to
	// replace it, so treat it as "no title cached" and re-read the page once.
	if book != nil && (book.Title == untitledBookName || source.LooksLikeSiteName(book.Title, instanceName) || !source.PlausibleBookTitle(book.Title)) {
		if meta != nil {
			meta.Title = ""
		}
		book = nil
	}

	if refresh || book == nil {
		// ?refresh=1 is the user's "re-fetch this book" button, so it must not
		// replay the 30 minute snapshot it is trying to replace.
		fetch := h.manager.Detail
		if refresh {
			fetch = h.manager.RefreshDetail
		}
		fetched, detailErr := fetch(c.Request.Context(), instanceID, bookRef)
		if detailErr != nil {
			if book == nil {
				sourceError(c, detailErr)
				return
			}
			response["stale"] = true
			response["warning"] = detailErr.Error()
		} else {
			// The provider can come back without a usable name (no rule, no
			// metadata). In that case keep whatever title the snapshot already
			// held instead of overwriting it with an empty string.
			previousTitle := ""
			if meta != nil {
				previousTitle = meta.Title
			}
			book = fetched
			if !source.PlausibleBookTitle(book.Title) || source.LooksLikeSiteName(book.Title, instanceName) {
				book.Title = previousTitle
			}
			if meta == nil {
				meta = &store.OnlineMeta{}
			}
			meta.InstanceID = instanceID
			meta.InstanceName = instanceName
			meta.Ref = bookRef
			// A refresh must not replace a good cached title with the URL or
			// site name some sources return when their title rule misses.
			if source.PlausibleBookTitle(book.Title) && !source.LooksLikeSiteName(book.Title, instanceName) {
				meta.Title = book.Title
			}
			meta.Author = book.Author
			meta.Description = book.Description
			meta.CoverURL = book.CoverURL
			meta.Type = book.Type
			meta.CachedAt = time.Now().Format(time.RFC3339)
			_ = store.SaveOnlineMeta(id, *meta)
			// A refresh is also the repair path for entries cached with a bad
			// title (site name or URL): push the corrected name to the shelf row.
			if source.PlausibleBookTitle(meta.Title) {
				_ = store.UpdateOnlineComicDetails(id, meta.Title, meta.Author, meta.Description, meta.CoverURL, meta.ChapterCount)
			}
			response["meta"] = meta
		}
	}
	if refresh && book != nil {
		// The refreshed title/author may resolve a different work, so drop both
		// the key computed from the old snapshot and the new one.
		h.clearAlternatives(previousAltKey)
		h.clearAlternatives(source.NormalizeBookKey(book.Title, book.Author))
	}
	response["book"] = book
	c.JSON(http.StatusOK, response)
}

func (h *SourceHandler) clearAlternatives(key string) {
	if key == "" {
		return
	}
	h.altMu.Lock()
	delete(h.altCache, key)
	h.altMu.Unlock()
}

// loadAlternatives returns a still-fresh list for one work.
func (h *SourceHandler) loadAlternatives(key string) (alternativesCacheEntry, bool) {
	if key == "" {
		return alternativesCacheEntry{}, false
	}
	h.altMu.Lock()
	defer h.altMu.Unlock()
	entry, found := h.altCache[key]
	if !found {
		return alternativesCacheEntry{}, false
	}
	if time.Since(entry.at) > alternativesTTL {
		delete(h.altCache, key)
		return alternativesCacheEntry{}, false
	}
	return entry, true
}

// storeAlternatives remembers a list, evicting expired and oldest entries.
func (h *SourceHandler) storeAlternatives(key string, hits []source.SourceHit, origin string) time.Time {
	if key == "" {
		return time.Time{}
	}
	now := time.Now()
	h.altMu.Lock()
	defer h.altMu.Unlock()
	if h.altCache == nil {
		h.altCache = make(map[string]alternativesCacheEntry)
	}
	for k, entry := range h.altCache {
		if time.Since(entry.at) > alternativesTTL {
			delete(h.altCache, k)
		}
	}
	if len(h.altCache) >= maxAlternativesEntries {
		var oldestKey string
		var oldestAt time.Time
		for k, entry := range h.altCache {
			if oldestKey == "" || entry.at.Before(oldestAt) {
				oldestKey, oldestAt = k, entry.at
			}
		}
		delete(h.altCache, oldestKey)
	}
	h.altCache[key] = alternativesCacheEntry{hits: hits, at: now, origin: origin}
	return now
}

// workFor returns what is known about the book: the cached snapshot when there
// is one, otherwise the upstream detail page.
func (h *SourceHandler) workFor(ctx context.Context, id, instanceID, bookRef string) (*source.Book, error) {
	meta, _ := store.LoadOnlineMeta(id)
	if book := bookFromOnlineMeta(instanceID, bookRef, meta); book != nil {
		return book, nil
	}
	return h.manager.Detail(ctx, instanceID, bookRef)
}

// alternativesFor returns the cached list of other sources, skipping the one
// currently being read and re-checking shelf membership (which changes often,
// so it is never part of the cached value).
func (h *SourceHandler) alternativesFor(hits []source.SourceHit, currentInstanceID string, limit int) []source.SourceHit {
	out := make([]source.SourceHit, 0, limit)
	ids := make([]string, 0, limit)
	for _, hit := range hits {
		if hit.InstanceID == currentInstanceID {
			continue
		}
		out = append(out, hit)
		ids = append(ids, source.VirtualID(hit.InstanceID, hit.Book.ID))
		if len(out) >= limit {
			break
		}
	}
	if len(out) == 0 {
		return out
	}
	status, _ := store.OnlineLibraryStatus(ids)
	for i := range out {
		out[i].InLibrary = status[ids[i]]
	}
	return out
}

// Alternatives lists the other sources that carry the same work. Results are
// taken from the aggregated search snapshot the user already ran whenever one
// is warm, so opening the panel does not trigger a second, "precise" scan; a
// cold work (opened from the shelf, never searched) still falls back to a
// cross-source scan, and ?refresh=1 always re-scans.
func (h *SourceHandler) Alternatives(c *gin.Context) {
	id := c.Param("id")
	instanceID, bookRef, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	instance, _, err := h.manager.Resolve(instanceID)
	if err != nil {
		sourceError(c, err)
		return
	}
	limit, _ := strconv.Atoi(c.Query("limit"))
	if limit <= 0 || limit > 20 {
		limit = 8
	}
	refresh := c.Query("refresh") == "1"

	book, err := h.workFor(c.Request.Context(), id, instanceID, bookRef)
	if err != nil {
		sourceError(c, err)
		return
	}
	if book == nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "book not found"})
		return
	}
	key := source.NormalizeBookKey(book.Title, book.Author)

	if !refresh {
		if entry, found := h.loadAlternatives(key); found {
			c.JSON(http.StatusOK, gin.H{
				"alternatives": h.alternativesFor(entry.hits, instanceID, limit),
				"instanceName": instance.Name,
				"cachedAt":     entry.at.Format(time.RFC3339),
				"origin":       entry.origin,
				"cached":       true,
			})
			return
		}
	}

	hits := make([]source.SourceHit, 0, limit+2)
	origin := "cross"
	at := time.Now()
	if !refresh {
		if cachedHits, cachedAt, found := h.manager.FindInCachedSearch(book.Title, book.Author, limit+2); found {
			hits = cachedHits
			at = cachedAt
			origin = "search"
		}
	}
	if len(hits) == 0 {
		hits = h.manager.CrossSource(c.Request.Context(), book.Title, book.Author, "", limit+2)
		at = time.Now()
		origin = "cross"
	}
	now := h.storeAlternatives(key, hits, origin)
	if now.IsZero() {
		now = at
	}
	if origin == "search" && !at.IsZero() {
		now = at
	}
	c.JSON(http.StatusOK, gin.H{
		"alternatives": h.alternativesFor(hits, instanceID, limit),
		"instanceName": instance.Name,
		"cachedAt":     now.Format(time.RFC3339),
		"origin":       origin,
		"cached":       false,
	})
}

// AlternativeChapters fills in the latest chapter name for every candidate in
// the switch-source list. It is a separate call on purpose: the list itself
// renders from cache instantly, and reading a table of contents is the only
// slow part. Manifests are cached on disk, so a second open is free.
func (h *SourceHandler) AlternativeChapters(c *gin.Context) {
	id := c.Param("id")
	instanceID, bookRef, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	book, err := h.workFor(c.Request.Context(), id, instanceID, bookRef)
	if err != nil || book == nil {
		c.JSON(http.StatusOK, gin.H{"items": []any{}})
		return
	}
	key := source.NormalizeBookKey(book.Title, book.Author)
	entry, found := h.loadAlternatives(key)
	if !found {
		c.JSON(http.StatusOK, gin.H{"items": []any{}})
		return
	}
	targets := h.alternativesFor(entry.hits, instanceID, 10)

	type chapterInfo struct {
		ID            string `json:"id"`
		InstanceID    string `json:"instanceId"`
		LatestChapter string `json:"latestChapter,omitempty"`
		ChapterCount  int    `json:"chapterCount,omitempty"`
	}
	items := make([]chapterInfo, len(targets))

	ctx, cancel := context.WithTimeout(c.Request.Context(), 12*time.Second)
	defer cancel()
	sem := make(chan struct{}, 6)
	var wg sync.WaitGroup
	for i := range targets {
		hit := targets[i]
		virtualID := source.VirtualID(hit.InstanceID, hit.Book.ID)
		items[i] = chapterInfo{ID: virtualID, InstanceID: hit.InstanceID}
		if hit.Book.Type == "comic" {
			continue
		}
		if hit.LatestChapter != "" {
			items[i].LatestChapter = hit.LatestChapter
			items[i].ChapterCount = hit.ChapterCount
			continue
		}
		// A book the user has opened already knows its latest chapter.
		if meta, metaErr := store.LoadOnlineMeta(virtualID); metaErr == nil && meta != nil && meta.LatestChapter != "" {
			items[i].LatestChapter = meta.LatestChapter
			items[i].ChapterCount = meta.ChapterCount
			continue
		}
		wg.Add(1)
		go func(slot int, hit source.SourceHit, virtualID string) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-ctx.Done():
				return
			}
			manifest, manifestErr := h.manager.Manifest(ctx, hit.InstanceID, hit.Book.ID)
			if manifestErr != nil || manifest == nil || len(manifest.Items) == 0 {
				return
			}
			items[slot].LatestChapter = strings.TrimSpace(manifest.Items[len(manifest.Items)-1].Title)
			items[slot].ChapterCount = len(manifest.Items)
		}(i, hit, virtualID)
	}
	wg.Wait()

	// Remember what we learned so the next panel open needs no manifest fetch.
	learned := make(map[string]chapterInfo, len(items))
	for _, item := range items {
		if item.LatestChapter != "" {
			learned[item.ID] = item
		}
	}
	if len(learned) > 0 {
		merged := make([]source.SourceHit, len(entry.hits))
		copy(merged, entry.hits)
		for i := range merged {
			virtualID := source.VirtualID(merged[i].InstanceID, merged[i].Book.ID)
			if extra, ok := learned[virtualID]; ok {
				merged[i].LatestChapter = extra.LatestChapter
				merged[i].ChapterCount = extra.ChapterCount
			}
		}
		h.altMu.Lock()
		h.altCache[key] = alternativesCacheEntry{hits: merged, at: entry.at, origin: entry.origin}
		h.altMu.Unlock()
	}

	c.JSON(http.StatusOK, gin.H{"items": items})
}

func decodeRef(c *gin.Context, key string) (string, bool) {
	ref, err := source.DecodeRef(c.Param(key))
	if err != nil {
		sourceError(c, err)
		return "", false
	}
	return ref, true
}

func (h *SourceHandler) Detail(c *gin.Context) {
	ref, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	instanceID := c.Param("id")
	book, err := h.manager.Detail(c.Request.Context(), instanceID, ref)
	if err != nil {
		sourceError(c, err)
		return
	}
	// The detail rule may have no name at all. Fall back to whatever the shelf
	// already cached from search rather than showing an empty heading.
	if book != nil && strings.TrimSpace(book.Title) == "" {
		if meta, metaErr := store.LoadOnlineMeta(source.VirtualID(instanceID, ref)); metaErr == nil && meta != nil {
			if source.PlausibleBookTitle(meta.Title) {
				book.Title = meta.Title
			}
		}
	}
	c.JSON(http.StatusOK, gin.H{"book": book})
}

func (h *SourceHandler) Manifest(c *gin.Context) {
	ref, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	manifest, err := h.manager.Manifest(c.Request.Context(), c.Param("id"), ref)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, manifest)
}

func (h *SourceHandler) Content(c *gin.Context) {
	bookRef, ok := decodeRef(c, "ref")
	if !ok {
		return
	}
	itemRef, ok := decodeRef(c, "item")
	if !ok {
		return
	}
	content, err := h.manager.Content(c.Request.Context(), c.Param("id"), bookRef, itemRef)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, content)
}

func (h *SourceHandler) Image(c *gin.Context) {
	rawURL := c.Query("url")
	if rawURL == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "url is required"})
		return
	}
	data, mediaType, err := h.manager.Image(c.Request.Context(), c.Param("id"), rawURL, c.Query("referer"))
	if err != nil {
		sourceError(c, err)
		return
	}
	c.Header("Cache-Control", "public, max-age=86400")
	c.Data(http.StatusOK, mediaType, data)
}

// ImportSources imports Legado book sources from pasted JSON, an uploaded
// file, or a subscription URL (admin only, enforced by the route group).
func (h *SourceHandler) ImportSources(c *gin.Context) {
	var payload struct {
		JSON         string `json:"json"`
		Subscription string `json:"subscription"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	var result source.ImportLegadoResult
	var err error
	switch {
	case strings.TrimSpace(payload.Subscription) != "":
		result, err = source.FetchLegadoSubscription(c.Request.Context(), strings.TrimSpace(payload.Subscription))
	case strings.TrimSpace(payload.JSON) != "":
		result, err = source.ImportLegadoJSON([]byte(payload.JSON))
	default:
		c.JSON(http.StatusBadRequest, gin.H{"error": "json or subscription is required"})
		return
	}
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

// UploadSources imports Legado book sources from a multipart .json file.
func (h *SourceHandler) UploadSources(c *gin.Context) {
	file, err := c.FormFile("file")
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "file is required"})
		return
	}
	if file.Size > 8<<20 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "file too large (max 8MB)"})
		return
	}
	opened, err := file.Open()
	if err != nil {
		sourceError(c, err)
		return
	}
	defer opened.Close()
	data := make([]byte, file.Size)
	if _, err := opened.Read(data); err != nil {
		sourceError(c, err)
		return
	}
	result, err := source.ImportLegadoJSON(data)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, result)
}

// ExploreCategories lists a source's Legado discover categories.
func (h *SourceHandler) ExploreCategories(c *gin.Context) {
	categories, err := h.manager.ExploreCategories(c.Request.Context(), c.Param("id"))
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"categories": categories})
}

// Explore lists books in a discover category by index.
func (h *SourceHandler) Explore(c *gin.Context) {
	index, err := strconv.Atoi(c.Param("index"))
	if err != nil || index < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid category index"})
		return
	}
	page, err := strconv.Atoi(c.DefaultQuery("page", "1"))
	if err != nil || page < 1 {
		page = 1
	}
	books, err := h.manager.Explore(c.Request.Context(), c.Param("id"), index, page)
	if err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"books": h.enrichBooks(c.Param("id"), books)})
}

// OnlineLibraryCount returns the number of online books on the dedicated shelf.
func (h *SourceHandler) OnlineLibraryCount(c *gin.Context) {
	count, err := store.CountOnlineLibraryComics()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "Failed to count online library"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"count": count})
}

// cacheOnlineBook fills the local snapshot of an online book. The client sends
// whatever it already knows from the list page, and anything the source can
// still provide is fetched once and stored so the shelf stays readable when the
// site is slow, blocked or gone.
func (h *SourceHandler) cacheOnlineBook(ctx context.Context, id, instanceID, bookRef string, payload struct {
	InLibrary   *bool  `json:"inLibrary"`
	Title       string `json:"title"`
	Author      string `json:"author"`
	Description string `json:"description"`
	CoverURL    string `json:"coverUrl"`
	Type        string `json:"type"`
}) (store.OnlineMeta, bool, string) {
	meta := store.OnlineMeta{
		InstanceID:  instanceID,
		Ref:         bookRef,
		Title:       source.TrimTitleNoise(payload.Title),
		Author:      strings.TrimSpace(payload.Author),
		Description: strings.TrimSpace(payload.Description),
		CoverURL:    strings.TrimSpace(payload.CoverURL),
		Type:        strings.TrimSpace(payload.Type),
		CachedAt:    time.Now().Format(time.RFC3339),
	}
	if instance, _, err := h.manager.Resolve(instanceID); err == nil {
		meta.InstanceName = instance.Name
	} else {
		meta.InstanceName = instanceID
	}
	// The client sends the title the list page showed, which comes from the
	// search rule. Drop it only when it is not a title at all.
	if !source.PlausibleBookTitle(meta.Title) || source.LooksLikeSiteName(meta.Title, meta.InstanceName) {
		meta.Title = ""
	}

	cached := false
	warning := ""
	if book, err := h.manager.Detail(ctx, instanceID, bookRef); err != nil {
		warning = err.Error()
	} else if book != nil {
		cached = true
		// Some sources answer the detail page without a title rule and fall
		// back to the book URL or to their own site name. The search page
		// already resolved the real title, so never let either clobber it.
		if source.PlausibleBookTitle(book.Title) && !source.LooksLikeSiteName(book.Title, meta.InstanceName) {
			meta.Title = source.TrimTitleNoise(book.Title)
		}
		if book.Author != "" {
			meta.Author = book.Author
		}
		if book.Description != "" {
			meta.Description = book.Description
		}
		if book.CoverURL != "" {
			meta.CoverURL = book.CoverURL
		}
		if book.Type != "" {
			meta.Type = book.Type
		}
	}
	if manifest, err := h.manager.Manifest(ctx, instanceID, bookRef); err == nil && manifest != nil {
		meta.ChapterCount = len(manifest.Items)
		if len(manifest.Items) > 0 {
			meta.LatestChapter = strings.TrimSpace(manifest.Items[len(manifest.Items)-1].Title)
		}
	}
	if meta.CoverURL != "" {
		if data, _, err := h.manager.Image(ctx, instanceID, meta.CoverURL, ""); err == nil && len(data) > 0 {
			if _, saveErr := store.SaveOnlineCover(id, data); saveErr == nil {
				meta.CoverCached = true
			}
		}
	}

	title := meta.Title
	if title == "" {
		// Nothing usable was known about this work. Say so instead of showing
		// the site's own name or a URL, both of which read as a real title.
		title = untitledBookName
	}
	filename := title
	if runes := []rune(filename); len(runes) > 120 {
		filename = string(runes[:120])
	}
	bookType := meta.Type
	if bookType == "" {
		bookType = "novel"
	}
	if err := store.UpsertOnlineComic(id, title, filename, meta.Author, meta.Description,
		meta.CoverURL, bookType, meta.InstanceName, meta.ChapterCount); err != nil {
		return meta, cached, err.Error()
	}
	_ = store.UpdateOnlineComicDetails(id, title, meta.Author, meta.Description, meta.CoverURL, meta.ChapterCount)
	_ = store.SaveOnlineMeta(id, meta)
	return meta, cached, warning
}

// SetOnlineLibrary adds or removes an online book from the dedicated shelf.
// Adding caches the book's metadata (title, author, synopsis, chapter count and
// cover) so the shelf does not depend on the source staying online.
func (h *SourceHandler) SetOnlineLibrary(c *gin.Context) {
	id := c.Param("id")
	instanceID, bookRef, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	var payload struct {
		InLibrary   *bool  `json:"inLibrary"`
		Title       string `json:"title"`
		Author      string `json:"author"`
		Description string `json:"description"`
		CoverURL    string `json:"coverUrl"`
		Type        string `json:"type"`
	}
	if err := c.ShouldBindJSON(&payload); err != nil || payload.InLibrary == nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "inLibrary is required"})
		return
	}
	if _, _, err := h.manager.Resolve(instanceID); err != nil {
		sourceError(c, err)
		return
	}

	response := gin.H{"success": true, "inLibrary": *payload.InLibrary}
	if *payload.InLibrary {
		cachedCtx, cancel := context.WithTimeout(c.Request.Context(), 45*time.Second)
		defer cancel()
		meta, cached, warning := h.cacheOnlineBook(cachedCtx, id, instanceID, bookRef, payload)
		if warning != "" && !cached {
			// The book is still added using the client-provided fields.
			response["warning"] = warning
		}
		response["cached"] = cached
		response["meta"] = meta
		// Warm the first chapters in the background. Adding a book must stay
		// fast, so this is deliberately fire-and-forget.
		if cached && meta.ChapterCount > 0 {
			source.StartInitialCache(id, instanceID, bookRef, h.manager)
		}
	}
	if err := store.SetOnlineComicInLibrary(id, *payload.InLibrary); err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "Online book not found"})
		return
	}
	c.JSON(http.StatusOK, response)
}

// ChapterCacheStatus reports how many chapter bodies are cached and the
// progress of the current background prefetch job.
func (h *SourceHandler) ChapterCacheStatus(c *gin.Context) {
	id := c.Param("id")
	if _, _, ok := source.ParseVirtualID(id); !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	indexes, err := store.CachedChapterIndexes(id)
	if err != nil {
		sourceError(c, err)
		return
	}
	job := source.PrefetchStatus(id)
	c.JSON(http.StatusOK, gin.H{
		"cachedCount": len(indexes),
		"cached":      indexes,
		"job":         job,
	})
}

// StartChapterCache starts a background job that caches chapters. Modes:
// "initial" (first 20), "around" (current + next 20), "all" (whole book).
func (h *SourceHandler) StartChapterCache(c *gin.Context) {
	id := c.Param("id")
	instanceID, bookRef, ok := source.ParseVirtualID(id)
	if !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	var payload struct {
		Mode string `json:"mode"`
		From int    `json:"from"`
		All  bool   `json:"all"`
	}
	_ = c.ShouldBindJSON(&payload)
	mode := payload.Mode
	if payload.All {
		mode = "all"
	}
	if mode == "" {
		mode = "initial"
	}
	var job store.OnlineCacheJob
	switch mode {
	case "initial":
		job = source.StartInitialCache(id, instanceID, bookRef, h.manager)
	case "around":
		job = source.StartAroundCache(id, instanceID, bookRef, payload.From, 1<<20, h.manager)
	case "all":
		total := 0
		if meta, _ := store.LoadOnlineMeta(id); meta != nil {
			total = meta.ChapterCount
		}
		if total <= 0 {
			if manifest, mErr := h.manager.Manifest(c.Request.Context(), instanceID, bookRef); mErr == nil && manifest != nil {
				total = len(manifest.Items)
			}
		}
		if total <= 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "章节数未知，无法缓存全本"})
			return
		}
		job = source.StartAllCache(id, instanceID, bookRef, total, h.manager)
	default:
		c.JSON(http.StatusBadRequest, gin.H{"error": "unknown cache mode"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"job": job})
}

// CancelChapterCache stops the current prefetch job without deleting chapters
// that are already cached.
func (h *SourceHandler) CancelChapterCache(c *gin.Context) {
	id := c.Param("id")
	if _, _, ok := source.ParseVirtualID(id); !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	cancelled := source.CancelPrefetch(id)
	c.JSON(http.StatusOK, gin.H{"cancelled": cancelled})
}

// ClearChapterCache removes all cached chapter bodies for one book.
func (h *SourceHandler) ClearChapterCache(c *gin.Context) {
	id := c.Param("id")
	if _, _, ok := source.ParseVirtualID(id); !ok {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid online book id"})
		return
	}
	source.CancelPrefetch(id)
	if err := store.ClearOnlineChapters(id); err != nil {
		sourceError(c, err)
		return
	}
	_ = store.ClearCacheJob(id)
	c.JSON(http.StatusOK, gin.H{"success": true})
}

func (h *SourceHandler) CacheStats(c *gin.Context) {
	c.JSON(http.StatusOK, h.manager.CacheStats())
}

func (h *SourceHandler) ClearCache(c *gin.Context) {
	if err := h.manager.ClearCache(); err != nil {
		sourceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"success": true})
}

// VerifySource runs the full rule chain against one source and reports each
// stage, so an admin can see whether the site is down or a rule broke.
func (h *SourceHandler) VerifySource(c *gin.Context) {
	result := h.manager.Verify(c.Request.Context(), c.Param("id"))
	h.reclassifyAfterVerify([]source.VerifyResult{result})
	c.JSON(http.StatusOK, result)
}

// reclassifyAfterVerify moves failed sources into the shared "校验失败" bucket
// and pulls recovered ones back out, so the user can isolate broken sources
// without doing it by hand.
func (h *SourceHandler) reclassifyAfterVerify(results []source.VerifyResult) {
	changed := false
	for _, result := range results {
		instance, ok, err := source.GetInstance(result.InstanceID)
		if err != nil || !ok {
			continue
		}
		if result.OK {
			// Only auto-clear the bucket we own; a user-chosen group stays.
			if instance.Group == source.FailedSourceGroup {
				instance.Group = ""
				if _, err := source.SaveInstance(instance); err == nil {
					changed = true
				}
			}
			continue
		}
		if instance.Group != source.FailedSourceGroup {
			instance.Group = source.FailedSourceGroup
			if _, err := source.SaveInstance(instance); err == nil {
				changed = true
			}
		}
	}
	if changed {
		h.manager.ClearSearchCache()
	}
}

// VerifySources verifies all enabled instances, or the requested subset.
func (h *SourceHandler) VerifySources(c *gin.Context) {
	var payload struct {
		IDs []string `json:"ids"`
	}
	_ = c.ShouldBindJSON(&payload)
	ids := payload.IDs
	if len(ids) == 0 {
		instances, err := source.ListInstances()
		if err != nil {
			sourceError(c, err)
			return
		}
		for _, instance := range instances {
			if instance.Enabled {
				ids = append(ids, instance.ID)
			}
		}
	}
	if len(ids) == 0 {
		c.JSON(http.StatusOK, gin.H{"results": []source.VerifyResult{}})
		return
	}
	results := h.manager.VerifyMany(c.Request.Context(), ids)
	h.reclassifyAfterVerify(results)
	c.JSON(http.StatusOK, gin.H{"results": results})
}
