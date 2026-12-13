package handler

import (
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func (h *MetadataHandler) Batch(c *gin.Context) {
	var body struct {
		Mode        string   `json:"mode"` // "all" or "missing"
		Lang        string   `json:"lang"`
		UpdateTitle bool     `json:"updateTitle"` // 是否同时更新书名/漫画名
		SkipCover   bool     `json:"skipCover"`   // P2-A: 不替换封面
		Sources     []string `json:"sources"`     // 参与搜索的数据源；留空用默认公开源
		WriteBack   *bool    `json:"writeBack"`   // 成功后写回原文件；未传时默认开启
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		body.Mode = "all"
		body.Lang = "en"
	}
	if body.Lang == "" {
		body.Lang = "en"
	}
	writeBack := true
	if body.WriteBack != nil {
		writeBack = *body.WriteBack
	}

	// Get all comics
	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	// 标记为「跳过元数据刮削」的书库不参与批量刮削：直接排除其内容。
	comicLibrary, _ := store.GetAllComicIDsAndLibraryIDs()
	skipLibraries, _ := store.GetScrapeSkippedLibraryIDs()
	filteredComics := make([]store.ComicIDFilename, 0, len(allComics))
	skippedByLibrary := 0
	for _, comic := range allComics {
		if skipLibraries[comicLibrary[comic.ID]] {
			skippedByLibrary++
			continue
		}
		filteredComics = append(filteredComics, comic)
	}
	allComics = filteredComics

	// If mode=missing, filter to only those without metadata
	var comics []store.ComicIDFilename
	if body.Mode == "missing" {
		for _, comic := range allComics {
			detail, _ := store.GetComicByID(comic.ID)
			if detail != nil && detail.MetadataSource == "" {
				comics = append(comics, comic)
			}
		}
	} else {
		comics = allComics
	}

	total := len(comics)

	// SSE headers
	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")
	c.Writer.Flush()

	sendSSE := func(data interface{}) {
		jsonData, _ := json.Marshal(data)
		fmt.Fprintf(c.Writer, "data: %s\n\n", string(jsonData))
		c.Writer.Flush()
	}

	sendSSE(gin.H{"type": "start", "total": total, "skippedByLibrary": skippedByLibrary})

	opts := service.BatchScrapeOptions{
		Lang:        body.Lang,
		Sources:     body.Sources,
		UpdateTitle: body.UpdateTitle,
		SkipCover:   body.SkipCover,
		WriteBack:   writeBack,
	}

	success := 0
	review := 0
	failed := 0

	for i, comic := range comics {
		outcome := service.ScrapeOne(comic.ID, comic.Title, comic.Filename, opts)
		sendSSE(scrapeProgressEvent(i+1, total, comic.ID, comic.Filename, outcome))

		switch outcome.Status {
		case "success":
			success++
		case "review":
			review++
		default:
			failed++
		}
	}

	sendSSE(gin.H{
		"type":             "complete",
		"total":            total,
		"success":          success,
		"review":           review,
		"failed":           failed,
		"skippedByLibrary": skippedByLibrary,
	})
}

// scrapeProgressEvent 把单本刮削结论转成前端消费的 SSE 进度事件。
func scrapeProgressEvent(current, total int, comicID, filename string, outcome service.BatchScrapeOutcome) gin.H {
	event := gin.H{
		"type":           "progress",
		"current":        current,
		"total":          total,
		"comicId":        comicID,
		"filename":       filename,
		"status":         outcome.Status,
		"reason":         outcome.Reason,
		"message":        outcome.Message,
		"source":         outcome.Source,
		"score":          outcome.Score,
		"matchTitle":     outcome.MatchTitle,
		"query":          outcome.Query,
		"writtenBack":    outcome.WrittenBack,
		"writeBackError": outcome.WriteBackError,
	}
	if len(outcome.Candidates) > 0 {
		event["candidates"] = outcome.Candidates
	}
	return event
}

// POST /api/metadata/translate-batch — SSE stream（多引擎支持）
func (h *MetadataHandler) TranslateBatch(c *gin.Context) {
	var body struct {
		TargetLang string                  `json:"targetLang"`
		Engine     service.TranslateEngine `json:"engine"`     // 可选，指定翻译引擎
		Fields     []string                `json:"fields"`     // 可选，勾选要翻译的项目
		LibraryIDs []string                `json:"libraryIds"` // 可选，限定书库；空=全部
	}
	if err := c.ShouldBindJSON(&body); err != nil || body.TargetLang == "" {
		c.JSON(400, gin.H{"error": "targetLang is required"})
		return
	}

	// 批次 ID：用于把本次每条记录串起来，前端可按批次回看。
	batchID := fmt.Sprintf("tr-%d", time.Now().UnixNano())
	// 书库过滤集合；空表示不过滤。
	libFilter := map[string]bool{}
	for _, id := range body.LibraryIDs {
		if id = strings.TrimSpace(id); id != "" {
			libFilter[id] = true
		}
	}
	filterByLibrary := len(libFilter) > 0
	// 落记录：每条翻译结果都写一条，失败不阻塞主流程。
	logResult := func(kind, targetID, title, status, reason, fromValue, toValue, engine, libraryID string) {
		_ = store.InsertMetadataTranslateLog(store.MetadataTranslateLog{
			BatchID: batchID, Kind: kind, TargetID: targetID, Title: title,
			Status: status, Reason: reason, FromValue: fromValue, ToValue: toValue,
			Engine: engine, LibraryID: libraryID,
		})
	}

	// selected 决定这次翻译哪些项目；未传 fields 时保持旧行为（全选）
	selected := map[string]bool{"title": true, "description": true, "genre": true, "series": true, "collection": true}
	if body.Fields != nil {
		selected = map[string]bool{}
		for _, field := range body.Fields {
			switch strings.ToLower(strings.TrimSpace(field)) {
			case "title":
				selected["title"] = true
			case "description":
				selected["description"] = true
			case "genre":
				selected["genre"] = true
			case "series", "seriesname", "series_name":
				selected["series"] = true
			case "collection", "collections", "group", "groupname", "group_name", "collection_name":
				selected["collection"] = true
			}
		}
		if len(selected) == 0 {
			c.JSON(400, gin.H{"error": "no translatable fields selected"})
			return
		}
	}

	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	// 书库过滤：只保留指定书库里的漫画。
	comicLibraryIDs := map[string]string{}
	if filterByLibrary {
		comicLibraryIDs, err = store.GetAllComicIDsAndLibraryIDs()
		if err != nil {
			c.JSON(500, gin.H{"error": "Failed to get comic libraries"})
			return
		}
		filtered := allComics[:0]
		for _, comic := range allComics {
			if libFilter[comicLibraryIDs[comic.ID]] {
				filtered = append(filtered, comic)
			}
		}
		allComics = filtered
	}

	// 合集名（ComicGroup）与作品元数据一起翻译：合集名就是书架上显示的分组标题
	// 合集表没有 libraryId，按书库过滤时直接跳过，避免误改其它书库的合集。
	allGroups, err := store.GetAllGroupsWithOptions(store.GroupListOptions{IncludeEmpty: true})
	if err != nil || filterByLibrary {
		allGroups = nil
	}

	// 系列名一起翻：书库卡片上显示的就是这个标题
	allSeries, err := store.GetSeriesForTranslation()
	if err != nil {
		allSeries = nil
	}
	if filterByLibrary {
		// 系列自带 libraryId，按选中书库过滤。
		filteredSeries := allSeries[:0]
		for _, s := range allSeries {
			if libFilter[s.LibraryID] {
				filteredSeries = append(filteredSeries, s)
			}
		}
		allSeries = filteredSeries
	}

	// 只勾了系列名/合集名时，作品那一段整段跳过，避免刷出几十条"跳过"
	hasComicFields := selected["title"] || selected["description"] || selected["genre"]
	comicCount := 0
	if hasComicFields {
		comicCount = len(allComics)
	}
	seriesCount := 0
	if selected["series"] {
		seriesCount = len(allSeries)
	}
	total := comicCount + seriesCount
	if selected["collection"] {
		total += len(allGroups)
	}

	// SSE headers
	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")
	c.Writer.Flush()

	sendSSE := func(data interface{}) {
		jsonData, _ := json.Marshal(data)
		fmt.Fprintf(c.Writer, "data: %s\n\n", string(jsonData))
		c.Writer.Flush()
		// 每条进度事件同步落一条翻译记录（成功/失败/跳过都记）。
		if m, ok := data.(gin.H); ok && m["type"] == "progress" {
			val := func(key string) string {
				if v, ok := m[key]; ok {
					if s, ok := v.(string); ok {
						return s
					}
				}
				return ""
			}
			kind := val("kind")
			if kind == "" {
				kind = "comic"
			}
			targetID := val("comicId")
			if targetID == "" {
				targetID = val("seriesId")
			}
			if targetID == "" {
				if v, ok := m["groupId"]; ok && v != nil {
					targetID = fmt.Sprintf("%v", v)
				}
			}
			status := val("status")
			if status == "" {
				status = "skipped"
			}
			reason := val("reason")
			if reason == "" {
				reason = val("error")
			}
			libraryID := val("libraryId")
			if libraryID == "" && kind == "comic" {
				libraryID = comicLibraryIDs[targetID]
			}
			logResult(kind, targetID, val("title"), status, reason,
				val("fromValue"), val("toValue"), val("engine"), libraryID)
		}
	}

	sendSSE(gin.H{"type": "start", "total": total})

	translated := 0
	skipped := 0
	failed := 0
	// 已经是目标语言而无需处理的条目单独计数，方便前端解释"为什么没变"
	alreadyTarget := 0
	noEngine := 0
	// 浏览器断开（点「取消任务」）要尽快停下：否则整库上万条会在后台继续翻完并写库。
	ctx := c.Request.Context()
	cancelled := false
	stopped := func() bool {
		if ctx.Err() != nil {
			cancelled = true
			return true
		}
		return false
	}

	percentOf := func(index int) int {
		if total <= 0 {
			return 100
		}
		value := (index + 1) * 100 / total
		if value > 100 {
			value = 100
		}
		return value
	}

	if hasComicFields {
		for i, comic := range allComics {
			if stopped() {
				break
			}
			percent := percentOf(i)
			label := comic.Title
			if label == "" {
				label = comic.Filename
			}

			detail, err := store.GetComicByID(comic.ID)
			if err != nil || detail == nil {
				sendSSE(gin.H{"type": "progress", "current": i + 1, "total": total, "percent": percent, "status": "skipped", "title": label, "reason": "not-found"})
				skipped++
				continue
			}

			// 构建待翻译字段（只取用户勾选的项目）
			fields := map[string]string{}
			if selected["title"] && detail.Title != "" {
				fields["title"] = detail.Title
			}
			if selected["description"] && detail.Description != "" {
				fields["description"] = detail.Description
			}
			if selected["genre"] && detail.Genre != "" {
				fields["genre"] = detail.Genre
			}

			if len(fields) == 0 {
				sendSSE(gin.H{"type": "progress", "current": i + 1, "total": total, "percent": percent, "status": "skipped", "title": label, "reason": "empty"})
				skipped++
				continue
			}

			// 使用多引擎翻译服务
			result, err := service.TranslateMetadataFieldsMultiEngine(fields, body.TargetLang, body.Engine)
			if err != nil {
				sendSSE(gin.H{
					"type": "progress", "current": i + 1, "total": total, "percent": percent,
					"status": "failed", "comicId": comic.ID, "title": label,
					"error": err.Error(),
				})
				failed++
				continue
			}

			if result == nil || len(result.Fields) == 0 {
				// 区分"本来就无需翻译"和"需要翻译但没引擎可用"，后者要让用户去配置
				if result != nil && result.Untranslated > 0 {
					noEngine++
					failed++
					sendSSE(gin.H{
						"type": "progress", "current": i + 1, "total": total, "percent": percent,
						"status": "failed", "comicId": comic.ID, "title": label,
						"reason": "engine-unavailable",
						"error":  "没有可用的翻译引擎，请在设置-站点配置-翻译引擎中配置或启用在线引擎",
					})
					continue
				}
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": i + 1, "total": total, "percent": percent,
					"status": "skipped", "comicId": comic.ID, "title": label,
					"reason": "already-target-language",
				})
				continue
			}

			updates := map[string]interface{}{}
			for k, v := range result.Fields {
				// 结果与原文一致时不要写库，避免无意义的更新时间变化
				if v != "" && v != fields[k] {
					updates[k] = v
				}
			}

			if len(updates) > 0 {
				_ = store.UpdateComicFields(comic.ID, updates)
				translated++
				fromJSON, _ := json.Marshal(fields)
				toJSON, _ := json.Marshal(updates)
				sendSSE(gin.H{
					"type": "progress", "current": i + 1, "total": total, "percent": percent,
					"status": "translated", "comicId": comic.ID, "title": label,
					"engine": string(result.Engine), "cached": result.Cached,
					"fromValue": string(fromJSON), "toValue": string(toJSON),
				})
			} else {
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": i + 1, "total": total, "percent": percent,
					"status": "skipped", "comicId": comic.ID, "title": label, "reason": "unchanged",
				})
			}
		}
	}

	if selected["series"] {
		for si, series := range allSeries {
			if stopped() {
				break
			}
			index := comicCount + si
			percent := percentOf(index)
			label := series.Title
			name := strings.TrimSpace(series.Title)
			if name == "" {
				sendSSE(gin.H{"type": "progress", "current": index + 1, "total": total, "percent": percent, "status": "skipped", "kind": "series", "seriesId": series.ID, "title": label, "reason": "empty"})
				skipped++
				continue
			}

			// [作者] 前缀属于专有名词，交给机器翻译只会被改坏，先剥出来、翻完再拼回
			prefix, bodyTitle := splitSeriesTitlePrefix(name)
			result, err := service.TranslateMetadataFieldsMultiEngine(map[string]string{"title": bodyTitle}, body.TargetLang, body.Engine)
			if err != nil {
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "failed", "kind": "series", "seriesId": series.ID, "title": label,
					"error": err.Error(),
				})
				failed++
				continue
			}

			if result == nil || len(result.Fields) == 0 {
				if result != nil && result.Untranslated > 0 {
					noEngine++
					failed++
					sendSSE(gin.H{
						"type": "progress", "current": index + 1, "total": total, "percent": percent,
						"status": "failed", "kind": "series", "seriesId": series.ID, "title": label,
						"reason": "engine-unavailable",
						"error":  "没有可用的翻译引擎，请在设置-站点配置-翻译引擎中配置或启用在线引擎",
					})
					continue
				}
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "skipped", "kind": "series", "seriesId": series.ID, "title": label,
					"reason": "already-target-language",
				})
				continue
			}

			translatedTitle := strings.TrimSpace(result.Fields["title"])
			if translatedTitle != "" && prefix != "" {
				translatedTitle = prefix + " " + translatedTitle
			}
			if translatedTitle == "" || translatedTitle == name {
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "skipped", "kind": "series", "seriesId": series.ID, "title": label, "reason": "unchanged",
				})
				continue
			}
			// 索引会按目录名重算系列标题，所以翻译结果必须同时锁定元数据，否则下次扫描会被冲掉
			locked := true
			if err := store.UpdateSeriesMetadata(series.ID, store.SeriesMetadataUpdate{Title: &translatedTitle, MetadataLocked: &locked}); err != nil {
				failed++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "failed", "kind": "series", "seriesId": series.ID, "title": label,
					"error": err.Error(),
				})
				continue
			}
			translated++
			sendSSE(gin.H{
				"type": "progress", "current": index + 1, "total": total, "percent": percent,
				"status": "translated", "kind": "series", "seriesId": series.ID, "title": label,
				"engine": string(result.Engine), "cached": result.Cached,
				"fromValue": name, "toValue": translatedTitle, "libraryId": series.LibraryID,
			})
		}
	}

	if selected["collection"] {
		for gi, group := range allGroups {
			if stopped() {
				break
			}
			index := comicCount + seriesCount + gi
			percent := percentOf(index)
			label := group.Name
			name := strings.TrimSpace(group.Name)
			if name == "" {
				sendSSE(gin.H{"type": "progress", "current": index + 1, "total": total, "percent": percent, "status": "skipped", "kind": "group", "groupId": group.ID, "title": label, "reason": "empty"})
				skipped++
				continue
			}

			result, err := service.TranslateMetadataFieldsMultiEngine(map[string]string{"title": name}, body.TargetLang, body.Engine)
			if err != nil {
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "failed", "kind": "group", "groupId": group.ID, "title": label,
					"error": err.Error(),
				})
				failed++
				continue
			}

			if result == nil || len(result.Fields) == 0 {
				if result != nil && result.Untranslated > 0 {
					noEngine++
					failed++
					sendSSE(gin.H{
						"type": "progress", "current": index + 1, "total": total, "percent": percent,
						"status": "failed", "kind": "group", "groupId": group.ID, "title": label,
						"reason": "engine-unavailable",
						"error":  "没有可用的翻译引擎，请在设置-站点配置-翻译引擎中配置或启用在线引擎",
					})
					continue
				}
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "skipped", "kind": "group", "groupId": group.ID, "title": label,
					"reason": "already-target-language",
				})
				continue
			}

			translatedName := strings.TrimSpace(result.Fields["title"])
			if translatedName == "" || translatedName == name {
				alreadyTarget++
				skipped++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "skipped", "kind": "group", "groupId": group.ID, "title": label, "reason": "unchanged",
				})
				continue
			}
			// 空封面参数只更新 name，shelfSortTitle 由数据库触发器同步
			if err := store.UpdateGroup(group.ID, translatedName, ""); err != nil {
				failed++
				sendSSE(gin.H{
					"type": "progress", "current": index + 1, "total": total, "percent": percent,
					"status": "failed", "kind": "group", "groupId": group.ID, "title": label,
					"error": err.Error(),
				})
				continue
			}
			translated++
			sendSSE(gin.H{
				"type": "progress", "current": index + 1, "total": total, "percent": percent,
				"status": "translated", "kind": "group", "groupId": group.ID, "title": label,
				"engine": string(result.Engine), "cached": result.Cached,
				"fromValue": name, "toValue": translatedName,
			})
		}
	}

	sendSSE(gin.H{
		"type":              "done",
		"batchId":           batchID,
		"total":             total,
		"translated":        translated,
		"skipped":           skipped,
		"failed":            failed,
		"alreadyTarget":     alreadyTarget,
		"engineUnavailable": noEngine,
		"cancelled":         cancelled,
		"percent":           100,
	})
}

// splitSeriesTitlePrefix 拆出「[作者] 系列名」里的方括号前缀。
// 前缀原样保留，只把系列名本体交给翻译引擎。
func splitSeriesTitlePrefix(title string) (string, string) {
	trimmed := strings.TrimSpace(title)
	if !strings.HasPrefix(trimmed, "[") {
		return "", trimmed
	}
	closing := strings.Index(trimmed, "]")
	if closing <= 1 {
		return "", trimmed
	}
	prefix := strings.TrimSpace(trimmed[:closing+1])
	body := strings.TrimSpace(trimmed[closing+1:])
	if body == "" {
		return "", trimmed
	}
	return prefix, body
}

// GET /api/metadata/providers — 可用于刮削的数据源列表
func (h *MetadataHandler) Providers(c *gin.Context) {
	c.JSON(200, gin.H{"providers": service.ListMetadataProviders()})
}

// GET /api/metadata/stats — 元数据统计概览
func (h *MetadataHandler) Stats(c *gin.Context) {
	allComics, err := store.GetAllComicIDsAndFilenames()
	if err != nil {
		c.JSON(500, gin.H{"error": "Failed to get comics"})
		return
	}

	// 「跳过元数据刮削」的书库不计入待刮削统计，避免统计口径与批量任务不一致。
	comicLibrary, _ := store.GetAllComicIDsAndLibraryIDs()
	skipLibraries, _ := store.GetScrapeSkippedLibraryIDs()

	total := 0
	withMeta := 0
	missing := 0
	skippedByLibrary := 0

	for _, comic := range allComics {
		if skipLibraries[comicLibrary[comic.ID]] {
			skippedByLibrary++
			continue
		}
		total++
		detail, _ := store.GetComicByID(comic.ID)
		if detail != nil && detail.MetadataSource != "" {
			withMeta++
		} else {
			missing++
		}
	}

	c.JSON(200, gin.H{
		"total":            total,
		"withMetadata":     withMeta,
		"missing":          missing,
		"skippedByLibrary": skippedByLibrary,
	})
}
