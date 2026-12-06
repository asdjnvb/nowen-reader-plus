package service

import (
	"context"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/netproxy"
)

// ============================================================
// Unified search (parallel)
// ============================================================

// SearchMetadata searches multiple sources concurrently.
// contentType: "comic" | "novel" | "" (auto-detect default sources).
//
// 批量刮削、合集刮削等内部调用用这个入口即可，等价于「没有临时覆盖」的普通搜索。
func SearchMetadata(query string, sources []string, lang string, contentType ...string) []ComicMetadata {
	return SearchMetadataContext(context.Background(), query, sources, lang, contentType...)
}

// SearchMetadataContext 与 SearchMetadata 相同，但会把 context 里的
// 「本次临时走代理」（netproxy.WithSessionProxy）吸收成一个请求级窗口：
// 窗口内所有刮削请求强制走该代理，即使站点级代理开关是关闭的。
// 窗口结束后立刻恢复原行为，不写配置、不影响其它请求。
func SearchMetadataContext(ctx context.Context, query string, sources []string, lang string, contentType ...string) []ComicMetadata {
	session := netproxy.BeginSession(netproxy.ScopeMetadata, netproxy.SessionProxyAddr(ctx))
	defer session.Close()
	ct := ""
	if len(contentType) > 0 {
		ct = contentType[0]
	}

	if len(sources) == 0 {
		switch ct {
		case "novel":
			sources = []string{"googlebooks", "anilist_novel", "bangumi_novel"}
		case "comic":
			sources = []string{"anilist", "bangumi", "mangadex", "mangaupdates", "kitsu"}
		default:
			sources = []string{"anilist", "bangumi", "mangadex", "mangaupdates", "kitsu"}
		}
	}

	// 主搜索
	all := doSearch(query, sources, lang)

	// 多重查询策略：如果主搜索结果为空或质量不佳，尝试清洗后的查询
	cleanedQuery := CleanTitle(query)
	if cleanedQuery != "" && cleanedQuery != query && len(cleanedQuery) >= 2 {
		if len(all) == 0 {
			// 主搜索无结果，用清洗后查询重新搜索
			all = doSearch(cleanedQuery, sources, lang)
		} else {
			// 主搜索有结果但不多，用清洗后查询补充搜索并合并
			if len(all) < 3 {
				extra := doSearch(cleanedQuery, sources, lang)
				all = mergeResults(all, extra)
			}
		}
	}

	// 预览里的类型也按同一套繁简规则走，否则面板显示繁体、入库却是简体，看着像两套数据
	for i := range all {
		all[i].Genre = NormalizeGenreScript(all[i].Genre)
	}

	// 按标题与搜索关键词的匹配度排序，优先返回最相关的结果
	sortByRelevance(all, query)

	return all
}

// doSearch 执行并行搜索
func doSearch(query string, sources []string, lang string) []ComicMetadata {
	type result struct {
		data []ComicMetadata
	}

	ch := make(chan result, len(sources))
	for _, src := range sources {
		go func(s string) {
			provider, ok := lookupMetadataProvider(s)
			if !ok || !provider.Enabled() {
				ch <- result{}
				return
			}
			ch <- result{provider.Search(query, lang)}
		}(src)
	}

	var all []ComicMetadata
	for range sources {
		r := <-ch
		all = append(all, r.data...)
	}
	return all
}

// mergeResults 合并两组搜索结果，去除标题+来源相同的重复项
func mergeResults(primary, extra []ComicMetadata) []ComicMetadata {
	seen := make(map[string]bool)
	for _, m := range primary {
		key := strings.ToLower(m.Title) + "|" + m.Source
		seen[key] = true
	}
	merged := append([]ComicMetadata{}, primary...)
	for _, m := range extra {
		key := strings.ToLower(m.Title) + "|" + m.Source
		if !seen[key] {
			merged = append(merged, m)
			seen[key] = true
		}
	}
	return merged
}
