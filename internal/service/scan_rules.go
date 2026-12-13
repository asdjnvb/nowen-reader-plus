package service

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log"
	"path"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ============================================================
// 扫描期统一规则引擎（虚拟归类 + 可选目录整理）
//
// 设计原则：
//   1. 默认全关，用户在设置页主动启用
//   2. 默认推荐硬链接整理，不改变原始扫描目录；move 模式需用户明确选择
//   3. 每个动作独立可关闭，失败不影响其他动作
//   4. 全程写 ScanRuleOpLog，可审计、可观察
// ============================================================

// ScanRuleRunOptions 控制一次规则引擎调用的范围。
type ScanRuleRunOptions struct {
	BatchID       string                  // 同批次操作的 ID（自动生成 UUID 风格）
	ComicIDs      []string                // 指定 comic 列表；为空时根据 ApplyOn 自动选择
	DryRun        bool                    // 试运行：只生成日志，不真正写库
	Manual        bool                    // 是否手动触发（决定是否忽略 ApplyOn=newOnly）
	OverrideRules *config.ScanRulesConfig // 覆盖配置（用于"预览/试运行"）
}

// ScanRuleRunResult 汇总一次执行的结果。
type ScanRuleRunResult struct {
	BatchID            string `json:"batchId"`
	Total              int    `json:"total"`
	Inferred           int    `json:"inferred"`
	GroupedNew         int    `json:"groupedNew"`
	Renamed            int    `json:"renamed"`
	DirectoryOrganized int    `json:"directoryOrganized"`
	Skipped            int    `json:"skipped"`
	Failed             int    `json:"failed"`
	DryRun             bool   `json:"dryRun"`
	Duration           int64  `json:"durationMs"`
}

// ScanRuleProgress 描述一次扫描规则执行的实时进度。
// 前端通过轮询 GET /api/scan-rules/progress 拉取此结构来渲染进度条。
type ScanRuleProgress struct {
	Running            bool   `json:"running"`
	BatchID            string `json:"batchId,omitempty"`
	Stage              string `json:"stage"`                // collecting | filtering | organize | directory_organize | done
	StageLabel         string `json:"stageLabel,omitempty"` // 人类可读阶段名
	Current            int    `json:"current"`              // 已处理项数（按目录桶计数）
	Total              int    `json:"total"`                // 总项数（目录桶数 + 单文件数）
	Inferred           int    `json:"inferred"`
	GroupedNew         int    `json:"groupedNew"`
	Renamed            int    `json:"renamed"`
	DirectoryOrganized int    `json:"directoryOrganized"`
	Skipped            int    `json:"skipped"`
	Failed             int    `json:"failed"`
	DryRun             bool   `json:"dryRun"`
	CurrentDir         string `json:"currentDir,omitempty"` // 当前正在处理的目录
	StartedAt          int64  `json:"startedAt,omitempty"`  // 毫秒时间戳
	UpdatedAt          int64  `json:"updatedAt,omitempty"`
	FinishedAt         int64  `json:"finishedAt,omitempty"`
	Manual             bool   `json:"manual"`
	Error              string `json:"error,omitempty"`
}

// 防止并发执行同一批次
var (
	scanRuleRunning  bool
	scanRuleMu       sync.Mutex
	scanRuleProgress ScanRuleProgress
	scanRuleProgMu   sync.RWMutex
)

// GetScanRulesProgress 返回最近一次（或当前正在执行）的进度快照。
func GetScanRulesProgress() ScanRuleProgress {
	scanRuleProgMu.RLock()
	defer scanRuleProgMu.RUnlock()
	return scanRuleProgress
}

// resetProgress 在新批次开始时重置进度。
func resetProgress(batchID string, manual, dryRun bool) {
	now := time.Now().UnixMilli()
	scanRuleProgMu.Lock()
	scanRuleProgress = ScanRuleProgress{
		Running:    true,
		BatchID:    batchID,
		Stage:      "collecting",
		StageLabel: "收集目标文件",
		Manual:     manual,
		DryRun:     dryRun,
		StartedAt:  now,
		UpdatedAt:  now,
	}
	scanRuleProgMu.Unlock()
}

// updateProgress 局部更新进度。fn 在持锁状态下被调用，可安全修改字段。
func updateProgress(fn func(p *ScanRuleProgress)) {
	scanRuleProgMu.Lock()
	fn(&scanRuleProgress)
	scanRuleProgress.UpdatedAt = time.Now().UnixMilli()
	scanRuleProgMu.Unlock()
}

// finishProgress 在批次结束时标记完成。
func finishProgress(errMsg string) {
	now := time.Now().UnixMilli()
	scanRuleProgMu.Lock()
	scanRuleProgress.Running = false
	scanRuleProgress.Stage = "done"
	scanRuleProgress.StageLabel = "已完成"
	scanRuleProgress.FinishedAt = now
	scanRuleProgress.UpdatedAt = now
	if errMsg != "" {
		scanRuleProgress.Error = errMsg
	}
	scanRuleProgMu.Unlock()
}

// IsScanRulesRunning 报告引擎是否正在执行。
func IsScanRulesRunning() bool {
	scanRuleMu.Lock()
	defer scanRuleMu.Unlock()
	return scanRuleRunning
}

func acquireScanRuleSlot() bool {
	scanRuleMu.Lock()
	defer scanRuleMu.Unlock()
	if scanRuleRunning {
		return false
	}
	scanRuleRunning = true
	return true
}

func releaseScanRuleSlot() {
	scanRuleMu.Lock()
	scanRuleRunning = false
	scanRuleMu.Unlock()
}

// genBatchID 生成批次 ID。
func genBatchID() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return fmt.Sprintf("batch-%d", time.Now().UnixNano())
	}
	return time.Now().UTC().Format("20060102-150405-") + hex.EncodeToString(b[:])
}

// RunScanRulesForNewlyAdded 在 quickSync 末尾被调用：
// 自动按 site-config.scanRules 的设置，对最近新增的漫画执行规则。
// 此函数为 fire-and-forget 风格：在后台 goroutine 中运行，不阻塞调用方。
func RunScanRulesForNewlyAdded() {
	go func() {
		cfg := config.GetSiteConfig()
		rules := cfg.ResolvedScanRules()
		if rules == nil || !rules.Enabled {
			return
		}
		if rules.ApplyOn == "manual" {
			return // 仅手动触发模式
		}
		// 取最近 10 分钟新增的漫画
		ids, err := store.GetRecentlyAddedComicIDs(10, 200)
		if err != nil || len(ids) == 0 {
			return
		}
		_, _ = RunScanRules(ScanRuleRunOptions{
			ComicIDs: ids,
			Manual:   false,
		})
	}()
}

// RunScanRules 是规则引擎的主入口，可被自动触发或手动 API 调用。
func RunScanRules(opts ScanRuleRunOptions) (*ScanRuleRunResult, error) {
	if !acquireScanRuleSlot() {
		return nil, fmt.Errorf("scan rules engine is already running")
	}
	defer releaseScanRuleSlot()

	startedAt := time.Now()
	cfg := config.GetSiteConfig()
	rules := opts.OverrideRules
	if rules == nil {
		rules = cfg.ResolvedScanRules()
	}
	if rules == nil || !rules.Enabled {
		return &ScanRuleRunResult{BatchID: opts.BatchID, Total: 0}, nil
	}

	if opts.BatchID == "" {
		opts.BatchID = genBatchID()
	}

	// 初始化进度跟踪
	resetProgress(opts.BatchID, opts.Manual, opts.DryRun)
	defer finishProgress("")

	// 启动前先清洗历史已被 {N} 占位符污染的脏标题（轻量、无副作用）
	if !opts.DryRun {
		if fixed, _ := cleanupDirtyTitlesImpl(); fixed > 0 {
			_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
				BatchID: opts.BatchID, Action: "cleanup_dirty_titles",
				Status:  "success",
				Message: fmt.Sprintf("fixed %d titles with {N} placeholders", fixed),
			})
		}
	}

	// 解析目标 comic ID 列表
	ids := opts.ComicIDs
	if len(ids) == 0 {
		switch rules.ApplyOn {
		case "all":
			// 全库（受过滤器控制）— 由 store 提供分页迭代器
			fetched, err := getAllComicIDs(0)
			if err != nil {
				finishProgress(err.Error())
				return nil, err
			}
			ids = fetched
		default: // newOnly | manual
			fetched, err := store.GetRecentlyAddedComicIDs(60, 1000)
			if err != nil {
				finishProgress(err.Error())
				return nil, err
			}
			ids = fetched
		}
	}

	updateProgress(func(p *ScanRuleProgress) {
		p.Stage = "filtering"
		p.StageLabel = "应用过滤器"
		p.Total = len(ids)
	})

	// 应用过滤器
	ids = filterScanRuleTargets(ids, rules.Filters)

	result := &ScanRuleRunResult{
		BatchID: opts.BatchID,
		Total:   len(ids),
		DryRun:  opts.DryRun,
	}

	updateProgress(func(p *ScanRuleProgress) {
		p.Total = result.Total
	})

	if len(ids) == 0 {
		result.Duration = time.Since(startedAt).Milliseconds()
		return result, nil
	}

	log.Printf("[scan-rules] batch=%s start, total=%d, dryRun=%v", opts.BatchID, result.Total, opts.DryRun)

	// 动作 1：本子名字命名规则（统一正则清洗 + 独立繁简 + 可选翻译）。
	// 具体配置在扫描规则页；书库侧只保留启用开关，决定哪些书库参与改写。
	if rules.Naming != nil && rules.Naming.Enabled {
		updateProgress(func(p *ScanRuleProgress) {
			p.Stage = "naming"
			p.StageLabel = "书名命名"
			p.CurrentDir = ""
		})
		renamed, skipped, failed := runNamingRuleAction(opts.BatchID, ids, rules.Naming, opts.DryRun)
		result.Renamed = renamed
		result.Skipped += skipped
		result.Failed += failed
		_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
			BatchID: opts.BatchID, Action: "title_naming", Status: "success",
			Message: fmt.Sprintf("renamed %d, skipped %d, failed %d", renamed, skipped, failed),
		})
		updateProgress(func(p *ScanRuleProgress) { p.Renamed = renamed; p.Skipped += skipped; p.Failed += failed })
	}

	// 动作 2：虚拟归类（仅在非 dryRun 时真的建分组）
	if rules.Organize != nil && rules.Organize.Enabled && rules.Organize.AutoGroupByDir {
		updateProgress(func(p *ScanRuleProgress) {
			p.Stage = "organize"
			p.StageLabel = "虚拟归类"
			p.CurrentDir = ""
		})
		created := 0
		var err error
		if !opts.DryRun {
			created, err = store.AutoGroupByDirectory()
			if err != nil {
				log.Printf("[scan-rules] auto-group failed: %v", err)
				_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
					BatchID: opts.BatchID, Action: "auto_group", Status: "failed",
					Message: err.Error(),
				})
				result.Failed++
				updateProgress(func(p *ScanRuleProgress) { p.Failed++ })
			} else {
				result.GroupedNew = created
				_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
					BatchID: opts.BatchID, Action: "auto_group", Status: "success",
					Message: fmt.Sprintf("created %d groups", created),
				})
				updateProgress(func(p *ScanRuleProgress) { p.GroupedNew = created })
			}
		} else {
			_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
				BatchID: opts.BatchID, Action: "auto_group", Status: "dryRun",
				Message: "auto group by directory (preview)",
			})
		}
	}

	// 动作 3：物理目录整理（默认硬链接镜像；move 模式才会移动/重命名当前扫描目录）
	if rules.DirectoryOrganize != nil && rules.DirectoryOrganize.Enabled {
		organized, skipped, failed := runDirectoryOrganizeAction(opts.BatchID, ids, rules.DirectoryOrganize, opts.DryRun)
		result.DirectoryOrganized = organized
		result.Skipped += skipped
		result.Failed += failed
	}

	result.Duration = time.Since(startedAt).Milliseconds()
	log.Printf("[scan-rules] batch=%s done in %dms inferred=%d renamed=%d grouped=%d organized=%d skipped=%d failed=%d",
		opts.BatchID, result.Duration, result.Inferred, result.Renamed, result.GroupedNew, result.DirectoryOrganized, result.Skipped, result.Failed)
	return result, nil
}

// getAllComicIDs 返回所有漫画 ID（受 limit 限制；0=不限）。
func getAllComicIDs(limit int) ([]string, error) {
	dbConn := store.DB()
	if dbConn == nil {
		return nil, nil
	}
	q := `SELECT "id" FROM "Comic" ORDER BY "addedAt" DESC`
	if limit > 0 {
		q += fmt.Sprintf(" LIMIT %d", limit)
	}
	rows, err := dbConn.Query(q)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var ids []string
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	return ids, rows.Err()
}

// filterScanRuleTargets 按规则配置中的过滤器筛选目标 ID。
func filterScanRuleTargets(ids []string, f *config.ScanRuleFilters) []string {
	if f == nil {
		return ids
	}
	if len(f.IncludeExt) == 0 && len(f.ExcludeExt) == 0 &&
		f.IncludePathRegex == "" && f.ExcludePathRegex == "" {
		return ids
	}
	includeRe, _ := compileRegex(f.IncludePathRegex)
	excludeRe, _ := compileRegex(f.ExcludePathRegex)

	out := make([]string, 0, len(ids))
	for _, id := range ids {
		c, err := store.GetComicByID(id)
		if err != nil || c == nil {
			continue
		}
		fn := strings.ReplaceAll(c.Filename, "\\", "/")
		ext := strings.ToLower(path.Ext(fn))

		if len(f.IncludeExt) > 0 && !containsLower(f.IncludeExt, ext) {
			continue
		}
		if len(f.ExcludeExt) > 0 && containsLower(f.ExcludeExt, ext) {
			continue
		}
		if includeRe != nil && !includeRe.MatchString(fn) {
			continue
		}
		if excludeRe != nil && excludeRe.MatchString(fn) {
			continue
		}
		out = append(out, id)
	}
	return out
}

func compileRegex(p string) (*regexp.Regexp, error) {
	p = strings.TrimSpace(p)
	if p == "" {
		return nil, nil
	}
	return regexp.Compile(p)
}

func containsLower(list []string, target string) bool {
	for _, s := range list {
		if strings.EqualFold(s, target) {
			return true
		}
	}
	return false
}
