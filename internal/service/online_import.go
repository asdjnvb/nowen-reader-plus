package service

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/source"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// 在线书 → 本地书库导入（一期：文字章节 → TXT / EPUB）。
//
// 设计要点：
//   - 章节正文优先取本地缓存（OnlineChapterCache），缺的才联网抓；
//     抓到的顺手写进缓存，重试或以后再导入同一本书都不必重复请求源站。
//   - 产物写进目标书库根目录，然后交给常规增量扫描入库——系列折叠、去重、
//     刮削、封面缩略图全部复用现有逻辑，状态与手动放文件完全一致。
//   - 任务进度落库（OnlineImportJob），前端轮询；同时在内存在存一份实时快照，
//     避免每章都写库。
//   - 图片章节（漫画源）一期明确拒绝，CBZ 合并留到后续。

const (
	OnlineImportFormatTXT  = "txt"
	OnlineImportFormatEPUB = "epub"
)

// OnlineImportOptions 是发起导入时的选项。
type OnlineImportOptions struct {
	LibraryID string
	Format    string
}

type onlineImportRunner struct {
	cancel context.CancelFunc
	mu     sync.Mutex
	job    store.OnlineImportJob
}

var onlineImports = struct {
	sync.Mutex
	runners map[string]*onlineImportRunner
}{runners: make(map[string]*onlineImportRunner)}

// NormalizeOnlineImportFormat 归一化目标格式，空值默认 TXT。
func NormalizeOnlineImportFormat(format string) (string, error) {
	switch strings.ToLower(strings.TrimSpace(format)) {
	case "", OnlineImportFormatTXT:
		return OnlineImportFormatTXT, nil
	case OnlineImportFormatEPUB:
		return OnlineImportFormatEPUB, nil
	}
	return "", fmt.Errorf("不支持的格式：%s", format)
}

// StartOnlineImport 校验目标书库后启动后台导入任务。
// 同一本书已有任务在跑时直接返回该任务的进度，不重复启动。
func StartOnlineImport(virtualID string, opts OnlineImportOptions, manager *source.Manager) (store.OnlineImportJob, error) {
	if _, _, ok := source.ParseVirtualID(virtualID); !ok {
		return store.OnlineImportJob{}, fmt.Errorf("无效的在线书籍 ID")
	}
	format, err := NormalizeOnlineImportFormat(opts.Format)
	if err != nil {
		return store.OnlineImportJob{}, err
	}
	lib, err := store.GetLibraryByID(strings.TrimSpace(opts.LibraryID))
	if err != nil {
		return store.OnlineImportJob{}, fmt.Errorf("读取书库失败：%w", err)
	}
	if lib == nil {
		return store.OnlineImportJob{}, fmt.Errorf("书库不存在")
	}
	if strings.EqualFold(strings.TrimSpace(lib.Type), "comic") {
		// 漫画书库只收归档图片，把文字书籍写进去会让书架分类乱掉。
		return store.OnlineImportJob{}, fmt.Errorf("漫画书库不支持导入文字书籍，请选择小说书库或综合书库")
	}
	if store.NormalizeLibraryLayout(lib.Layout) == "calibre" {
		// Calibre 布局只扫「作者/作品」两层目录，根目录的文件会被直接忽略，
		// 与其写进去装作成功，不如现在就拒绝。
		return store.OnlineImportJob{}, fmt.Errorf("Calibre 布局的书库暂不支持导入，请选择标准布局书库")
	}
	if store.IsLibraryLocked(lib.ID) {
		return store.OnlineImportJob{}, fmt.Errorf("书库已锁定，无法写入新文件")
	}
	roots := libraryRootPaths(*lib)
	if len(roots) == 0 {
		return store.OnlineImportJob{}, fmt.Errorf("书库没有配置根目录")
	}
	if info, statErr := os.Stat(roots[0]); statErr != nil || !info.IsDir() {
		return store.OnlineImportJob{}, fmt.Errorf("书库目录不可访问：%s", roots[0])
	}

	onlineImports.Lock()
	if existing := onlineImports.runners[virtualID]; existing != nil {
		existing.mu.Lock()
		job := existing.job
		existing.mu.Unlock()
		onlineImports.Unlock()
		return job, nil
	}

	job := store.OnlineImportJob{
		ComicID:   virtualID,
		Status:    "running",
		Stage:     store.OnlineImportStageFetching,
		Format:    format,
		LibraryID: lib.ID,
		StartedAt: time.Now().Format(time.RFC3339),
		UpdatedAt: time.Now().Format(time.RFC3339),
	}
	if meta, _ := store.LoadOnlineMeta(virtualID); meta != nil {
		job.Total = meta.ChapterCount
	}
	_ = store.SaveOnlineImportJob(job)

	ctx, cancel := context.WithCancel(context.Background())
	runner := &onlineImportRunner{cancel: cancel, job: job}
	onlineImports.runners[virtualID] = runner
	onlineImports.Unlock()

	go runOnlineImport(ctx, cancel, runner, virtualID, *lib, format, manager)
	return job, nil
}

// OnlineImportStatus 返回导入进度：优先读内存里的实时快照。
func OnlineImportStatus(virtualID string) *store.OnlineImportJob {
	onlineImports.Lock()
	runner := onlineImports.runners[virtualID]
	onlineImports.Unlock()
	if runner != nil {
		runner.mu.Lock()
		job := runner.job
		runner.mu.Unlock()
		return &job
	}
	job, _ := store.LoadOnlineImportJob(virtualID)
	return job
}

// CancelOnlineImport 中止正在运行的导入任务，已写盘的章节缓存保留。
func CancelOnlineImport(virtualID string) bool {
	onlineImports.Lock()
	runner := onlineImports.runners[virtualID]
	onlineImports.Unlock()
	if runner == nil {
		return false
	}
	runner.cancel()
	return true
}

func (r *onlineImportRunner) snapshot() store.OnlineImportJob {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.job
}

// update 修改任务进度；persist 为 true 时同时落库。
func (r *onlineImportRunner) update(persist bool, mutate func(job *store.OnlineImportJob)) store.OnlineImportJob {
	r.mu.Lock()
	mutate(&r.job)
	r.job.UpdatedAt = time.Now().Format(time.RFC3339)
	job := r.job
	r.mu.Unlock()
	if persist {
		_ = store.SaveOnlineImportJob(job)
	}
	return job
}

func (r *onlineImportRunner) finish(status, stage, message string) {
	job := r.update(true, func(job *store.OnlineImportJob) {
		job.Status = status
		job.Stage = stage
		job.Message = message
	})
	// 完成后仍保留内存快照一段时间没有意义，直接摘掉；进度已在库里。
	onlineImports.Lock()
	if onlineImports.runners[job.ComicID] == r {
		delete(onlineImports.runners, job.ComicID)
	}
	onlineImports.Unlock()
}

type onlineImportChapter struct {
	heading string
	body    string
}

func runOnlineImport(ctx context.Context, cancel context.CancelFunc, runner *onlineImportRunner, virtualID string, lib model.Library, format string, manager *source.Manager) {
	defer cancel()
	defer func() {
		onlineImports.Lock()
		if onlineImports.runners[virtualID] == runner {
			delete(onlineImports.runners, virtualID)
		}
		onlineImports.Unlock()
	}()

	instanceID, bookRef, ok := source.ParseVirtualID(virtualID)
	if !ok {
		runner.finish("failed", store.OnlineImportStageFetching, "无效的在线书籍 ID")
		return
	}

	meta, _ := store.LoadOnlineMeta(virtualID)
	title := ""
	author := ""
	description := ""
	var tags []string
	if meta != nil {
		title = strings.TrimSpace(meta.Title)
		author = strings.TrimSpace(meta.Author)
		description = strings.TrimSpace(meta.Description)
		tags = meta.Tags
	}

	manifest, err := manager.Manifest(ctx, instanceID, bookRef)
	if err != nil || manifest == nil {
		msg := "读取章节列表失败"
		if err != nil {
			msg = msg + "：" + err.Error()
		}
		runner.finish("failed", store.OnlineImportStageFetching, msg)
		return
	}
	total := len(manifest.Items)
	if total == 0 {
		runner.finish("failed", store.OnlineImportStageFetching, "该作品没有章节")
		return
	}
	runner.update(true, func(job *store.OnlineImportJob) { job.Total = total })

	if title == "" {
		title = strings.TrimSpace(manifest.Items[0].Title)
	}
	if title == "" {
		title = "未命名作品"
	}

	chapters := make([]onlineImportChapter, 0, total)
	failed := 0
	imageChapter := false

	for index, item := range manifest.Items {
		if ctx.Err() != nil {
			runner.finish("cancelled", store.OnlineImportStageFetching, "已取消")
			return
		}
		heading := onlineImportHeading(item.Title, index)

		payload, cached := store.LoadOnlineChapter(virtualID, index)
		if !cached || payload == nil {
			content, contentErr := manager.Content(ctx, instanceID, bookRef, item.Ref)
			if contentErr != nil || content == nil {
				failed++
				runner.reportProgress(index+1, total, failed)
				continue
			}
			if len(content.Images) > 0 {
				imageChapter = true
				break
			}
			body := source.CleanChapterBody(content.Text, heading)
			payload = &store.OnlineChapterPayload{
				Title:     item.Title,
				Text:      body,
				MediaType: content.MediaType,
			}
			// 顺手落缓存：重试或以后再次导入都不用重复抓这一章。
			_ = store.SaveOnlineChapter(virtualID, index, *payload)
		} else if len(payload.Images) > 0 {
			imageChapter = true
			break
		}

		body := strings.TrimSpace(payload.Text)
		if body == "" {
			failed++
			runner.reportProgress(index+1, total, failed)
			continue
		}
		if payload.Title != "" {
			heading = onlineImportHeading(payload.Title, index)
		}
		chapters = append(chapters, onlineImportChapter{heading: heading, body: body})
		runner.reportProgress(index+1, total, failed)
	}

	if imageChapter {
		runner.finish("failed", store.OnlineImportStageFetching, "该作品是图片章节（漫画源），一期只支持文字章节导入")
		return
	}
	if len(chapters) == 0 {
		runner.finish("failed", store.OnlineImportStageFetching, "所有章节都抓取失败，未写入文件")
		return
	}

	runner.update(true, func(job *store.OnlineImportJob) { job.Stage = store.OnlineImportStageMerging })

	// 目标路径：书库根目录 + 书名，同名自动加序号。
	targetPath, relPath, pathErr := onlineImportTargetPath(libraryRootPaths(lib)[0], title, format)
	if pathErr != nil {
		runner.finish("failed", store.OnlineImportStageMerging, pathErr.Error())
		return
	}

	runner.update(true, func(job *store.OnlineImportJob) {
		job.Stage = store.OnlineImportStageWriting
		job.TargetPath = targetPath
	})

	// EPUB 里能带的元数据都带上：简介、标签、封面。
	// 本地作品记录另外还会补一次（TXT 没有内嵌元数据，两条路径行为保持一致）。
	bookMeta := newEPUBMeta(title, author)
	bookMeta.description = description
	bookMeta.subjects = tags
	if cover, _, ok := store.LoadOnlineCover(virtualID); ok && len(cover) > 0 {
		bookMeta.cover = cover
	}

	if writeErr := writeOnlineImportFile(targetPath, format, chapters, bookMeta); writeErr != nil {
		_ = os.Remove(targetPath)
		runner.finish("failed", store.OnlineImportStageWriting, "写入文件失败："+writeErr.Error())
		return
	}

	runner.update(true, func(job *store.OnlineImportJob) { job.Stage = store.OnlineImportStageScanning })

	if _, _, syncErr := SyncLibraryByID(lib.ID); syncErr != nil {
		// 文件已经写进去了，扫描失败只是暂时没建记录，下次扫描会补上；
		// 这里仍按失败报出，让用户知道需要手动扫描一次。
		runner.finish("failed", store.OnlineImportStageScanning, "文件已写入，但入库扫描失败："+syncErr.Error())
		return
	}

	comicID := store.PathToID(lib.ID, relPath)
	applyImportedOnlineMetadata(comicID, title, author, description, tags, failed)

	message := fmt.Sprintf("已导入 %d 章", len(chapters))
	if failed > 0 {
		message = fmt.Sprintf("已导入 %d 章，%d 章抓取失败", len(chapters), failed)
	}
	runner.update(true, func(job *store.OnlineImportJob) {
		job.NewComicID = comicID
		job.Stage = store.OnlineImportStageFinished
		job.Message = message
	})
	runner.finish("done", store.OnlineImportStageFinished, message)
}

// reportProgress 更新已处理章节数；长任务减少写库频率。
func (r *onlineImportRunner) reportProgress(done, total, failed int) {
	persistEvery := 1
	if total > 30 {
		persistEvery = 10
	}
	r.update(done%persistEvery == 0 || done == total, func(job *store.OnlineImportJob) {
		job.Done = done
		job.Failed = failed
		job.Total = total
	})
}

// onlineImportHeading 生成 TXT 里可被本地分章规则识别的章节标题。
func onlineImportHeading(title string, index int) string {
	trimmed := strings.TrimSpace(strings.NewReplacer("\r", " ", "\n", " ", "\t", " ").Replace(title))
	if runes := []rune(trimmed); len(runes) > 60 {
		trimmed = strings.TrimSpace(string(runes[:60]))
	}
	if trimmed == "" {
		return fmt.Sprintf("第%d章", index+1)
	}
	lower := strings.ToLower(trimmed)
	if strings.HasPrefix(trimmed, "第") || strings.HasPrefix(lower, "chapter") ||
		strings.HasPrefix(lower, "part") || (trimmed[0] >= '0' && trimmed[0] <= '9') {
		return trimmed
	}
	return fmt.Sprintf("第%d章 %s", index+1, trimmed)
}

// writeOnlineImportFile 把合并结果写成 TXT 或 EPUB。
// 先写临时文件再重命名，避免半成品被书库扫描看到。
func writeOnlineImportFile(targetPath, format string, chapters []onlineImportChapter, meta epubMeta) error {
	dir := filepath.Dir(targetPath)
	tmp, err := os.CreateTemp(dir, ".nowen-import-*")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	tmp.Close()

	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()

	switch format {
	case OnlineImportFormatEPUB:
		file, openErr := os.Create(tmpPath)
		if openErr != nil {
			return openErr
		}
		epubChapters := make([]epubChapter, 0, len(chapters))
		for _, chapter := range chapters {
			epubChapters = append(epubChapters, epubChapter{title: chapter.heading, body: chapter.body})
		}
		writeErr := writeEPUB(file, epubChapters, meta)
		closeErr := file.Close()
		if writeErr != nil {
			return writeErr
		}
		if closeErr != nil {
			return closeErr
		}
	default:
		// 不写「书名 / 作者」抬头：本地阅读器会把第一行识别成一章「前言」，
		// 书名和作者本身由作品记录提供，TXT 里只需要干净的正文章节。
		var builder strings.Builder
		for _, chapter := range chapters {
			builder.WriteString(chapter.heading)
			builder.WriteString("\n\n")
			builder.WriteString(chapter.body)
			builder.WriteString("\n\n")
		}
		if err := os.WriteFile(tmpPath, []byte(builder.String()), 0o644); err != nil {
			return err
		}
	}

	if err := os.Rename(tmpPath, targetPath); err != nil {
		return err
	}
	cleanup = false
	return nil
}

// onlineImportTargetPath 在书库根目录里挑一个不冲突的文件名。
func onlineImportTargetPath(root, title, format string) (absPath, relPath string, err error) {
	base := sanitizeExportName(title)
	if base == "" {
		base = "online-book"
	}
	ext := ".txt"
	if format == OnlineImportFormatEPUB {
		ext = ".epub"
	}
	for index := 1; index <= 50; index++ {
		name := base + ext
		if index > 1 {
			name = fmt.Sprintf("%s (%d)%s", base, index, ext)
		}
		candidate := filepath.Join(root, name)
		if _, statErr := os.Stat(candidate); statErr == nil {
			continue
		} else if !os.IsNotExist(statErr) {
			return "", "", fmt.Errorf("检查目标文件失败：%w", statErr)
		}
		return candidate, filepath.ToSlash(name), nil
	}
	return "", "", fmt.Errorf("同名文件过多，请先整理书库")
}

// applyImportedOnlineMetadata 把在线书的元数据补到刚入库的本地作品上。
// TXT 没有内嵌元数据，扫描器读不到作者/简介，必须显式写一次。
func applyImportedOnlineMetadata(comicID, title, author, description string, tags []string, failedChapters int) {
	if comicID == "" {
		return
	}
	meta := &ComicMetadata{
		Title:       title,
		Author:      author,
		Description: description,
		Source:      "online_import",
	}
	if failedChapters > 0 {
		note := fmt.Sprintf("导入自在线书源，%d 章抓取失败。", failedChapters)
		if strings.TrimSpace(description) == "" {
			meta.Description = note
		} else {
			meta.Description = description + "\n\n" + note
		}
	}
	applyEmbeddedMetadataToComic(comicID, meta)
	if len(tags) > 0 {
		_ = store.AddTagsToComic(comicID, tags)
	}
}
