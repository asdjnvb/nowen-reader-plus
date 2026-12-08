package service

import (
	"path/filepath"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ============================================================
// 单本刮削流程（批量 / 选中 / 文件夹三个入口共用）
// ============================================================

// batchSearchInterval 两次在线搜索之间的最小间隔，避免触发外部 API 的 429。
const batchSearchInterval = 1500 * time.Millisecond

// 刮削结论的原因代码。前端据此显示可读说明，也是「待确认」清单的分类依据。
const (
	ReasonFileMissing   = "file-missing"   // 找不到原文件
	ReasonNoQuery       = "no-query"       // 无法从标题/文件名提取搜索词
	ReasonNoResults     = "no-results"     // 所有数据源都没有相关结果
	ReasonLowConfidence = "low-confidence" // 最高匹配度不足自动写入阈值
	ReasonAmbiguous     = "ambiguous"      // 有多部高分候选，无法确定是哪一部
	ReasonApplyFailed   = "apply-failed"   // 写库失败
)

// BatchScrapeOptions 批量刮削的可选行为。
type BatchScrapeOptions struct {
	Lang        string
	Sources     []string // 为空时按内容类型使用默认公开源
	UpdateTitle bool
	SkipCover   bool
	WriteBack   bool // 成功后把字段写回原文件（zip/cbz/epub）
}

// BatchScrapeOutcome 单本作品的刮削结论。
type BatchScrapeOutcome struct {
	Status         string          // success | review | failed
	Reason         string          // 原因代码，见上方常量
	Message        string          // 给人看的说明
	Source         string          // 命中的数据源
	Score          int             // 命中结果的匹配度（0~100）
	MatchTitle     string          // 命中结果的标题
	Query          string          // 实际使用的搜索词
	Candidates     []ComicMetadata // review 时的候选，供人工确认
	WrittenBack    bool            // 是否已写回原文件
	WriteBackError string          // 写回失败原因（不影响已入库的结果）
}

// ScrapeOne 对单本作品执行完整刮削流程：
// 本地提取 → 在线搜索 → 置信度判定 → 写库 → 按需写回原文件。
//
// 判定从严：匹配度不足或存在歧义时返回 Status="review" 并带上候选，
// 由调用方展示给人工确认，绝不把不确定的结果写进库。
func ScrapeOne(comicID, title, filename string, opts BatchScrapeOptions) BatchScrapeOutcome {
	lang := opts.Lang
	if lang == "" {
		lang = "en"
	}

	var outcome BatchScrapeOutcome

	filePath := ""
	if resolved, err := GlobalFileResolver.ResolveContentPath(comicID); err == nil {
		filePath = resolved.AbsolutePath
	}
	if filePath == "" {
		outcome.Status = "failed"
		outcome.Reason = ReasonFileMissing
		outcome.Message = "找不到原文件"
		return outcome
	}

	isNovel := IsNovelFilename(filename)

	// 1. 本地提取：文件里已经写好的元数据最可信，不走网络也不需要评分。
	if local, source := extractLocalMetadata(filePath, filename, isNovel); local != nil {
		if _, err := ApplyMetadata(comicID, *local, lang, opts.UpdateTitle, ApplyOption{SkipCover: opts.SkipCover}); err == nil {
			outcome.Status = "success"
			outcome.Source = source
			outcome.Score = 100
			outcome.MatchTitle = local.Title
			outcome.WrittenBack, outcome.WriteBackError = writeBackIfNeeded(comicID, filePath, opts.WriteBack)
			return outcome
		}
		// 本地提取到了但写库失败：继续走在线搜索没有意义，直接报失败。
		outcome.Status = "failed"
		outcome.Reason = ReasonApplyFailed
		outcome.Message = "本地元数据写入失败"
		return outcome
	}

	// 2. 在线搜索
	query := BuildSearchQuery(title, filename)
	outcome.Query = query
	if query == "" {
		outcome.Status = "failed"
		outcome.Reason = ReasonNoQuery
		outcome.Message = "无法从标题或文件名提取搜索词"
		return outcome
	}

	contentType := "comic"
	if isNovel {
		contentType = "novel"
	}

	time.Sleep(batchSearchInterval)
	results := SearchMetadata(query, opts.Sources, lang, contentType)
	decision := PickBestMatch(query, results)

	outcome.Score = decision.Score
	outcome.Candidates = decision.Candidates
	if decision.Confidence != "none" {
		outcome.MatchTitle = decision.Best.Title
		outcome.Source = decision.Best.Source
	}

	switch decision.Confidence {
	case "none":
		outcome.Status = "failed"
		outcome.Reason = ReasonNoResults
		outcome.Message = "所有数据源都没有相关结果"
		return outcome
	case "low":
		outcome.Status = "review"
		outcome.Reason = decision.Reason
		if decision.Reason == ReasonAmbiguous {
			outcome.Message = "有多部高分候选，无法确定是哪一部"
		} else {
			outcome.Message = "匹配度不足，需人工确认"
		}
		return outcome
	}

	// 3. 高置信：写库，然后按需写回原文件。
	if _, err := ApplyMetadata(comicID, decision.Best, lang, opts.UpdateTitle, ApplyOption{SkipCover: opts.SkipCover}); err != nil {
		outcome.Status = "failed"
		outcome.Reason = ReasonApplyFailed
		outcome.Message = err.Error()
		return outcome
	}
	outcome.Status = "success"
	outcome.WrittenBack, outcome.WriteBackError = writeBackIfNeeded(comicID, filePath, opts.WriteBack)
	return outcome
}

// extractLocalMetadata 尝试从文件内部读出已有的元数据。
// 返回 nil 表示文件里没有可用元数据，需要走在线搜索。
func extractLocalMetadata(filePath, filename string, isNovel bool) (*ComicMetadata, string) {
	if isNovel {
		if strings.ToLower(filepath.Ext(filename)) == ".epub" {
			if meta, err := ExtractEpubMetadata(filePath); err == nil && meta != nil && meta.Title != "" {
				return meta, "epub_opf"
			}
		}
		return nil, ""
	}
	if meta, err := ExtractComicInfoFromArchive(filePath); err == nil && meta != nil && meta.Title != "" {
		return meta, "comicinfo"
	}
	return nil, ""
}

// writeBackIfNeeded 把入库后的最终字段写回原文件。
// 写回用的是库里的合并结果而不是刮削原始结果，避免把库里已有的字段覆盖成空值。
// 格式不支持或写回失败都不影响已完成的入库，只把原因带回给调用方。
func writeBackIfNeeded(comicID, filePath string, enabled bool) (bool, string) {
	if !enabled {
		return false, ""
	}
	if store.IsComicLibraryLocked(comicID) {
		return false, "书库已锁定，未修改原文件"
	}
	updated, err := store.GetComicByID(comicID)
	if err != nil || updated == nil {
		return false, "读取入库结果失败"
	}
	meta := ComicMetadata{
		Title:       updated.Title,
		Author:      updated.Author,
		Publisher:   updated.Publisher,
		Description: updated.Description,
		Language:    updated.Language,
		Genre:       updated.Genre,
		Year:        updated.Year,
	}
	if err := WriteMetadataToFile(filePath, meta, updated.PageCount); err != nil {
		return false, err.Error()
	}
	return true, ""
}

// WriteBackComic 把库里当前的元数据写回原文件，供单本手动刮削使用。
// 返回 (是否已写回, 失败原因)。文件找不到或格式不支持时不会报错，只带回原因。
func WriteBackComic(comicID string) (bool, string) {
	filePath := ""
	if resolved, err := GlobalFileResolver.ResolveContentPath(comicID); err == nil {
		filePath = resolved.AbsolutePath
	}
	if filePath == "" {
		return false, "找不到原文件"
	}
	return writeBackIfNeeded(comicID, filePath, true)
}
