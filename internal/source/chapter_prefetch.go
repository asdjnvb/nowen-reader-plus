package source

import (
	"context"
	"fmt"
	"sort"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/store"
)

// Chapter prefetch runs in the background so adding a book or opening a
// chapter never waits for dozens of upstream requests. At most one job runs
// per book; starting a new one cancels the previous job.

const (
	prefetchConcurrency = 3
	prefetchTimeout     = 25 * time.Second
	prefetchFirstCount  = 20
	prefetchAroundCount = 20
)

type PrefetchJob struct {
	mu       sync.Mutex
	cancel   context.CancelFunc
	comicID  string
	kind     string
	snapshot store.OnlineCacheJob
}

var prefetchRegistry = struct {
	sync.Mutex
	jobs map[string]*PrefetchJob
}{jobs: make(map[string]*PrefetchJob)}

// startPrefetch launches a background job that caches chapter bodies.
func startPrefetch(comicID, instanceID, bookRef, kind string, indexes []int, manager *Manager) store.OnlineCacheJob {
	if comicID == "" || len(indexes) == 0 {
		return store.OnlineCacheJob{}
	}
	job := store.OnlineCacheJob{
		ComicID:   comicID,
		Kind:      kind,
		Status:    "running",
		Total:     len(indexes),
		StartedAt: time.Now().Format(time.RFC3339),
		UpdatedAt: time.Now().Format(time.RFC3339),
	}
	_ = store.SaveCacheJob(job)

	ctx, cancel := context.WithCancel(context.Background())
	runner := &PrefetchJob{cancel: cancel, comicID: comicID, kind: kind, snapshot: job}
	prefetchRegistry.Lock()
	old := prefetchRegistry.jobs[comicID]
	if old != nil && old.cancel != nil {
		// A full-book cache must not be downgraded to a small window just
		// because the reader turned a page. Keep the longer job running.
		if old.kind == "all" && kind != "all" {
			prefetchRegistry.Unlock()
			cancel()
			if existing := PrefetchStatus(comicID); existing != nil {
				return *existing
			}
			return job
		}
		old.cancel()
	}
	prefetchRegistry.jobs[comicID] = runner
	prefetchRegistry.Unlock()

	go runPrefetch(ctx, cancel, runner, instanceID, bookRef, indexes, manager)
	return job
}

func runPrefetch(ctx context.Context, cancel context.CancelFunc, runner *PrefetchJob, instanceID, bookRef string, indexes []int, manager *Manager) {
	defer cancel()
	defer func() {
		prefetchRegistry.Lock()
		if prefetchRegistry.jobs[runner.comicID] == runner {
			delete(prefetchRegistry.jobs, runner.comicID)
		}
		prefetchRegistry.Unlock()
	}()

	// Fetch the manifest once for the whole job. Managers already cache it,
	// but resolving the provider per chapter still costs time on large books.
	manifest, manifestErr := manager.Manifest(ctx, instanceID, bookRef)
	if manifestErr != nil {
		runner.mu.Lock()
		snapshot := runner.snapshot
		snapshot.Status = "failed"
		snapshot.Message = manifestErr.Error()
		snapshot.UpdatedAt = time.Now().Format(time.RFC3339)
		runner.snapshot = snapshot
		runner.mu.Unlock()
		_ = store.SaveCacheJob(snapshot)
		return
	}

	sem := make(chan struct{}, prefetchConcurrency)
	var wg sync.WaitGroup
	var mu sync.Mutex
	done := 0
	failed := 0

	// Feed one chapter at a time so a cancelled job stops issuing requests
	// without waiting for the whole queue to drain.
dispatch:
	for _, index := range indexes {
		select {
		case <-ctx.Done():
			break dispatch
		case sem <- struct{}{}:
		}
		if ctx.Err() != nil {
			<-sem
			break dispatch
		}
		wg.Add(1)
		go func(chapterIndex int) {
			defer wg.Done()
			defer func() { <-sem }()

			chapterCtx, chapterCancel := context.WithTimeout(ctx, prefetchTimeout)
			defer chapterCancel()
			if err := cacheOneChapter(chapterCtx, manager, instanceID, bookRef, manifest, chapterIndex); err != nil {
				mu.Lock()
				failed++
				mu.Unlock()
			}
			mu.Lock()
			done++
			snapshot := store.OnlineCacheJob{
				ComicID: runner.comicID, Kind: runner.kind, Status: "running",
				Total: len(indexes), Done: done, Failed: failed,
				StartedAt: runner.snapshot.StartedAt, UpdatedAt: time.Now().Format(time.RFC3339),
			}
			runner.mu.Lock()
			runner.snapshot = snapshot
			runner.mu.Unlock()
			mu.Unlock()
			_ = store.SaveCacheJob(snapshot)
		}(index)
	}
	wg.Wait()

	status := "done"
	message := ""
	if ctx.Err() != nil {
		status = "cancelled"
		message = "cancelled"
	} else if failed > 0 {
		message = fmt.Sprintf("%d chapters failed", failed)
	}
	runner.mu.Lock()
	snapshot := runner.snapshot
	snapshot.Status = status
	snapshot.Message = message
	snapshot.UpdatedAt = time.Now().Format(time.RFC3339)
	runner.snapshot = snapshot
	runner.mu.Unlock()
	_ = store.SaveCacheJob(snapshot)
}

// cacheOneChapter fetches one chapter body and mirrors it to disk.
func cacheOneChapter(ctx context.Context, manager *Manager, instanceID, bookRef string, manifest *Manifest, index int) error {
	if manifest == nil || index < 0 || index >= len(manifest.Items) {
		return fmt.Errorf("chapter index out of range")
	}
	item := manifest.Items[index]
	content, err := manager.Content(ctx, instanceID, bookRef, item.Ref)
	if err != nil || content == nil {
		if err == nil {
			err = fmt.Errorf("empty chapter")
		}
		return err
	}
	title := item.Title
	if title == "" {
		title = item.ID
	}
	// A prefetched chapter must look exactly like a directly opened one: strip
	// the heading copy and script junk the source put in the body.
	if len(content.Images) == 0 {
		content.Text = CleanChapterBody(content.Text, title)
	}
	return store.SaveOnlineChapter(VirtualID(instanceID, bookRef), index, store.OnlineChapterPayload{
		Title:     title,
		Text:      content.Text,
		Images:    content.Images,
		MediaType: content.MediaType,
	})
}

// PrefetchStatus returns the live status of a cache job, including progress
// made in memory before the next DB write.
func PrefetchStatus(comicID string) *store.OnlineCacheJob {
	prefetchRegistry.Lock()
	runner := prefetchRegistry.jobs[comicID]
	prefetchRegistry.Unlock()
	if runner != nil {
		runner.mu.Lock()
		snapshot := runner.snapshot
		runner.mu.Unlock()
		return &snapshot
	}
	job, _ := store.LoadCacheJob(comicID)
	return job
}

// CancelPrefetch stops a running job. Progress already written is kept.
func CancelPrefetch(comicID string) bool {
	prefetchRegistry.Lock()
	runner := prefetchRegistry.jobs[comicID]
	prefetchRegistry.Unlock()
	if runner == nil {
		return false
	}
	runner.cancel()
	return true
}

// StartInitialCache caches the first N chapters of a newly added book.
func StartInitialCache(comicID, instanceID, bookRef string, manager *Manager) store.OnlineCacheJob {
	indexes := make([]int, 0, prefetchFirstCount)
	for i := 0; i < prefetchFirstCount; i++ {
		indexes = append(indexes, i)
	}
	return startPrefetch(comicID, instanceID, bookRef, "initial", indexes, manager)
}

// StartAllCache caches every chapter of a book.
func StartAllCache(comicID, instanceID, bookRef string, total int, manager *Manager) store.OnlineCacheJob {
	indexes := make([]int, 0, total)
	for i := 0; i < total; i++ {
		indexes = append(indexes, i)
	}
	return startPrefetch(comicID, instanceID, bookRef, "all", indexes, manager)
}

// StartAroundCache caches the current chapter plus the following chapters.
// Already cached chapters are skipped so re-reading a chapter is cheap.
func StartAroundCache(comicID, instanceID, bookRef string, from, total int, manager *Manager) store.OnlineCacheJob {
	cached, _ := store.CachedChapterIndexes(comicID)
	indexes := make([]int, 0, prefetchAroundCount)
	for i := from; i < from+prefetchAroundCount && i < total; i++ {
		if !cached[i] {
			indexes = append(indexes, i)
		}
	}
	sort.Ints(indexes)
	return startPrefetch(comicID, instanceID, bookRef, "around", indexes, manager)
}
