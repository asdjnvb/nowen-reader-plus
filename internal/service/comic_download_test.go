package service

import (
	"archive/zip"
	"bytes"
	"context"
	"image"
	"image/color"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/comicsource"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// fakeComicProvider 用于测试下载流程（不访问外网）。
type fakeComicProvider struct {
	source   string
	book     comicsource.Book
	chapters []comicsource.ManifestItem

	manifestCalls int
	imageCalls    int
	refCalls      map[string]int
	failByRef     map[string]int
	mu            sync.Mutex
}

func (f *fakeComicProvider) ID() string { return f.source }

func (f *fakeComicProvider) Search(ctx context.Context, query string, page int) ([]comicsource.Book, error) {
	return []comicsource.Book{f.book}, nil
}

func (f *fakeComicProvider) Detail(ctx context.Context, ref string) (*comicsource.Book, error) {
	book := f.book
	return &book, nil
}

func (f *fakeComicProvider) Manifest(ctx context.Context, ref string) (*comicsource.Manifest, error) {
	f.mu.Lock()
	f.manifestCalls++
	f.mu.Unlock()
	return &comicsource.Manifest{Items: append([]comicsource.ManifestItem(nil), f.chapters...)}, nil
}

func (f *fakeComicProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	f.mu.Lock()
	f.imageCalls++
	if f.refCalls == nil {
		f.refCalls = make(map[string]int)
	}
	f.refCalls[rawURL]++
	shouldFail := false
	if f.failByRef != nil && f.failByRef[rawURL] > 0 {
		f.failByRef[rawURL]--
		shouldFail = true
	}
	f.mu.Unlock()
	if shouldFail || strings.Contains(rawURL, "fail") {
		return nil, "", io.ErrUnexpectedEOF
	}
	var buf bytes.Buffer
	img := image.NewRGBA(image.Rect(0, 0, 4, 4))
	for y := 0; y < 4; y++ {
		for x := 0; x < 4; x++ {
			img.Set(x, y, color.RGBA{R: 255, G: 0, B: 0, A: 255})
		}
	}
	if err := png.Encode(&buf, img); err != nil {
		return nil, "", err
	}
	return buf.Bytes(), "image/png", nil
}

func withFakeComicProvider(t *testing.T, provider comicsource.Provider) {
	t.Helper()
	original := comicSourceFactory
	comicSourceFactory = func(string) (comicsource.Provider, error) { return provider, nil }
	t.Cleanup(func() { comicSourceFactory = original })
}

func enableAdultSourcesForTest(t *testing.T) {
	t.Helper()
	original := config.GetSiteConfig()
	cfg := original
	enabled := true
	cfg.AdultSourcesEnabled = &enabled
	if err := config.SaveSiteConfig(&cfg); err != nil {
		t.Fatalf("save site config: %v", err)
	}
	t.Cleanup(func() { _ = config.SaveSiteConfig(&original) })
}

func waitComicDownloadJob(t *testing.T, id string) *store.ComicDownloadJob {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		job := ComicDownloadJobStatus(id)
		if job != nil && job.Status != store.ComicDownloadStatusQueued && job.Status != store.ComicDownloadStatusRunning {
			return job
		}
		time.Sleep(100 * time.Millisecond)
	}
	job := ComicDownloadJobStatus(id)
	t.Fatalf("下载任务超时未结束: %+v", job)
	return nil
}

func TestComicDownloadNamingHelpers(t *testing.T) {
	if got := sanitizeComicNamePart(" 作者/甲:测试? *书名. "); got != "作者_甲_测试_ _书名" {
		t.Fatalf("sanitizeComicNamePart = %q", got)
	}
	if got := sanitizeComicNamePart("   "); got != "" {
		t.Fatalf("blank should be empty, got %q", got)
	}
	if got := chapterNumberWidth(9); got != 2 {
		t.Fatalf("width(9)=%d", got)
	}
	if got := chapterNumberWidth(100); got != 3 {
		t.Fatalf("width(100)=%d", got)
	}
	manifest := &comicsource.Manifest{Items: []comicsource.ManifestItem{
		{Ref: "a", Volume: "第 1 话"},
		{Ref: "b", Volume: "第 1 话"},
		{Ref: "c", Volume: "第 2 话"},
	}}
	chapters := groupManifestChapters(manifest)
	if len(chapters) != 2 || len(chapters[0].Items) != 2 || len(chapters[1].Items) != 1 {
		t.Fatalf("groupManifestChapters unexpected: %+v", chapters)
	}
}

func TestComicDownloadSeriesSplitAndSkipExisting(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}
	enableAdultSourcesForTest(t)

	root := t.TempDir()
	lib := &model.Library{
		Name: "漫画下载测试", Type: "comic", Layout: "standard",
		RootPath: root, Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(lib); err != nil {
		t.Fatal(err)
	}

	provider := &fakeComicProvider{
		source: comicsource.SourceJM,
		book: comicsource.Book{
			ID: "123456", Title: "测试 书名", Author: "作者A", Description: "测试简介",
			Type: "comic", SourceID: comicsource.SourceJM,
			Categories: []string{"分类1"}, Tags: []string{"标签1"}, ChineseTeam: "汉化组",
		},
		chapters: []comicsource.ManifestItem{
			{Ref: "page-1", Volume: "第 1 话"},
			{Ref: "page-2", Volume: "第 1 话"},
			{Ref: "page-3", Volume: "第 2 话"},
		},
	}
	withFakeComicProvider(t, provider)

	job, err := StartComicDownload(comicsource.SourceJM, "123456", lib.ID)
	if err != nil {
		t.Fatalf("StartComicDownload: %v", err)
	}
	finished := waitComicDownloadJob(t, job.ID)
	if finished.Status != store.ComicDownloadStatusDone {
		t.Fatalf("job status = %s, message = %s", finished.Status, finished.Message)
	}
	if finished.Mode != comicDownloadSeries || finished.TargetPath != "[作者A] 测试 书名" {
		t.Fatalf("unexpected job target: mode=%s target=%q", finished.Mode, finished.TargetPath)
	}
	folder := filepath.Join(root, "[作者A] 测试 书名")
	first := filepath.Join(folder, "第01话.cbz")
	second := filepath.Join(folder, "第02话.cbz")
	for _, file := range []string{first, second} {
		if _, err := os.Stat(file); err != nil {
			t.Fatalf("expected file %s: %v", file, err)
		}
	}
	// 校验 CBZ 内的 ComicInfo.xml 与页数
	assertCBZ(t, first, "测试 书名 第01话", "作者A", 2)
	assertCBZ(t, second, "测试 书名 第02话", "作者A", 1)
	ids := strings.Split(finished.NewComicID, ",")
	if len(ids) != 2 {
		t.Fatalf("expected 2 new comic ids, got %q", finished.NewComicID)
	}
	for _, id := range ids {
		var title, author, description, metaSource string
		if err := store.DB().QueryRow(`SELECT title, author, description, metadataSource FROM "Comic" WHERE id = ?`, id).
			Scan(&title, &author, &description, &metaSource); err != nil {
			t.Fatalf("query comic %s: %v", id, err)
		}
		if !strings.Contains(title, "测试 书名 第") || author != "作者A" || description != "测试简介" || metaSource != "jm_download" {
			t.Fatalf("comic metadata mismatch: title=%q author=%q desc=%q source=%q", title, author, description, metaSource)
		}
	}
	var seriesCount int
	if err := store.DB().QueryRow(`SELECT COUNT(*) FROM "ComicSeries"`).Scan(&seriesCount); err == nil && seriesCount != 1 {
		t.Fatalf("expected series projection to contain 1 series, got %d", seriesCount)
	}

	// 再次下载同一作品：目标已存在，应跳过且不再拉目录/图片。
	manifestBefore := provider.manifestCalls
	imageBefore := provider.imageCalls
	job2, err := StartComicDownload(comicsource.SourceJM, "123456", lib.ID)
	if err != nil {
		t.Fatalf("second StartComicDownload: %v", err)
	}
	finished2 := waitComicDownloadJob(t, job2.ID)
	if finished2.Status != store.ComicDownloadStatusSkipped {
		t.Fatalf("second job status = %s, msg=%s", finished2.Status, finished2.Message)
	}
	if provider.manifestCalls != manifestBefore || provider.imageCalls != imageBefore {
		t.Fatalf("skip should not fetch manifest/images: manifest %d->%d image %d->%d",
			manifestBefore, provider.manifestCalls, imageBefore, provider.imageCalls)
	}
}

func TestComicDownloadSingleChapterUsesSingleFile(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}
	enableAdultSourcesForTest(t)

	root := t.TempDir()
	lib := &model.Library{
		Name: "单话下载测试", Type: "comic", Layout: "standard",
		RootPath: root, Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(lib); err != nil {
		t.Fatal(err)
	}
	provider := &fakeComicProvider{
		source: comicsource.SourceBika,
		book: comicsource.Book{
			ID: "c1", Title: "单话 书名", Author: "作者B", Type: "comic", SourceID: comicsource.SourceBika,
		},
		chapters: []comicsource.ManifestItem{
			{Ref: "p1", Volume: "第 1 话"},
			{Ref: "p2", Volume: "第 1 话"},
		},
	}
	withFakeComicProvider(t, provider)

	job, err := StartComicDownload(comicsource.SourceBika, "c1", lib.ID)
	if err != nil {
		t.Fatalf("StartComicDownload: %v", err)
	}
	finished := waitComicDownloadJob(t, job.ID)
	if finished.Status != store.ComicDownloadStatusDone {
		t.Fatalf("job status = %s, message = %s", finished.Status, finished.Message)
	}
	if finished.Mode != comicDownloadSingle {
		t.Fatalf("expected single mode, got %s", finished.Mode)
	}
	target := filepath.Join(root, "[作者B] 单话 书名.cbz")
	assertCBZ(t, target, "单话 书名", "作者B", 2)
}

func assertCBZ(t *testing.T, filePath, wantTitle, wantWriter string, wantPages int) {
	t.Helper()
	reader, err := zip.OpenReader(filePath)
	if err != nil {
		t.Fatalf("open cbz %s: %v", filePath, err)
	}
	defer reader.Close()
	info := ""
	pages := 0
	for _, f := range reader.File {
		if strings.EqualFold(f.Name, "ComicInfo.xml") {
			rc, err := f.Open()
			if err != nil {
				t.Fatal(err)
			}
			data, _ := io.ReadAll(rc)
			rc.Close()
			info = string(data)
			continue
		}
		if strings.HasSuffix(strings.ToLower(f.Name), ".png") || strings.HasSuffix(strings.ToLower(f.Name), ".jpg") {
			pages++
		}
	}
	if pages != wantPages {
		t.Fatalf("cbz pages = %d, want %d", pages, wantPages)
	}
	if !strings.Contains(info, "<Title>"+wantTitle+"</Title>") {
		t.Fatalf("ComicInfo missing title %q: %s", wantTitle, info)
	}
	if !strings.Contains(info, "<Writer>"+wantWriter+"</Writer>") {
		t.Fatalf("ComicInfo missing writer %q: %s", wantWriter, info)
	}
}

func (f *fakeComicProvider) refCallCount(ref string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.refCalls[ref]
}

// TestComicDownloadResumeAfterFailure 验证断点续传：失败后保留已下载页与目录清单，
// 重新发起/继续任务时跳过已完成页与已完成的话，不重复请求源站。
func TestComicDownloadResumeAfterFailure(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}
	enableAdultSourcesForTest(t)

	root := t.TempDir()
	lib := &model.Library{
		Name: "续传测试", Type: "comic", Layout: "standard",
		RootPath: root, Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(lib); err != nil {
		t.Fatal(err)
	}
	provider := &fakeComicProvider{
		source: comicsource.SourceJM,
		book: comicsource.Book{
			ID: "resume-1", Title: "续传 书名", Author: "作者R", Type: "comic", SourceID: comicsource.SourceJM,
		},
		chapters: []comicsource.ManifestItem{
			{Ref: "page-1", Volume: "第 1 话"},
			{Ref: "page-2", Volume: "第 1 话"},
			{Ref: "page-3", Volume: "第 2 话"},
		},
		failByRef: map[string]int{"page-2": comicDownloadPageAttempts},
	}
	withFakeComicProvider(t, provider)

	job, err := StartComicDownload(comicsource.SourceJM, "resume-1", lib.ID)
	if err != nil {
		t.Fatalf("StartComicDownload: %v", err)
	}
	failed := waitComicDownloadJob(t, job.ID)
	if failed.Status != store.ComicDownloadStatusFailed {
		t.Fatalf("expected failed job, got %s (%s)", failed.Status, failed.Message)
	}
	if !strings.Contains(failed.Message, "继续下载") || !strings.Contains(failed.Message, "保留") {
		t.Fatalf("failure message should mention resume: %q", failed.Message)
	}
	if failed.StagingPath == "" {
		t.Fatalf("failed job should keep stagingPath")
	}
	if _, err := os.Stat(failed.StagingPath); err != nil {
		t.Fatalf("staging dir should be kept: %v", err)
	}
	pageOne := filepath.Join(failed.StagingPath, "pages", "ch001", "0001.png")
	if _, err := os.Stat(pageOne); err != nil {
		t.Fatalf("first downloaded page should be kept: %v", err)
	}
	if got := provider.refCallCount("page-1"); got != 1 {
		t.Fatalf("page-1 should be fetched once before failure, got %d", got)
	}
	if got := provider.refCallCount("page-2"); got != comicDownloadPageAttempts {
		t.Fatalf("page-2 should fail %d attempts, got %d", comicDownloadPageAttempts, got)
	}
	if got := provider.refCallCount("page-3"); got != 0 {
		t.Fatalf("page-3 should not be fetched after chapter failure, got %d", got)
	}

	// 再次点击「下载到书库」应复用同一任务与暂存目录从断点继续。
	resumed, err := StartComicDownload(comicsource.SourceJM, "resume-1", lib.ID)
	if err != nil {
		t.Fatalf("resume StartComicDownload: %v", err)
	}
	if resumed.ID != failed.ID {
		t.Fatalf("expected reuse of failed job %s, got new %s", failed.ID, resumed.ID)
	}
	finished := waitComicDownloadJob(t, resumed.ID)
	if finished.Status != store.ComicDownloadStatusDone {
		t.Fatalf("resumed job status = %s, message = %s", finished.Status, finished.Message)
	}
	if got := provider.refCallCount("page-1"); got != 1 {
		t.Fatalf("page-1 should not be re-fetched on resume, got %d", got)
	}
	if got := provider.refCallCount("page-2"); got != comicDownloadPageAttempts+1 {
		t.Fatalf("page-2 should be retried once after resume, got %d", got)
	}
	if got := provider.refCallCount("page-3"); got != 1 {
		t.Fatalf("page-3 should be fetched once, got %d", got)
	}
	if provider.manifestCalls != 1 {
		t.Fatalf("manifest should be cached in staging, got %d calls", provider.manifestCalls)
	}
	if finished.StagingPath != "" {
		t.Fatalf("done job should clear stagingPath, got %q", finished.StagingPath)
	}
	if _, err := os.Stat(failed.StagingPath); !os.IsNotExist(err) {
		t.Fatalf("staging dir should be removed after success, stat err=%v", err)
	}
	assertCBZ(t, filepath.Join(root, "[作者R] 续传 书名", "第01话.cbz"), "续传 书名 第01话", "作者R", 2)
	assertCBZ(t, filepath.Join(root, "[作者R] 续传 书名", "第02话.cbz"), "续传 书名 第02话", "作者R", 1)

	// 删除任务：记录删除，但已写入书库的文件不受影响。
	if err := DeleteComicDownloadJob(finished.ID); err != nil {
		t.Fatalf("DeleteComicDownloadJob: %v", err)
	}
	if jobRow, _ := store.GetComicDownloadJob(finished.ID); jobRow != nil {
		t.Fatalf("job row should be deleted")
	}
	if _, err := os.Stat(filepath.Join(root, "[作者R] 续传 书名", "第01话.cbz")); err != nil {
		t.Fatalf("library file should remain after deleting job: %v", err)
	}
}

// TestComicDownloadDeleteFailedJobCleansStaging 验证删除失败任务会同时清理暂存目录。
func TestComicDownloadDeleteFailedJobCleansStaging(t *testing.T) {
	setupTestDB(t)
	if err := store.RunMigrations(); err != nil {
		t.Fatal(err)
	}
	enableAdultSourcesForTest(t)

	root := t.TempDir()
	lib := &model.Library{
		Name: "删除任务测试", Type: "comic", Layout: "standard",
		RootPath: root, Enabled: true, DefaultAccess: "private",
	}
	if err := store.CreateLibrary(lib); err != nil {
		t.Fatal(err)
	}
	provider := &fakeComicProvider{
		source: comicsource.SourceBika,
		book: comicsource.Book{
			ID: "del-1", Title: "删除 书名", Author: "作者D", Type: "comic", SourceID: comicsource.SourceBika,
		},
		chapters:  []comicsource.ManifestItem{{Ref: "page-1", Volume: "第 1 话"}},
		failByRef: map[string]int{"page-1": comicDownloadPageAttempts},
	}
	withFakeComicProvider(t, provider)

	job, err := StartComicDownload(comicsource.SourceBika, "del-1", lib.ID)
	if err != nil {
		t.Fatalf("StartComicDownload: %v", err)
	}
	failed := waitComicDownloadJob(t, job.ID)
	if failed.Status != store.ComicDownloadStatusFailed || failed.StagingPath == "" {
		t.Fatalf("expected failed job with staging, got status=%s staging=%q msg=%s", failed.Status, failed.StagingPath, failed.Message)
	}
	staging := failed.StagingPath
	if err := DeleteComicDownloadJob(failed.ID); err != nil {
		t.Fatalf("DeleteComicDownloadJob: %v", err)
	}
	if row, _ := store.GetComicDownloadJob(failed.ID); row != nil {
		t.Fatalf("failed job row should be deleted")
	}
	if _, err := os.Stat(staging); !os.IsNotExist(err) {
		t.Fatalf("staging dir should be removed when deleting job, stat err=%v", err)
	}
	if entries, _ := os.ReadDir(root); len(entries) != 0 {
		t.Fatalf("library root should stay empty, got %d entries", len(entries))
	}
}
