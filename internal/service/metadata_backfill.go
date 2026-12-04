package service

import (
	"log"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// appSettingEmbeddedMetaBackfilled 记录「历史作品内嵌元数据回填」是否已经跑过。
// 只跑一次：老库升级后第一次启动时补齐，之后由正常入库流程负责。
const appSettingEmbeddedMetaBackfilled = "metadata.backfill.done"

// BackfillEmbeddedMetadataOnce 对已经入库、但当年入库时还没读元数据的作品做一次性回填
// （功能上线前入库的文件都不会有 metadataSource）。
//
// 保守策略：
//   - 只填补当前为空的字段，已有的作者/简介/类型/年份一律不动
//   - 不改标题，历史作品的标题保持原样
//   - 类型按标签系统的规则补成标签（只增不删）
func BackfillEmbeddedMetadataOnce() {
	// 站点设置里关掉「自动读取本地元数据」时整个流程跳过，也不写标记：
	// 用户之后重新打开，下次启动仍会执行一次回填。
	if !config.IsLocalMetadataEnabled() {
		log.Printf("[embedded-meta] startup backfill skipped: local metadata auto-read disabled")
		return
	}

	flag, err := store.GetAppSetting(appSettingEmbeddedMetaBackfilled)
	if err == nil && flag == "1" {
		return
	}

	candidates, err := store.ListComicsMissingEmbeddedMetadata()
	if err != nil {
		log.Printf("[embedded-meta] list candidates failed: %v", err)
		return
	}
	if len(candidates) == 0 {
		_ = store.SetAppSetting(appSettingEmbeddedMetaBackfilled, "1")
		return
	}

	libraries, err := store.GetAllLibraries()
	if err != nil {
		log.Printf("[embedded-meta] load libraries failed: %v", err)
		return
	}
	rootsOf := make(map[string][]string, len(libraries))
	for _, lib := range libraries {
		rootsOf[lib.ID] = libraryRootPaths(lib)
	}

	filled := 0
	for _, candidate := range candidates {
		abs := resolveFileInRoots(rootsOf[candidate.LibraryID], candidate.Filename)
		if abs == "" {
			continue
		}
		meta := ReadEmbeddedMetadata(abs)
		if meta == nil {
			continue
		}
		changed, err := store.FillEmbeddedComicMetadataMissingFields(candidate.ID, store.EmbeddedComicMetadata{
			Author:      strings.TrimSpace(meta.Author),
			Publisher:   strings.TrimSpace(meta.Publisher),
			Description: strings.TrimSpace(meta.Description),
			Language:    strings.TrimSpace(meta.Language),
			Genre:       strings.TrimSpace(meta.Genre),
			Year:        meta.Year,
			Source:      meta.Source,
		})
		if err != nil {
			log.Printf("[embedded-meta] backfill %s failed: %v", candidate.ID, err)
			continue
		}
		if !changed {
			continue
		}
		filled++
		if names := splitMetadataGenreTokens(meta.Genre); len(names) > 0 {
			if err := store.AddTagsToComic(candidate.ID, names); err != nil {
				log.Printf("[embedded-meta] backfill tags %s failed: %v", candidate.ID, err)
			}
		}
	}

	if err := store.SetAppSetting(appSettingEmbeddedMetaBackfilled, "1"); err != nil {
		log.Printf("[embedded-meta] mark backfill done failed: %v", err)
	}
	if filled > 0 {
		log.Printf("[embedded-meta] Backfilled embedded metadata for %d comic(s)", filled)
	}
}
