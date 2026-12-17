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
	f.mu.Unlock()
	if strings.Contains(rawURL, "fail") {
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
