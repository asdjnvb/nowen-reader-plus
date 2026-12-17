package service

import (
	zip "archive/zip"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"

	nowenarchive "github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/comicsource"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ============================================================
// 内置漫画源 → 本地书库下载（哔咔 / 禁漫）
//
// 与「在线书源」（Legado 在线阅读）完全独立：
//   - 只负责把整本漫画（按话拆分为多个 CBZ）下载到指定漫画书库；
//   - 搜索走 /api/comic-sources/search，不混入书源搜索；
//   - 代理复用刮削代理（netproxy.ScopeMetadata）；
//   - 产物命名 `[作者] 书名.cbz`（单话）或 `[作者] 书名/第NN话.cbz`（多话，形成系列）。
// ============================================================

const (
	comicDownloadSingle = "single"
	comicDownloadSeries = "series"

	comicDownloadPageConcurrency = 3
	comicDownloadPageAttempts    = 3
	comicDownloadMaxAuthorRunes  = 40
	comicDownloadMaxTitleRunes   = 80
)

type comicDownloadChapter struct {
	Index int
	Title string
	Items []comicsource.ManifestItem
}

type comicDownloadRunner struct {
	cancel context.CancelFunc
	mu     sync.Mutex
	job    store.ComicDownloadJob

	lastPersist time.Time
}

var comicDownloads = struct {
	sync.Mutex
	runners map[string]*comicDownloadRunner
}{runners: make(map[string]*comicDownloadRunner)}

// 同一时间只跑一个下载任务：源站响应慢且易抖，并发抓取只会让全部任务一起超时。
var comicDownloadSerialize = make(chan struct{}, 1)

var comicDownloadRecoverOnce sync.Once

// RecoverComicDownloadJobs 在服务启动后把上次进程遗留的进行中任务标记失败。
func RecoverComicDownloadJobs() {
	comicDownloadRecoverOnce.Do(func() {
		if err := store.MarkInterruptedComicDownloadJobs(); err != nil {
			// 数据库可能尚未初始化完成；忽略即可，下次启动再试。
			return
		}
	})
}

// comicSourceFactory 可在测试中替换为假实现（默认真实漫画源）。
var comicSourceFactory = comicsource.New

// normalizeComicSource 校验漫画源标识。
func normalizeComicSource(source string) (string, error) {
	src, ok := comicsource.NormalizeSource(source)
	if !ok {
		return "", fmt.Errorf("不支持的漫画源：%s（支持 bika / jm）", strings.TrimSpace(source))
	}
	return src, nil
}

// SearchComicSource 搜索内置漫画源（bika / jm / all）。与书源搜索完全分离。
func SearchComicSource(ctx context.Context, source, query string, page int) ([]comicsource.Book, map[string]string, error) {
	if !config.IsAdultSourcesEnabled() {
		return nil, nil, errors.New("成人向数据源未开启：请先在 设置 → 元数据与翻译 打开「启用成人向刮削源」")
	}
	keyword := strings.TrimSpace(query)
	if keyword == "" {
		return nil, nil, errors.New("请输入搜索关键词")
	}
	if page <= 0 {
		page = 1
	}
	source = strings.ToLower(strings.TrimSpace(source))
	if source == "" || source == "all" {
		sources := comicsource.All()
		var wg sync.WaitGroup
		var mu sync.Mutex
		results := make([]comicsource.Book, 0, 32)
		errs := make(map[string]string)
		for _, src := range sources {
			wg.Add(1)
			go func(name string) {
				defer wg.Done()
				provider, err := comicSourceFactory(name)
				if err != nil {
					mu.Lock()
					errs[name] = err.Error()
					mu.Unlock()
					return
				}
				books, err := provider.Search(ctx, keyword, page)
				mu.Lock()
				defer mu.Unlock()
				if err != nil {
					errs[name] = friendlyComicSourceError(err)
					return
				}
				results = append(results, books...)
			}(src)
		}
		wg.Wait()
		if len(results) == 0 && len(errs) == 2 {
			return nil, errs, errors.New("所有漫画源搜索失败")
		}
		return results, errs, nil
	}
	provider, err := comicSourceFactory(source)
	if err != nil {
		return nil, nil, err
	}
	books, err := provider.Search(ctx, keyword, page)
	if err != nil {
		return nil, nil, errors.New(friendlyComicSourceError(err))
	}
	return books, nil, nil
}

// DetailComicSource 获取单个漫画的详情/元数据。
func DetailComicSource(ctx context.Context, source, id string) (*comicsource.Book, error) {
	if !config.IsAdultSourcesEnabled() {
		return nil, errors.New("成人向数据源未开启：请先在 设置 → 元数据与翻译 打开「启用成人向刮削源」")
	}
	src, err := normalizeComicSource(source)
	if err != nil {
		return nil, err
	}
	provider, err := comicSourceFactory(src)
	if err != nil {
		return nil, err
	}
	book, err := provider.Detail(ctx, strings.TrimSpace(id))
	if err != nil {
		return nil, errors.New(friendlyComicSourceError(err))
	}
	return book, nil
}

// FetchComicSourceImage 代取封面/页图（经代理与主机白名单校验）。
func FetchComicSourceImage(ctx context.Context, source, rawURL string) ([]byte, string, error) {
	src, err := normalizeComicSource(source)
	if err != nil {
		return nil, "", err
	}
	provider, err := comicSourceFactory(src)
	if err != nil {
		return nil, "", err
	}
	return provider.Image(ctx, rawURL, "")
}

// EncodeComicImageRef 把 (source, rawURL) 打包成前端可携带的不透明封面引用。
func EncodeComicImageRef(source, rawURL string) string {
	if strings.TrimSpace(rawURL) == "" {
		return ""
	}
	payload, _ := json.Marshal([2]string{source, rawURL})
	return base64.RawURLEncoding.EncodeToString(payload)
}

// DecodeComicImageRef 解出不透明封面引用。
func DecodeComicImageRef(ref string) (source, rawURL string, err error) {
	raw, err := base64.RawURLEncoding.DecodeString(strings.TrimSpace(ref))
	if err != nil {
		return "", "", errors.New("无效的图片引用")
	}
	var pair [2]string
	if err := json.Unmarshal(raw, &pair); err != nil || pair[0] == "" || pair[1] == "" {
		return "", "", errors.New("无效的图片引用")
	}
	return pair[0], pair[1], nil
}

// friendlyComicSourceError 把常见的网络/配置错误转成用户能理解的中文提示。
func friendlyComicSourceError(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	lower := strings.ToLower(msg)
	switch {
	case strings.Contains(msg, "未配置账号密码"):
		return "哔咔尚未配置账号：请到 设置 → 元数据与翻译 → 哔咔 填写账号密码"
	case strings.Contains(msg, "登录被拒绝"):
		return "哔咔账号或密码错误，请到 设置 → 元数据与翻译 → 哔咔 检查"
	case strings.Contains(lower, "context deadline exceeded"), strings.Contains(lower, "client.timeout"):
		return "源站响应超时，请稍后重试（如使用代理请确认代理可用）"
	case strings.Contains(lower, "no such host"), strings.Contains(lower, "connection refused"),
		strings.Contains(lower, "network is unreachable"):
		return "源站连接失败，请检查网络或代理配置"
	default:
		return msg
	}
}

// StartComicDownload 校验书库与参数后启动后台下载任务。
func StartComicDownload(source, comicID, libraryID string) (store.ComicDownloadJob, error) {
	if !config.IsAdultSourcesEnabled() {
		return store.ComicDownloadJob{}, errors.New("成人向数据源未开启：请先在 设置 → 元数据与翻译 打开「启用成人向刮削源」")
	}
	src, err := normalizeComicSource(source)
	if err != nil {
		return store.ComicDownloadJob{}, err
	}
	comicID = strings.TrimSpace(comicID)
	if comicID == "" {
		return store.ComicDownloadJob{}, errors.New("缺少漫画 ID")
	}
	libraryID = strings.TrimSpace(libraryID)
	if libraryID == "" {
		return store.ComicDownloadJob{}, errors.New("请选择目标书库")
	}
	lib, err := store.GetLibraryByID(libraryID)
	if err != nil {
		return store.ComicDownloadJob{}, fmt.Errorf("读取书库失败：%w", err)
	}
	if lib == nil {
		return store.ComicDownloadJob{}, errors.New("书库不存在")
	}
	if !strings.EqualFold(strings.TrimSpace(lib.Type), "comic") {
		return store.ComicDownloadJob{}, errors.New("只能下载到漫画类型书库（多话作品会按文件夹形成系列）")
	}
	if store.NormalizeLibraryLayout(lib.Layout) == "calibre" {
		return store.ComicDownloadJob{}, errors.New("Calibre 布局书库不支持下载写入，请选择标准布局书库")
	}
	if store.IsLibraryLocked(lib.ID) {
		return store.ComicDownloadJob{}, errors.New("书库已锁定，无法写入新文件")
	}
	roots := libraryRootPaths(*lib)
	if len(roots) == 0 {
		return store.ComicDownloadJob{}, errors.New("书库没有配置根目录")
	}
	if info, statErr := os.Stat(roots[0]); statErr != nil || !info.IsDir() {
		return store.ComicDownloadJob{}, fmt.Errorf("书库目录不可访问：%s", roots[0])
	}

	// 同一作品已有进行中的任务时直接返回该任务（幂等），避免重复排队。
	comicDownloads.Lock()
	for _, runner := range comicDownloads.runners {
		runner.mu.Lock()
		same := runner.job.Source == src && runner.job.ComicID == comicID &&
			(runner.job.Status == store.ComicDownloadStatusQueued || runner.job.Status == store.ComicDownloadStatusRunning)
		jobCopy := runner.job
		runner.mu.Unlock()
		if same {
			comicDownloads.Unlock()
			return jobCopy, nil
		}
	}
	comicDownloads.Unlock()
	if existing, _ := store.FindActiveComicDownloadJob(src, comicID); existing != nil {
		return *existing, nil
	}

	now := time.Now().Format(time.RFC3339)
	job := store.ComicDownloadJob{
		ID:        newComicDownloadJobID(),
		Source:    src,
		ComicID:   comicID,
		LibraryID: lib.ID,
		Status:    store.ComicDownloadStatusQueued,
		Stage:     store.ComicDownloadStageResolving,
		StartedAt: now,
		UpdatedAt: now,
	}
	if err := store.SaveComicDownloadJob(job); err != nil {
		return store.ComicDownloadJob{}, fmt.Errorf("创建下载任务失败：%w", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	runner := &comicDownloadRunner{cancel: cancel, job: job}
	comicDownloads.Lock()
	comicDownloads.runners[job.ID] = runner
	comicDownloads.Unlock()

	go runComicDownload(ctx, cancel, runner, *lib, src, comicID)
	return job, nil
}

func newComicDownloadJobID() string {
	buf := make([]byte, 6)
	if _, err := rand.Read(buf); err != nil {
		return fmt.Sprintf("cdl_%d", time.Now().UnixNano())
	}
	return "cdl_" + hex.EncodeToString(buf)
}

// ComicDownloadJobStatus 返回任务进度，优先内存实时快照。
func ComicDownloadJobStatus(id string) *store.ComicDownloadJob {
	comicDownloads.Lock()
	runner := comicDownloads.runners[id]
	comicDownloads.Unlock()
	if runner != nil {
		runner.mu.Lock()
		job := runner.job
		runner.mu.Unlock()
		return &job
	}
	job, _ := store.GetComicDownloadJob(id)
	return job
}

// ListComicDownloadJobStatuses 列出任务：先用库里记录，再用内存快照覆盖进行中的实时进度。
func ListComicDownloadJobStatuses(limit int) ([]store.ComicDownloadJob, error) {
	jobs, err := store.ListComicDownloadJobs(limit)
	if err != nil {
		return nil, err
	}
	comicDownloads.Lock()
	for i := range jobs {
		if runner := comicDownloads.runners[jobs[i].ID]; runner != nil {
			runner.mu.Lock()
			jobs[i] = runner.job
			runner.mu.Unlock()
		}
	}
	comicDownloads.Unlock()
	return jobs, nil
}

// CancelComicDownload 取消排队/运行中的下载任务。
func CancelComicDownload(id string) bool {
	comicDownloads.Lock()
	runner := comicDownloads.runners[id]
	comicDownloads.Unlock()
	if runner == nil {
		return false
	}
	runner.cancel()
	return true
}

func (r *comicDownloadRunner) snapshot() store.ComicDownloadJob {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.job
}

func (r *comicDownloadRunner) update(persist bool, mutate func(job *store.ComicDownloadJob)) store.ComicDownloadJob {
	r.mu.Lock()
	mutate(&r.job)
	now := time.Now()
	r.job.UpdatedAt = now.Format(time.RFC3339)
	job := r.job
	if persist {
		r.lastPersist = now
	}
	r.mu.Unlock()
	if persist {
		_ = store.SaveComicDownloadJob(job)
	}
	return job
}

// setPageProgress 逐页更新进度；高频调用 throttle 落库（>=700ms 才写一次）。
func (r *comicDownloadRunner) setPageProgress(done, failed int) {
	r.mu.Lock()
	r.job.DonePages = done
	r.job.FailedPages = failed
	r.job.UpdatedAt = time.Now().Format(time.RFC3339)
	shouldPersist := time.Since(r.lastPersist) >= 700*time.Millisecond
	var snapshot store.ComicDownloadJob
	if shouldPersist {
		r.lastPersist = time.Now()
		snapshot = r.job
	}
	r.mu.Unlock()
	if shouldPersist {
		_ = store.SaveComicDownloadJob(snapshot)
	}
}

func (r *comicDownloadRunner) finish(status, stage, message string) {
	now := time.Now().Format(time.RFC3339)
	job := r.update(true, func(job *store.ComicDownloadJob) {
		job.Status = status
		job.Stage = stage
		job.Message = message
		job.FinishedAt = now
	})
	comicDownloads.Lock()
	if comicDownloads.runners[job.ID] == r {
		delete(comicDownloads.runners, job.ID)
	}
	comicDownloads.Unlock()
}

// finishIfCancelled 在任务被取消时收尾；返回是否已收尾。
func (r *comicDownloadRunner) finishIfCancelled(ctx context.Context) bool {
	if ctx.Err() == nil {
		return false
	}
	r.finish(store.ComicDownloadStatusCancelled, store.ComicDownloadStageFinished, "已取消")
	return true
}

func (r *comicDownloadRunner) fail(ctx context.Context, stage, message string) {
	if r.finishIfCancelled(ctx) {
		return
	}
	r.finish(store.ComicDownloadStatusFailed, stage, message)
}

// runComicDownload 是后台任务主体：解析元数据 → 拉页清单 → 下载 → 打包 → 原子落盘 → 扫描入库 → 元数据落库。
func runComicDownload(ctx context.Context, cancel context.CancelFunc, runner *comicDownloadRunner, lib model.Library, source, comicID string) {
	defer cancel()

	// 串行执行：等前一个任务结束（或本任务被取消）。
	select {
	case comicDownloadSerialize <- struct{}{}:
		defer func() { <-comicDownloadSerialize }()
	case <-ctx.Done():
		runner.finish(store.ComicDownloadStatusCancelled, store.ComicDownloadStageFinished, "已取消")
		return
	}

	if runner.finishIfCancelled(ctx) {
		return
	}
	runner.update(true, func(job *store.ComicDownloadJob) {
		job.Status = store.ComicDownloadStatusRunning
		job.Stage = store.ComicDownloadStageResolving
		job.Message = "正在读取作品详情…"
	})

	provider, err := comicSourceFactory(source)
	if err != nil {
		runner.fail(ctx, store.ComicDownloadStageResolving, err.Error())
		return
	}
	book, err := provider.Detail(ctx, comicID)
	if err != nil {
		runner.fail(ctx, store.ComicDownloadStageResolving, "读取作品详情失败："+friendlyComicSourceError(err))
		return
	}

	authorRaw := strings.TrimSpace(book.Author)
	titleRaw := strings.TrimSpace(book.Title)
	if titleRaw == "" {
		titleRaw = "未命名作品"
	}
	displayAuthor := authorRaw
	if displayAuthor == "" {
		displayAuthor = "未知作者"
	}
	safeAuthor := truncateRunes(sanitizeComicNamePart(authorRaw), comicDownloadMaxAuthorRunes)
	if safeAuthor == "" {
		safeAuthor = "未知作者"
	}
	safeTitle := truncateRunes(sanitizeComicNamePart(titleRaw), comicDownloadMaxTitleRunes)
	if safeTitle == "" {
		safeTitle = "未命名作品"
	}
	baseName := fmt.Sprintf("[%s] %s", safeAuthor, safeTitle)

	root := libraryRootPaths(lib)[0]
	singleTarget := filepath.Join(root, baseName+".cbz")
	seriesTarget := filepath.Join(root, baseName)

	runner.update(true, func(job *store.ComicDownloadJob) {
		job.Title = titleRaw
		job.Author = authorRaw
	})

	// 提前判断同名目标：已存在则跳过，不再浪费几十秒拉目录。
	if _, statErr := os.Stat(singleTarget); statErr == nil {
		runner.update(true, func(job *store.ComicDownloadJob) {
			job.TargetPath = filepath.ToSlash(baseName + ".cbz")
			job.Mode = comicDownloadSingle
		})
		runner.finish(store.ComicDownloadStatusSkipped, store.ComicDownloadStageFinished, "目标已存在，已跳过")
		return
	}
	if _, statErr := os.Stat(seriesTarget); statErr == nil {
		runner.update(true, func(job *store.ComicDownloadJob) {
			job.TargetPath = baseName
			job.Mode = comicDownloadSeries
		})
		runner.finish(store.ComicDownloadStatusSkipped, store.ComicDownloadStageFinished, "目标已存在，已跳过")
		return
	}

	// 拉取页清单（可能要几十秒）。
	manifest, err := provider.Manifest(ctx, comicID)
	if err != nil {
		runner.fail(ctx, store.ComicDownloadStageResolving, "读取目录失败："+friendlyComicSourceError(err))
		return
	}
	chapters := groupManifestChapters(manifest)
	if len(chapters) == 0 {
		runner.fail(ctx, store.ComicDownloadStageResolving, "该作品没有可下载的页")
		return
	}
	totalPages := 0
	for _, ch := range chapters {
		totalPages += len(ch.Items)
	}
	mode := comicDownloadSingle
	if len(chapters) > 1 {
		mode = comicDownloadSeries
	}
	targetRel := baseName + ".cbz"
	if mode == comicDownloadSeries {
		targetRel = baseName
	}
	runner.update(true, func(job *store.ComicDownloadJob) {
		job.Mode = mode
		job.TargetPath = filepath.ToSlash(targetRel)
		job.TotalChapters = len(chapters)
		job.TotalPages = totalPages
		job.Stage = store.ComicDownloadStageDownloading
		job.Message = fmt.Sprintf("开始下载，共 %d 话 / %d 页", len(chapters), totalPages)
	})

	// staging 目录放在书库根目录的同级（同在书库卷上，最终 rename 是原子的；
	// 且不在书库内，不会被文件监听/扫描扫到半成品）。
	staging, err := makeComicDownloadStaging(root)
	if err != nil {
		runner.fail(ctx, store.ComicDownloadStageDownloading, "创建临时目录失败："+err.Error())
		return
	}
	defer os.RemoveAll(staging)
	outDir := filepath.Join(staging, "out")
	if err := os.MkdirAll(outDir, 0o755); err != nil {
		runner.fail(ctx, store.ComicDownloadStageDownloading, "创建临时目录失败："+err.Error())
		return
	}

	width := chapterNumberWidth(len(chapters))
	genre := joinBookGenres(book)
	chapterFiles := make([]string, len(chapters)) // 相对 target 目录/根的文件名
	donePages := 0
	for i, ch := range chapters {
		if runner.finishIfCancelled(ctx) {
			return
		}
		runner.update(true, func(job *store.ComicDownloadJob) {
			job.Stage = store.ComicDownloadStageDownloading
			job.Message = fmt.Sprintf("正在下载 第 %d/%d 话（%d 页）", i+1, len(chapters), len(ch.Items))
		})
		pageDir := filepath.Join(staging, "pages", fmt.Sprintf("ch%03d", i+1))
		if err := os.MkdirAll(pageDir, 0o755); err != nil {
			runner.fail(ctx, store.ComicDownloadStageDownloading, err.Error())
			return
		}
		var chDone int64
		err := downloadChapterPages(ctx, provider, ch, pageDir, func(failed int64) {
			runner.setPageProgress(donePages+int(atomic.LoadInt64(&chDone)), int(failed))
		}, &chDone)
		if err != nil {
			if runner.finishIfCancelled(ctx) {
				return
			}
			runner.fail(ctx, store.ComicDownloadStageDownloading,
				fmt.Sprintf("第 %d 话下载失败：%s", i+1, friendlyComicSourceError(err)))
			return
		}
		donePages += len(ch.Items)
		runner.update(true, func(job *store.ComicDownloadJob) {
			job.DoneChapters = i + 1
			job.DonePages = donePages
		})
		if runner.finishIfCancelled(ctx) {
			return
		}

		runner.update(true, func(job *store.ComicDownloadJob) {
			job.Stage = store.ComicDownloadStagePacking
			job.Message = fmt.Sprintf("正在打包 第 %d/%d 话", i+1, len(chapters))
		})
		chapterFileName := fmt.Sprintf("第%0*d话.cbz", width, i+1)
		chapterTitle := titleRaw
		if mode == comicDownloadSeries {
			chapterTitle = fmt.Sprintf("%s 第%0*d话", titleRaw, width, i+1)
		}
		chapterFiles[i] = chapterFileName
		outPath := filepath.Join(outDir, chapterFileName)
		meta := nowenarchive.ComicInfoWrite{
			Title:       chapterTitle,
			Writer:      authorRaw,
			Publisher:   strings.TrimSpace(book.ChineseTeam),
			Summary:     strings.TrimSpace(book.Description),
			LanguageISO: "zh",
			Genre:       genre,
			PageCount:   len(ch.Items),
		}
		if err := buildChapterCBZ(outPath, pageDir, meta); err != nil {
			runner.fail(ctx, store.ComicDownloadStagePacking, "打包失败："+err.Error())
			return
		}
		_ = os.RemoveAll(pageDir)
	}

	// 写盘：最终目标如果在这期间已经被别人写好，按「跳过」处理。
	if runner.finishIfCancelled(ctx) {
		return
	}
	runner.update(true, func(job *store.ComicDownloadJob) {
		job.Stage = store.ComicDownloadStageWriting
		job.Message = "正在写入书库…"
	})
	if _, statErr := os.Stat(filepath.Join(root, targetRel)); statErr == nil {
		runner.finish(store.ComicDownloadStatusSkipped, store.ComicDownloadStageFinished, "目标已存在，已跳过")
		return
	}
	var moveErr error
	if mode == comicDownloadSeries {
		moveErr = moveDirIntoPlace(outDir, seriesTarget)
	} else {
		moveErr = moveFileIntoPlace(filepath.Join(outDir, chapterFiles[0]), singleTarget)
	}
	if moveErr != nil {
		runner.fail(ctx, store.ComicDownloadStageWriting, "写入书库失败："+moveErr.Error())
		return
	}
	if runner.finishIfCancelled(ctx) {
		return
	}

	// 扫描入库。
	runner.update(true, func(job *store.ComicDownloadJob) {
		job.Stage = store.ComicDownloadStageScanning
		job.Message = "正在扫描入库…"
	})
	if _, _, syncErr := syncLibraryAfterComicDownload(lib.ID); syncErr != nil {
		runner.fail(ctx, store.ComicDownloadStageScanning, "文件已写入，但入库扫描失败："+syncErr.Error())
		return
	}
	// 多话作品的文件夹需要立即重算系列投影，否则要等下一次后台扫描才会折叠成系列。
	seriesErr := RebuildComicSeriesForLibrary(lib.ID)

	// 找到刚入库的作品并显式补元数据/标签（站点可关闭「自动读取本地元数据」，不能只靠 ComicInfo.xml）。
	mutation := downloadMetadataMutation{
		Source:      source,
		Author:      authorRaw,
		Publisher:   strings.TrimSpace(book.ChineseTeam),
		Description: strings.TrimSpace(book.Description),
		Genre:       genre,
	}
	createdIDs := make([]string, 0, len(chapters))
	for i, chFileName := range chapterFiles {
		rel := filepath.ToSlash(chFileName)
		comicTitle := titleRaw
		if mode == comicDownloadSingle {
			rel = filepath.ToSlash(baseName + ".cbz")
		} else {
			rel = baseName + "/" + filepath.ToSlash(chFileName)
			comicTitle = fmt.Sprintf("%s 第%0*d话", titleRaw, width, i+1)
		}
		comicIDLocal := store.PathToID(lib.ID, rel)
		if comicIDLocal == "" {
			continue
		}
		applyComicDownloadMetadata(comicIDLocal, comicTitle, mutation)
		createdIDs = append(createdIDs, comicIDLocal)
	}
	_ = chapterFiles
	message := fmt.Sprintf("已下载 %d 话 / %d 页", len(chapters), totalPages)
	if mode == comicDownloadSingle {
		message = fmt.Sprintf("已下载 %d 页", totalPages)
	}
	if len(createdIDs) == 0 {
		message += "（文件已写入，等待扫描识别）"
	}
	if seriesErr != nil {
		message += "（系列识别稍后由后台扫描补全）"
	}
	runner.update(true, func(job *store.ComicDownloadJob) {
		job.NewComicID = strings.Join(createdIDs, ",")
		job.DonePages = totalPages
		job.DoneChapters = len(chapters)
	})
	runner.finish(store.ComicDownloadStatusDone, store.ComicDownloadStageFinished, message)
}

// ============================================================
// 命名 / 元数据 / 文件操作辅助
// ============================================================

// sanitizeComicNamePart 清理文件名片段：去除 Windows 非法字符、控制字符，折叠空白。
func sanitizeComicNamePart(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(trimmed))
	for _, r := range trimmed {
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			b.WriteRune('_')
		case '\r', '\n', '\t':
			b.WriteRune(' ')
		default:
			if r < 0x20 || r == 0x7f {
				continue
			}
			b.WriteRune(r)
		}
	}
	cleaned := strings.Join(strings.Fields(b.String()), " ")
	return strings.Trim(cleaned, " .")
}

func truncateRunes(s string, max int) string {
	if max <= 0 || utf8.RuneCountInString(s) <= max {
		return s
	}
	runes := []rune(s)
	return strings.TrimRight(string(runes[:max]), " .")
}

func chapterNumberWidth(total int) int {
	width := 2
	for n := total; n >= 100; n /= 10 {
		width++
	}
	return width
}

// groupManifestChapters 把逐页清单按 Volume（话标题）切成章节，保持阅读顺序。
func groupManifestChapters(manifest *comicsource.Manifest) []comicDownloadChapter {
	if manifest == nil {
		return nil
	}
	chapters := make([]comicDownloadChapter, 0, 8)
	lastVolume := ""
	for _, item := range manifest.Items {
		if strings.TrimSpace(item.Ref) == "" {
			continue
		}
		volume := strings.TrimSpace(item.Volume)
		if len(chapters) == 0 || volume != lastVolume {
			chapters = append(chapters, comicDownloadChapter{
				Index: len(chapters),
				Title: volume,
			})
			lastVolume = volume
		}
		chapters[len(chapters)-1].Items = append(chapters[len(chapters)-1].Items, item)
	}
	return chapters
}

// joinBookGenres 合并分类与标签（去重）作为 ComicInfo Genre / 类型标签来源。
func joinBookGenres(book *comicsource.Book) string {
	seen := make(map[string]bool)
	parts := make([]string, 0, len(book.Categories)+len(book.Tags))
	add := func(values []string) {
		for _, value := range values {
			v := strings.TrimSpace(value)
			if v == "" || seen[v] {
				continue
			}
			seen[v] = true
			parts = append(parts, v)
		}
	}
	add(book.Categories)
	add(book.Tags)
	return strings.Join(parts, ", ")
}

type downloadMetadataMutation struct {
	Source      string
	Author      string
	Publisher   string
	Description string
	Genre       string
}

// applyComicDownloadMetadata 显式写入作者/简介/类型标签/元数据来源。
func applyComicDownloadMetadata(comicID, title string, m downloadMetadataMutation) {
	if comicID == "" {
		return
	}
	meta := &ComicMetadata{
		Title:       title,
		Author:      m.Author,
		Publisher:   m.Publisher,
		Description: m.Description,
		Language:    "zh",
		Genre:       m.Genre,
		Source:      m.Source + "_download",
	}
	applyEmbeddedMetadataToComic(comicID, meta)
}

// makeComicDownloadStaging 在书库根目录同级创建 staging 目录（同卷，便于原子 rename）。
func makeComicDownloadStaging(root string) (string, error) {
	cleanRoot := filepath.Clean(root)
	parent := filepath.Dir(cleanRoot)
	if parent != "" && parent != cleanRoot {
		if dir, err := os.MkdirTemp(parent, ".nowen-comic-dl-*"); err == nil {
			return dir, nil
		}
	}
	return os.MkdirTemp("", "nowen-comic-dl-*")
}

// syncLibraryAfterComicDownload 触发书库增量扫描；后台扫描占用时短暂重试。
func syncLibraryAfterComicDownload(libraryID string) (int, int, error) {
	var lastErr error
	for attempt := 0; attempt < 15; attempt++ {
		added, removed, err := SyncLibraryByID(libraryID)
		if err == nil {
			return added, removed, nil
		}
		lastErr = err
		if !strings.Contains(err.Error(), "already running") {
			break
		}
		time.Sleep(time.Second)
	}
	if lastErr == nil {
		lastErr = errors.New("未知错误")
	}
	return 0, 0, lastErr
}

// imageExtFromBytes 依据内容判断图片扩展名，保证 CBZ 内条目后缀正确。
func imageExtFromBytes(data []byte, mediaType string) string {
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return ".jpg"
	}
	if len(data) >= 8 && bytes.Equal(data[:8], []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'}) {
		return ".png"
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return ".webp"
	}
	if len(data) >= 6 && (string(data[:6]) == "GIF87a" || string(data[:6]) == "GIF89a") {
		return ".gif"
	}
	if len(data) > 0 {
		if detected := http.DetectContentType(data); strings.HasPrefix(detected, "image/") {
			switch detected {
			case "image/jpeg":
				return ".jpg"
			case "image/png":
				return ".png"
			case "image/webp":
				return ".webp"
			case "image/gif":
				return ".gif"
			}
		}
	}
	mt := strings.ToLower(strings.TrimSpace(mediaType))
	if i := strings.Index(mt, ";"); i >= 0 {
		mt = strings.TrimSpace(mt[:i])
	}
	switch mt {
	case "image/png":
		return ".png"
	case "image/webp":
		return ".webp"
	case "image/gif":
		return ".gif"
	}
	return ".jpg"
}

// downloadChapterPages 并发下载一话的所有页到 pageDir，逐页重试 N 次。
func downloadChapterPages(
	ctx context.Context,
	provider comicsource.Provider,
	chapter comicDownloadChapter,
	pageDir string,
	onProgress func(failed int64),
	doneCounter *int64,
) error {
	chapterCtx, cancel := context.WithCancel(ctx)
	defer cancel()

	pageCount := len(chapter.Items)
	if pageCount == 0 {
		return errors.New("该话没有页")
	}
	jobs := make(chan int)
	var wg sync.WaitGroup
	var errMu sync.Mutex
	var firstErr error
	var failed int64
	setErr := func(err error) {
		errMu.Lock()
		if firstErr == nil {
			firstErr = err
		}
		errMu.Unlock()
		atomic.AddInt64(&failed, 1)
		cancel()
	}

	workers := comicDownloadPageConcurrency
	if workers > pageCount {
		workers = pageCount
	}
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for pageIndex := range jobs {
				if chapterCtx.Err() != nil {
					return
				}
				item := chapter.Items[pageIndex]
				var data []byte
				var mediaType string
				var lastErr error
				for attempt := 1; attempt <= comicDownloadPageAttempts; attempt++ {
					if chapterCtx.Err() != nil {
						return
					}
					data, mediaType, lastErr = provider.Image(chapterCtx, item.Ref, "")
					if lastErr == nil && len(data) > 0 {
						break
					}
					if lastErr == nil {
						lastErr = errors.New("图片内容为空")
					}
					if attempt < comicDownloadPageAttempts {
						select {
						case <-chapterCtx.Done():
							return
						case <-time.After(time.Duration(attempt) * time.Second):
						}
					}
				}
				if lastErr != nil || len(data) == 0 {
					setErr(fmt.Errorf("第 %d 页：%v", pageIndex+1, lastErr))
					return
				}
				ext := imageExtFromBytes(data, mediaType)
				name := fmt.Sprintf("%04d%s", pageIndex+1, ext)
				if err := os.WriteFile(filepath.Join(pageDir, name), data, 0o644); err != nil {
					setErr(fmt.Errorf("第 %d 页写入临时文件失败：%w", pageIndex+1, err))
					return
				}
				atomic.AddInt64(doneCounter, 1)
				if onProgress != nil {
					onProgress(atomic.LoadInt64(&failed))
				}
			}
		}()
	}
	for i := 0; i < pageCount; i++ {
		select {
		case <-chapterCtx.Done():
			close(jobs)
			wg.Wait()
			if firstErr != nil {
				return firstErr
			}
			return chapterCtx.Err()
		case jobs <- i:
		}
	}
	close(jobs)
	wg.Wait()
	if firstErr != nil {
		return firstErr
	}
	if chapterCtx.Err() != nil {
		return chapterCtx.Err()
	}
	return nil
}

// buildChapterCBZ 把一个图片目录 + ComicInfo.xml 打包为 CBZ；图片使用 Store 不再压缩。
func buildChapterCBZ(dst, pageDir string, meta nowenarchive.ComicInfoWrite) error {
	entries, err := os.ReadDir(pageDir)
	if err != nil {
		return err
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	if len(entries) == 0 {
		return errors.New("没有可打包的图片")
	}
	f, err := os.Create(dst)
	if err != nil {
		return err
	}
	ok := false
	defer func() {
		_ = f.Close()
		if !ok {
			_ = os.Remove(dst)
		}
	}()
	zw := zip.NewWriter(f)
	infoHeader := &zip.FileHeader{Name: "ComicInfo.xml", Method: zip.Deflate}
	infoHeader.Modified = time.Now()
	infoWriter, err := zw.CreateHeader(infoHeader)
	if err != nil {
		return err
	}
	if _, err := infoWriter.Write(nowenarchive.BuildComicInfoXML(meta)); err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		src, openErr := os.Open(filepath.Join(pageDir, entry.Name()))
		if openErr != nil {
			return openErr
		}
		header := &zip.FileHeader{Name: entry.Name(), Method: zip.Store}
		if stat, statErr := entry.Info(); statErr == nil {
			header.Modified = stat.ModTime()
		}
		w, createErr := zw.CreateHeader(header)
		if createErr != nil {
			src.Close()
			return createErr
		}
		if _, copyErr := io.Copy(w, src); copyErr != nil {
			src.Close()
			return copyErr
		}
		src.Close()
	}
	if err := zw.Close(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	ok = true
	return nil
}

// moveFileIntoPlace 原子移动单文件；跨卷时退化为复制 + 删除。
func moveFileIntoPlace(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".part"
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := out.Sync(); err != nil {
		out.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := out.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, dst); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	_ = os.Remove(src)
	return nil
}

// moveDirIntoPlace 原子移动目录；跨卷时退化为递归复制 + 删除。
func moveDirIntoPlace(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	if err := copyDirTree(src, dst); err != nil {
		_ = os.RemoveAll(dst)
		return err
	}
	_ = os.RemoveAll(src)
	return nil
}

func copyDirTree(src, dst string) error {
	return filepath.WalkDir(src, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, p)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		in, err := os.Open(p)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.Create(target)
		if err != nil {
			return err
		}
		if _, err := io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		return out.Close()
	})
}
