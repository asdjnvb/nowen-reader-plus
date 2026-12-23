package service

import (
	"encoding/json"
	"fmt"
	"log"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// effectiveNamingRule 合成最终生效的命名规则。
//
// 具体设置（正则清洗 + 翻译开关）已集中到「自动化扫描规则 → 本子名字命名规则」；
// 书库侧只保留启用开关，用于决定哪些书库参与改写。
// 兼容旧配置：全局正则为空时，回退到书库级历史正则。
func effectiveNamingRule(libRule *model.LibraryNamingRule, global *config.NamingRuleConfig) *model.LibraryNamingRule {
	if libRule == nil || !libRule.Enabled || global == nil || !global.Enabled {
		return nil
	}
	rule := &model.LibraryNamingRule{
		Enabled:          true,
		StripPrefixRegex: strings.TrimSpace(global.StripPrefixRegex),
		StripSuffixRegex: strings.TrimSpace(global.StripSuffixRegex),
		TranslateTitle:   global.TranslateTitle,
	}
	// 仅在「全局配置从没在界面上保存过」且对应全局正则仍为空时，回退书库历史正则
	// （旧版本按书库维护）。用户保存过之后全局就是权威：清空表示不清洗，
	// 不能再被历史值盖回来。
	if !global.Configured {
		if rule.StripPrefixRegex == "" {
			rule.StripPrefixRegex = strings.TrimSpace(libRule.StripPrefixRegex)
		}
		if rule.StripSuffixRegex == "" {
			rule.StripSuffixRegex = strings.TrimSpace(libRule.StripSuffixRegex)
		}
	}
	return rule
}

// runNamingRuleAction 对每个目标 Comic 应用其所属书库的「本子名字命名规则」。
// 有元数据的漫画以元数据标题（当前 title）为规则输入，无元数据的仍从文件名派生；
// 流水线：正则清洗（①②③）→ 书名繁简（全局 TitleScript）→ 可选日译中（④）。
// 返回 (renamed, skipped, failed)。
func runNamingRuleAction(batchID string, ids []string, naming *config.NamingRuleConfig, dryRun bool) (renamed, skipped, failed int) {
	if naming == nil || !naming.Enabled {
		return 0, len(ids), 0
	}
	rules, err := store.GetLibraryNamingRules()
	if err != nil {
		log.Printf("[scan-rules] load naming rules failed: %v", err)
		return 0, len(ids), 0
	}
	// 没有任何书库启用命名规则时，整体跳过（避免无谓的批量查询）。
	anyEnabled := false
	for _, r := range rules {
		if r != nil && r.Enabled {
			anyEnabled = true
			break
		}
	}
	if !anyEnabled {
		return 0, len(ids), 0
	}

	comics, err := store.GetComicsForNaming(ids)
	if err != nil {
		log.Printf("[scan-rules] load comics for naming failed: %v", err)
		return 0, len(ids), 0
	}

	for _, id := range ids {
		info, ok := comics[id]
		if !ok {
			skipped++
			continue
		}
		rule := effectiveNamingRule(rules[info.LibraryID], naming)
		if rule == nil {
			skipped++
			continue
		}

		// 有元数据的漫画以元数据标题（当前 title）为输入运行命名规则；
		// 无元数据的仍从文件名派生，避免把整条相对路径当作书名。
		var cleaned string
		if strings.TrimSpace(info.MetadataSource) != "" && strings.TrimSpace(info.Title) != "" {
			cleaned = CleanTitleTextByNamingRule(info.Title, rule)
		} else {
			cleaned = CleanTitleByNamingRule(info.Filename, rule)
		}
		if cleaned == "" {
			skipped++
			_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
				BatchID: batchID, ComicID: id, Action: "title_naming", Status: "skipped",
				Message: "clean title empty (no name left, or naming regex invalid)",
			})
			continue
		}
		// 书名繁简（独立全局开关，任务1）
		newTitle := ConvertTitleScript(cleaned)
		// 可选翻译（扫描规则页统一配置，任务2④）
		if rule.TranslateTitle {
			newTitle = TranslateTitleToChinese(newTitle)
		}
		newTitle = strings.TrimSpace(newTitle)
		if newTitle == "" || newTitle == info.Title {
			skipped++
			continue
		}

		fromJSON, _ := json.Marshal(info.Title)
		toJSON, _ := json.Marshal(newTitle)
		if dryRun {
			renamed++
			_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
				BatchID: batchID, ComicID: id, Action: "title_naming", Status: "dryRun",
				FromValue: string(fromJSON), ToValue: string(toJSON),
				Message: fmt.Sprintf("would rename %q -> %q", info.Title, newTitle),
			})
			continue
		}
		if err := store.UpdateComicFields(id, map[string]interface{}{"title": newTitle}); err != nil {
			failed++
			_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
				BatchID: batchID, ComicID: id, Action: "title_naming", Status: "failed",
				Message: err.Error(),
			})
			continue
		}
		renamed++
		_ = store.InsertScanRuleOpLog(store.ScanRuleOpLog{
			BatchID: batchID, ComicID: id, Action: "title_naming", Status: "success",
			FromValue: string(fromJSON), ToValue: string(toJSON),
			Message: fmt.Sprintf("renamed %q -> %q", info.Title, newTitle),
		})
	}
	return renamed, skipped, failed
}
