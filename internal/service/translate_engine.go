package service

import (
	"crypto/md5"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"log"
	"math"
	"math/rand"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// ============================================================
// 翻译引擎类型定义
// ============================================================

// TranslateEngine 翻译引擎标识
type TranslateEngine string

const (
	EngineAI     TranslateEngine = "ai"     // Cloud LLM (原有)
	EngineGoogle TranslateEngine = "google" // Google Translate
	EngineBaidu  TranslateEngine = "baidu"  // 百度翻译
	EngineDeepL  TranslateEngine = "deepl"  // DeepL
	EngineLocal  TranslateEngine = "local"  // 本地词典 (离线)
)

// TranslateConfig 翻译配置
type TranslateConfig struct {
	// 首选引擎（用户偏好）
	PreferredEngine TranslateEngine `json:"preferredEngine"`
	// 引擎优先级列表（自动切换顺序）
	EnginePriority []TranslateEngine `json:"enginePriority"`
	// 是否启用翻译缓存
	EnableCache bool `json:"enableCache"`
	// 缓存过期时间（天），0=永不过期
	CacheExpireDays int `json:"cacheExpireDays"`
	// 最大并发翻译数
	MaxConcurrency int `json:"maxConcurrency"`
	// 每个引擎的API配置
	GoogleAPIKey string `json:"googleApiKey,omitempty"`
	BaiduAppID   string `json:"baiduAppId,omitempty"`
	BaiduSecret  string `json:"baiduSecret,omitempty"`
	DeepLAPIKey  string `json:"deeplApiKey,omitempty"`
	DeepLFreeAPI bool   `json:"deeplFreeApi"` // 是否使用 DeepL Free API
	// 已经是目标语言的字段直接跳过（nil 视为开启）
	SkipSameLanguage *bool `json:"skipSameLanguage,omitempty"`
	// 翻译缓存最大条目数，0 表示使用默认上限
	CacheMaxEntries int `json:"cacheMaxEntries"`
}

// IsSkipSameLanguage 是否跳过与目标语言一致的字段，默认开启。
func (c TranslateConfig) IsSkipSameLanguage() bool {
	if c.SkipSameLanguage == nil {
		return true
	}
	return *c.SkipSameLanguage
}

// TranslateResult 翻译结果
type TranslateResult struct {
	Text       string          `json:"text"`
	Engine     TranslateEngine `json:"engine"`
	FromCache  bool            `json:"fromCache"`
	Skipped    bool            `json:"skipped,omitempty"` // 已与目标语言一致，未调用引擎
	SourceLang string          `json:"sourceLang,omitempty"`
}

// TranslateFieldsResult 批量字段翻译结果
type TranslateFieldsResult struct {
	Fields map[string]string `json:"fields"`
	Engine TranslateEngine   `json:"engine"`
	Cached bool              `json:"cached"`
	// 因已是目标语言而跳过的字段数
	Skipped int `json:"skipped"`
	// 需要翻译但没有任何引擎能处理（通常是没配置在线引擎）的字段数
	Untranslated int `json:"untranslated"`
}

// ============================================================
// 翻译缓存
// ============================================================

type translateCacheEntry struct {
	Text       string    `json:"text"`
	Engine     string    `json:"engine"`
	TargetLang string    `json:"targetLang"`
	Result     string    `json:"result"`
	CreatedAt  time.Time `json:"createdAt"`
}

const (
	defaultCacheMaxEntries = 20000
	cacheFlushInterval     = 1500 * time.Millisecond
)

var (
	translateCache    = map[string]*translateCacheEntry{}
	translateCacheMu  sync.RWMutex
	cacheLoaded       bool
	cacheFlushPending bool
	cacheFlushTimer   *time.Timer
	cacheFlushMu      sync.Mutex
	cacheWrites       int
)

func translateCacheKey(text, targetLang string) string {
	h := sha256.Sum256([]byte(text + "|" + targetLang))
	return hex.EncodeToString(h[:16])
}

func translateCachePath() string {
	return filepath.Join(config.DataDir(), "translate-cache.json")
}

func loadTranslateCache() {
	translateCacheMu.Lock()
	defer translateCacheMu.Unlock()
	if cacheLoaded {
		return
	}
	cacheLoaded = true

	data, err := os.ReadFile(translateCachePath())
	if err != nil {
		return
	}
	var entries map[string]*translateCacheEntry
	if err := json.Unmarshal(data, &entries); err != nil || entries == nil {
		// 文件损坏时直接丢弃重建，避免每次启动都解析失败
		return
	}

	cfg := LoadTranslateConfig()
	var maxAge time.Duration
	if cfg.CacheExpireDays > 0 {
		maxAge = time.Duration(cfg.CacheExpireDays) * 24 * time.Hour
	}
	cleaned := make(map[string]*translateCacheEntry, len(entries))
	for key, entry := range entries {
		if entry == nil || entry.Result == "" {
			continue
		}
		if entry.CreatedAt.IsZero() {
			entry.CreatedAt = time.Now()
		}
		if maxAge > 0 && time.Since(entry.CreatedAt) > maxAge {
			continue
		}
		cleaned[key] = entry
	}
	translateCache = cleaned
}

// markCacheDirty 把落盘操作合并成一个延迟写入，避免批量翻译时每条记录都全量写文件。
func markCacheDirty() {
	cacheFlushMu.Lock()
	cacheFlushPending = true
	cacheWrites++
	// 累积到一定量时立刻落盘，防止进程被强杀时丢失过多结果
	flushNow := cacheWrites >= 64
	cacheFlushMu.Unlock()

	if flushNow {
		flushTranslateCache()
		return
	}
	scheduleCacheFlush()
}

func scheduleCacheFlush() {
	cacheFlushMu.Lock()
	if cacheFlushTimer == nil {
		cacheFlushTimer = time.AfterFunc(cacheFlushInterval, func() {
			cacheFlushMu.Lock()
			cacheFlushTimer = nil
			cacheFlushMu.Unlock()
			flushTranslateCache()
		})
	}
	cacheFlushMu.Unlock()
}

// FlushTranslateCache 立即把内存中的缓存写入磁盘（定期任务与进程退出前调用）。
func flushTranslateCache() {
	cacheFlushMu.Lock()
	if !cacheFlushPending {
		cacheFlushMu.Unlock()
		return
	}
	cacheFlushPending = false
	cacheWrites = 0
	cacheFlushMu.Unlock()

	translateCacheMu.RLock()
	snapshot := make(map[string]*translateCacheEntry, len(translateCache))
	for key, entry := range translateCache {
		snapshot[key] = entry
	}
	translateCacheMu.RUnlock()

	data, err := json.Marshal(snapshot)
	if err != nil {
		return
	}
	dir := filepath.Dir(translateCachePath())
	_ = os.MkdirAll(dir, 0755)
	// 先写临时文件再原子替换，避免写到一半被读取到半截 JSON
	tmp := translateCachePath() + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		return
	}
	if err := os.Rename(tmp, translateCachePath()); err != nil {
		_ = os.Remove(tmp)
	}
}

func pruneTranslateCacheLocked(maxEntries int, expireDays int) {
	if maxEntries <= 0 {
		maxEntries = defaultCacheMaxEntries
	}
	if len(translateCache) <= maxEntries {
		return
	}
	type cacheAge struct {
		key string
		at  time.Time
	}
	ages := make([]cacheAge, 0, len(translateCache))
	for key, entry := range translateCache {
		ages = append(ages, cacheAge{key: key, at: entry.CreatedAt})
	}
	sort.Slice(ages, func(i, j int) bool { return ages[i].at.Before(ages[j].at) })
	for i := 0; i < len(ages)-maxEntries; i++ {
		delete(translateCache, ages[i].key)
	}
}

// getCachedTranslation 读取缓存。requireQuality 为 true 时忽略此前由本地词典
// 兜底产生的低质量结果，让用户切换到高质量引擎后能够真正重译。
func getCachedTranslation(text, targetLang string, expireDays int, requireQuality bool) *translateCacheEntry {
	loadTranslateCache()
	translateCacheMu.RLock()
	defer translateCacheMu.RUnlock()

	entry, ok := translateCache[translateCacheKey(text, targetLang)]
	if !ok || entry == nil || entry.Result == "" {
		return nil
	}
	if expireDays > 0 && time.Since(entry.CreatedAt) > time.Duration(expireDays)*24*time.Hour {
		return nil
	}
	if requireQuality && entry.Engine == string(EngineLocal) {
		return nil
	}
	return entry
}

func setCachedTranslation(text, targetLang, result, engine string) {
	if strings.TrimSpace(result) == "" || result == text {
		return
	}
	loadTranslateCache()
	cfg := LoadTranslateConfig()

	translateCacheMu.Lock()
	translateCache[translateCacheKey(text, targetLang)] = &translateCacheEntry{
		Text:       text,
		Engine:     engine,
		TargetLang: targetLang,
		Result:     result,
		CreatedAt:  time.Now(),
	}
	pruneTranslateCacheLocked(cfg.CacheMaxEntries, cfg.CacheExpireDays)
	translateCacheMu.Unlock()

	markCacheDirty()
}

// ClearTranslateCache 清空翻译缓存
func ClearTranslateCache() {
	translateCacheMu.Lock()
	translateCache = map[string]*translateCacheEntry{}
	translateCacheMu.Unlock()

	cacheFlushMu.Lock()
	cacheFlushPending = false
	cacheWrites = 0
	if cacheFlushTimer != nil {
		cacheFlushTimer.Stop()
		cacheFlushTimer = nil
	}
	cacheFlushMu.Unlock()

	_ = os.Remove(translateCachePath())
	_ = os.Remove(translateCachePath() + ".tmp")
}

// GetTranslateCacheStats 获取缓存统计信息
func GetTranslateCacheStats() map[string]interface{} {
	loadTranslateCache()
	translateCacheMu.RLock()
	defer translateCacheMu.RUnlock()

	engineCounts := map[string]int{}
	var oldest time.Time
	for _, entry := range translateCache {
		engineCounts[entry.Engine]++
		if oldest.IsZero() || entry.CreatedAt.Before(oldest) {
			oldest = entry.CreatedAt
		}
	}
	fileSize := int64(0)
	if info, err := os.Stat(translateCachePath()); err == nil {
		fileSize = info.Size()
	}
	stats := map[string]interface{}{
		"totalEntries":  len(translateCache),
		"engineCounts":  engineCounts,
		"fileSizeBytes": fileSize,
	}
	if !oldest.IsZero() {
		stats["oldestCreatedAt"] = oldest
	}
	return stats
}

// ============================================================
// 语言与字符体系判定
// ============================================================

func isKanaRune(r rune) bool {
	return (r >= 0x3040 && r <= 0x309F) || (r >= 0x30A0 && r <= 0x30FF) || (r >= 0x31F0 && r <= 0x31FF)
}

func isLatinLetter(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
		(r >= 0xC0 && r <= 0x24F) || (r >= 0x370 && r <= 0x3FF) || (r >= 0x400 && r <= 0x4FF)
}

// DetectScript 粗略判断文本的主要语言，返回 zh / ja / latin / unknown。
// 比"是否包含汉字"更可靠：日文标题里的汉字不会被误判成中文。
func DetectScript(text string) string {
	var han, kana, latin int
	for _, r := range text {
		switch {
		case isKanaRune(r):
			kana++
		case unicode.Is(unicode.Han, r):
			han++
		case isLatinLetter(r):
			latin++
		}
	}

	if kana > 0 {
		// 只要出现假名就基本可判定为日文：日文汉字同样落在 Han 区间，
		// 仅凭"是否含汉字"会把「進撃の巨人」误当成中文而跳过翻译。
		// 例外：中文标题里夹了个别日文假名（假名占比极低），仍按中文处理。
		if han >= 6 && han >= kana*5 {
			return "zh"
		}
		return "ja"
	}
	if han == 0 && latin == 0 {
		return "unknown"
	}
	if han > 0 && latin == 0 {
		return "zh"
	}
	if han > 0 {
		if han*2 >= latin {
			return "zh"
		}
		return "unknown"
	}
	return "latin"
}

// NeedsTranslation 判断文本是否真的需要翻译到目标语言，避免"中译中"。
func NeedsTranslation(text, targetLang string) bool {
	return needsTranslationWithPolicy(text, targetLang, LoadTranslateConfig().IsSkipSameLanguage())
}

func needsTranslationWithPolicy(text, targetLang string, skipSameLanguage bool) bool {
	if strings.TrimSpace(text) == "" {
		return false
	}
	if !skipSameLanguage {
		return true
	}
	script := DetectScript(text)
	switch {
	case strings.HasPrefix(targetLang, "zh"):
		return script == "ja" || script == "latin"
	case strings.HasPrefix(targetLang, "en"):
		return script == "zh" || script == "ja"
	default:
		return script != "unknown"
	}
}

// ============================================================
// 翻译配置管理
// ============================================================

var (
	translateConfigCache   *TranslateConfig
	translateConfigCacheMu sync.RWMutex
)

func translateConfigPath() string {
	return filepath.Join(config.DataDir(), "translate-config.json")
}

// LoadTranslateConfig 加载翻译配置
func LoadTranslateConfig() TranslateConfig {
	translateConfigCacheMu.RLock()
	if translateConfigCache != nil {
		defer translateConfigCacheMu.RUnlock()
		return *translateConfigCache
	}
	translateConfigCacheMu.RUnlock()

	translateConfigCacheMu.Lock()
	defer translateConfigCacheMu.Unlock()

	cfg := defaultTranslateConfig()
	data, err := os.ReadFile(translateConfigPath())
	if err == nil {
		_ = json.Unmarshal(data, &cfg)
	}
	// 确保有默认值
	if len(cfg.EnginePriority) == 0 {
		cfg.EnginePriority = defaultTranslateConfig().EnginePriority
	}
	if cfg.MaxConcurrency <= 0 {
		cfg.MaxConcurrency = 3
	}
	if cfg.CacheMaxEntries <= 0 {
		cfg.CacheMaxEntries = defaultCacheMaxEntries
	}
	translateConfigCache = &cfg
	return cfg
}

// SaveTranslateConfig 保存翻译配置
func SaveTranslateConfig(cfg *TranslateConfig) error {
	if len(cfg.EnginePriority) == 0 {
		cfg.EnginePriority = defaultTranslateConfig().EnginePriority
	}
	if cfg.MaxConcurrency <= 0 {
		cfg.MaxConcurrency = 3
	}
	if cfg.CacheMaxEntries <= 0 {
		cfg.CacheMaxEntries = defaultCacheMaxEntries
	}
	dir := filepath.Dir(translateConfigPath())
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	translateConfigCacheMu.Lock()
	translateConfigCache = cfg
	translateConfigCacheMu.Unlock()
	return os.WriteFile(translateConfigPath(), data, 0644)
}

func defaultTranslateConfig() TranslateConfig {
	skipSame := true
	return TranslateConfig{
		PreferredEngine:  EngineLocal,
		EnginePriority:   []TranslateEngine{EngineLocal, EngineGoogle, EngineBaidu, EngineDeepL, EngineAI},
		EnableCache:      true,
		CacheExpireDays:  0, // 永不过期
		MaxConcurrency:   3,
		CacheMaxEntries:  defaultCacheMaxEntries,
		SkipSameLanguage: &skipSame,
	}
}

// GetAvailableEngines 获取当前可用的翻译引擎列表（已配置API Key的）
func GetAvailableEngines() []map[string]interface{} {
	cfg := LoadTranslateConfig()
	aiCfg := LoadAIConfig()

	engines := []map[string]interface{}{
		{
			"id":          string(EngineLocal),
			"name":        "本地词典",
			"description": "内置英中双向标签词典，速度最快，无需API Key",
			"available":   true,
			"speed":       "instant",
			"quality":     "medium",
			"needsKey":    false,
		},
	}

	// Google Translate
	engines = append(engines, map[string]interface{}{
		"id":          string(EngineGoogle),
		"name":        "Google Translate",
		"description": "Google 翻译API，速度快质量高",
		"available":   cfg.GoogleAPIKey != "",
		"speed":       "fast",
		"quality":     "high",
		"needsKey":    true,
		"configured":  cfg.GoogleAPIKey != "",
	})

	// 百度翻译
	engines = append(engines, map[string]interface{}{
		"id":          string(EngineBaidu),
		"name":        "百度翻译",
		"description": "百度翻译API，国内访问快，支持免费额度",
		"available":   cfg.BaiduAppID != "" && cfg.BaiduSecret != "",
		"speed":       "fast",
		"quality":     "high",
		"needsKey":    true,
		"configured":  cfg.BaiduAppID != "" && cfg.BaiduSecret != "",
	})

	// DeepL
	engines = append(engines, map[string]interface{}{
		"id":          string(EngineDeepL),
		"name":        "DeepL",
		"description": "DeepL翻译，翻译质量顶级，支持Free API",
		"available":   cfg.DeepLAPIKey != "",
		"speed":       "fast",
		"quality":     "highest",
		"needsKey":    true,
		"configured":  cfg.DeepLAPIKey != "",
	})

	// AI (Cloud LLM)
	engines = append(engines, map[string]interface{}{
		"id":          string(EngineAI),
		"name":        "AI 翻译",
		"description": "使用Cloud LLM翻译，最灵活但速度较慢",
		"available":   aiCfg.EnableCloudAI && aiCfg.CloudAPIKey != "",
		"speed":       "slow",
		"quality":     "high",
		"needsKey":    true,
		"configured":  aiCfg.EnableCloudAI && aiCfg.CloudAPIKey != "",
	})

	// 标注临时熔断状态，便于前端提示"该引擎刚刚连续失败"
	for _, item := range engines {
		id, _ := item["id"].(string)
		item["suspended"] = engineSuspended(TranslateEngine(id))
	}

	return engines
}

// ============================================================
// 核心翻译函数
// ============================================================

// TranslateText 翻译单个文本（自动选择引擎，支持缓存和降级）
func TranslateText(text, targetLang string, preferredEngine TranslateEngine) (*TranslateResult, error) {
	if strings.TrimSpace(text) == "" {
		return &TranslateResult{Text: ""}, nil
	}

	cfg := LoadTranslateConfig()
	script := DetectScript(text)

	// 1. 已经是目标语言：直接返回原文，避免"中译中"糟蹋数据
	if !NeedsTranslation(text, targetLang) {
		return &TranslateResult{Text: text, Engine: EngineLocal, Skipped: true, SourceLang: script}, nil
	}

	// 2. 确定引擎优先级
	engines := buildEnginePriority(cfg, preferredEngine)
	requireQuality := hasUsableRemoteEngine(cfg, engines)

	// 3. 先查缓存
	if cfg.EnableCache {
		if cached := getCachedTranslation(text, targetLang, cfg.CacheExpireDays, requireQuality); cached != nil {
			return &TranslateResult{
				Text:       cached.Result,
				Engine:     TranslateEngine(cached.Engine),
				FromCache:  true,
				SourceLang: script,
			}, nil
		}
	}

	// 4. 按优先级尝试各引擎
	var lastErr error
	for _, engine := range engines {
		if !engineUsable(cfg, engine) {
			continue
		}

		result, err := callTranslateEngine(cfg, engine, text, targetLang)
		if err != nil {
			// 本地词典没收录不算故障，继续往后找远程引擎
			if errors.Is(err, errLocalDictionaryMiss) {
				continue
			}
			log.Printf("[Translate] Engine %s failed: %v", engine, err)
			lastErr = err
			continue
		}

		if cfg.EnableCache && result != "" {
			setCachedTranslation(text, targetLang, result, string(engine))
		}

		return &TranslateResult{
			Text:       result,
			Engine:     engine,
			SourceLang: script,
		}, nil
	}

	if lastErr != nil {
		return nil, fmt.Errorf("all translation engines failed, last error: %w", lastErr)
	}
	return nil, fmt.Errorf("no available translation engine")
}

// TranslateMetadataFieldsMultiEngine 多引擎翻译元数据字段（替代原有的AI-only翻译）
func TranslateMetadataFieldsMultiEngine(fields map[string]string, targetLang string, preferredEngine TranslateEngine) (*TranslateFieldsResult, error) {
	if len(fields) == 0 {
		return nil, nil
	}

	cfg := LoadTranslateConfig()

	// 1. 过滤：已是目标语言 / 空值 / 纯符号的字段一律不动
	pending := map[string]string{}
	for key, value := range fields {
		value = strings.TrimSpace(value)
		if value == "" {
			continue
		}
		if !NeedsTranslation(value, targetLang) {
			continue
		}
		pending[key] = value
	}

	result := &TranslateFieldsResult{
		Fields:  map[string]string{},
		Skipped: len(fields) - len(pending),
	}
	if len(pending) == 0 {
		result.Engine = EngineLocal
		return result, nil
	}

	engines := buildEnginePriority(cfg, preferredEngine)
	requireQuality := hasUsableRemoteEngine(cfg, engines)

	// 2. 缓存命中
	if cfg.EnableCache {
		for key, value := range pending {
			entry := getCachedTranslation(value, targetLang, cfg.CacheExpireDays, requireQuality)
			if entry == nil {
				continue
			}
			result.Fields[key] = entry.Result
			result.Engine = TranslateEngine(entry.Engine)
			result.Cached = true
			delete(pending, key)
		}
		if len(pending) == 0 {
			return result, nil
		}
	}

	// 3. 本地词典兜底（类型标签命中率最高，先本地省一次请求）
	for key, value := range pending {
		translated, ok := localTranslateStrict(value, targetLang)
		if !ok {
			continue
		}
		result.Fields[key] = translated
		delete(pending, key)
		if cfg.EnableCache {
			setCachedTranslation(value, targetLang, translated, string(EngineLocal))
		}
	}
	if len(pending) == 0 {
		if result.Engine == "" {
			result.Engine = EngineLocal
		}
		return result, nil
	}

	// 4. 远程引擎（整批字段一次请求，失败再逐字段回退）
	var lastErr error
	for _, engine := range engines {
		if engine == EngineLocal || !engineUsable(cfg, engine) {
			continue
		}

		translated, err := translateFieldsWithEngine(cfg, engine, pending, targetLang)
		if err != nil && len(translated) == 0 {
			log.Printf("[Translate] Engine %s failed for fields: %v", engine, err)
			lastErr = err
			continue
		}
		if len(translated) == 0 {
			continue
		}

		for key, value := range translated {
			if value == "" {
				continue
			}
			result.Fields[key] = value
			if original, ok := pending[key]; ok {
				if cfg.EnableCache {
					setCachedTranslation(original, targetLang, value, string(engine))
				}
				delete(pending, key)
			}
		}
		result.Engine = engine
		return result, nil
	}

	// 5. 全部失败：有多少本地/缓存结果就返回多少，不整体报错
	result.Untranslated = len(pending)
	if len(result.Fields) > 0 {
		if result.Engine == "" {
			result.Engine = EngineLocal
		}
		return result, nil
	}
	if lastErr != nil {
		return nil, fmt.Errorf("all translation engines failed, last error: %w", lastErr)
	}
	return result, nil
}

// TranslateFieldsConcurrent 并发翻译多个字段（用于批量翻译场景）
func TranslateFieldsConcurrent(items []map[string]string, targetLang string, preferredEngine TranslateEngine, concurrency int) []map[string]string {
	if concurrency <= 0 {
		concurrency = 3
	}

	results := make([]map[string]string, len(items))
	sem := make(chan struct{}, concurrency)
	var wg sync.WaitGroup

	for i, fields := range items {
		wg.Add(1)
		go func(idx int, f map[string]string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()

			res, err := TranslateMetadataFieldsMultiEngine(f, targetLang, preferredEngine)
			if err != nil || res == nil {
				results[idx] = nil
			} else {
				results[idx] = res.Fields
			}
		}(i, fields)
	}

	wg.Wait()
	return results
}

// ============================================================
// 引擎优先级与可用性
// ============================================================

func buildEnginePriority(cfg TranslateConfig, preferred TranslateEngine) []TranslateEngine {
	if preferred == "" {
		preferred = cfg.PreferredEngine
	}
	if preferred == "auto" {
		preferred = ""
	}
	if preferred == "" {
		// 未指定引擎时按历史成功率与延迟挑一个
		preferred = SmartSelectEngine()
	}

	var engines []TranslateEngine

	// 首选引擎放最前面
	if preferred != "" {
		engines = append(engines, preferred)
	}

	// 按配置的优先级追加其余引擎
	for _, e := range cfg.EnginePriority {
		if e != preferred {
			engines = append(engines, e)
		}
	}

	// 确保所有引擎都在列表中
	allEngines := []TranslateEngine{EngineLocal, EngineGoogle, EngineBaidu, EngineDeepL, EngineAI}
	for _, e := range allEngines {
		found := false
		for _, existing := range engines {
			if existing == e {
				found = true
				break
			}
		}
		if !found {
			engines = append(engines, e)
		}
	}

	return engines
}

func isEngineAvailable(cfg TranslateConfig, engine TranslateEngine) bool {
	switch engine {
	case EngineLocal:
		return true
	case EngineGoogle:
		return cfg.GoogleAPIKey != ""
	case EngineBaidu:
		return cfg.BaiduAppID != "" && cfg.BaiduSecret != ""
	case EngineDeepL:
		return cfg.DeepLAPIKey != ""
	case EngineAI:
		aiCfg := LoadAIConfig()
		return aiCfg.EnableCloudAI && aiCfg.CloudAPIKey != ""
	}
	return false
}

// engineUsable 在 isEngineAvailable 的基础上叠加临时熔断：
// 连续失败的引擎在冷却期内直接跳过，避免每次翻译都先撞一个会超时的死引擎。
func engineUsable(cfg TranslateConfig, engine TranslateEngine) bool {
	if !isEngineAvailable(cfg, engine) {
		return false
	}
	if engine == EngineLocal {
		return true
	}
	return !engineSuspended(engine)
}

// hasUsableRemoteEngine 是否存在可用的远程引擎（决定缓存是否要忽略本地低质量结果）。
func hasUsableRemoteEngine(cfg TranslateConfig, engines []TranslateEngine) bool {
	for _, engine := range engines {
		if engine == EngineLocal {
			continue
		}
		if engineUsable(cfg, engine) {
			return true
		}
	}
	return false
}

// ============================================================
// 各翻译引擎实现
// ============================================================

var (
	// errLocalDictionaryMiss 本地词典没有收录，属于正常的"未命中"而不是引擎故障
	errLocalDictionaryMiss = errors.New("local dictionary miss")
	// errBatchUnsupported 该引擎不支持一次请求翻译多条文本
	errBatchUnsupported = errors.New("batch translation unsupported")
)

// callTranslateEngine 统一记录调用耗时与成败，供健康度统计和熔断使用。
func callTranslateEngine(cfg TranslateConfig, engine TranslateEngine, text, targetLang string) (string, error) {
	start := time.Now()
	result, err := invokeTranslateEngine(cfg, engine, text, targetLang)
	if err != nil {
		if !errors.Is(err, errLocalDictionaryMiss) {
			recordEngineFailure(engine)
		}
		return "", err
	}
	if strings.TrimSpace(result) == "" {
		recordEngineFailure(engine)
		return "", fmt.Errorf("%s returned empty result", engine)
	}
	recordEngineSuccess(engine, time.Since(start))
	return result, nil
}

func invokeTranslateEngine(cfg TranslateConfig, engine TranslateEngine, text, targetLang string) (string, error) {
	switch engine {
	case EngineLocal:
		return translateWithLocal(text, targetLang)
	case EngineGoogle:
		return translateWithGoogle(cfg.GoogleAPIKey, text, targetLang)
	case EngineBaidu:
		return translateWithBaidu(cfg.BaiduAppID, cfg.BaiduSecret, text, targetLang)
	case EngineDeepL:
		return translateWithDeepL(cfg.DeepLAPIKey, cfg.DeepLFreeAPI, text, targetLang)
	case EngineAI:
		return translateWithAI(text, targetLang)
	}
	return "", fmt.Errorf("unknown engine: %s", engine)
}

// translateFieldsWithEngine 翻译一组字段。远程引擎优先合并成一次请求，
// 批量失败或结果条数对不上时再退回逐字段，兼顾速度与容错。
func translateFieldsWithEngine(cfg TranslateConfig, engine TranslateEngine, fields map[string]string, targetLang string) (map[string]string, error) {
	if len(fields) == 0 {
		return map[string]string{}, nil
	}

	if engine == EngineLocal {
		out := map[string]string{}
		for key, value := range fields {
			if translated, ok := localTranslateStrict(value, targetLang); ok {
				out[key] = translated
			}
		}
		return out, nil
	}

	if engine == EngineAI {
		start := time.Now()
		out, err := TranslateMetadataFields(LoadAIConfig(), fields, targetLang)
		if err != nil {
			recordEngineFailure(engine)
			return nil, err
		}
		recordEngineSuccess(engine, time.Since(start))
		return out, nil
	}

	keys := make([]string, 0, len(fields))
	texts := make([]string, 0, len(fields))
	for key, value := range fields {
		keys = append(keys, key)
		texts = append(texts, value)
	}

	start := time.Now()
	results, batchErr := translateBatchWithEngine(cfg, engine, texts, targetLang)
	if batchErr == nil && len(results) == len(texts) {
		recordEngineSuccess(engine, time.Since(start))
		out := map[string]string{}
		for i, key := range keys {
			if value := strings.TrimSpace(results[i]); value != "" {
				out[key] = value
			}
		}
		return out, nil
	}

	out := map[string]string{}
	for i, key := range keys {
		translated, err := invokeTranslateEngine(cfg, engine, texts[i], targetLang)
		if err != nil {
			recordEngineFailure(engine)
			return nil, err
		}
		if value := strings.TrimSpace(translated); value != "" {
			out[key] = value
		}
	}
	recordEngineSuccess(engine, time.Since(start))
	return out, nil
}

func translateBatchWithEngine(cfg TranslateConfig, engine TranslateEngine, texts []string, targetLang string) ([]string, error) {
	switch engine {
	case EngineGoogle:
		return translateBatchGoogle(cfg.GoogleAPIKey, texts, targetLang)
	case EngineBaidu:
		return translateBatchBaidu(cfg.BaiduAppID, cfg.BaiduSecret, texts, targetLang)
	case EngineDeepL:
		return translateBatchDeepL(cfg.DeepLAPIKey, cfg.DeepLFreeAPI, texts, targetLang)
	}
	return nil, errBatchUnsupported
}

// collapseNewlines 把多行文本压成单行，百度翻译用换行分隔多条文本时必需。
func collapseNewlines(text string) string {
	replaced := strings.NewReplacer("\r\n", " ", "\n", " ", "\r", " ", "\t", " ")
	return strings.Join(strings.Fields(replaced.Replace(text)), " ")
}

// ---- 本地词典翻译 ----

// localTranslateStrict 只用本地词典翻译，未命中时返回 ok=false。
func localTranslateStrict(text, targetLang string) (string, bool) {
	// 先按 genre 格式（逗号分隔的标签列表）整体翻译
	if translated := TranslateGenre(text, targetLang); translated != text {
		return translated, true
	}
	// 再按单个标签查词典
	if translated := translateTagLocal(text, targetLang); translated != "" {
		return translated, true
	}
	return "", false
}

func translateWithLocal(text, targetLang string) (string, error) {
	if translated, ok := localTranslateStrict(text, targetLang); ok {
		return translated, nil
	}
	return "", errLocalDictionaryMiss
}

// ---- Google Translate ----

func googleTargetLang(targetLang string) string {
	if strings.HasPrefix(targetLang, "zh") {
		return "zh-CN"
	}
	if targetLang == "" {
		return "en"
	}
	return targetLang
}

func translateWithGoogle(apiKey, text, targetLang string) (string, error) {
	results, err := translateBatchGoogle(apiKey, []string{text}, targetLang)
	if err != nil {
		return "", err
	}
	if len(results) == 0 {
		return "", fmt.Errorf("google translate returned empty result")
	}
	return results[0], nil
}

// translateBatchGoogle 一次请求翻译多条文本（v2 接口支持重复 q 参数，结果按顺序返回）
func translateBatchGoogle(apiKey string, texts []string, targetLang string) ([]string, error) {
	if apiKey == "" {
		return nil, fmt.Errorf("google API key not configured")
	}
	if len(texts) == 0 {
		return nil, nil
	}

	apiURL := fmt.Sprintf("https://translation.googleapis.com/language/translate/v2?key=%s", url.QueryEscape(apiKey))

	payload := url.Values{}
	for _, item := range texts {
		payload.Add("q", item)
	}
	payload.Set("target", googleTargetLang(targetLang))
	payload.Set("format", "text")

	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.PostForm(apiURL, payload)
	if err != nil {
		return nil, fmt.Errorf("google translate request failed: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read google response failed: %w", err)
	}
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("google translate API error %d: %s", resp.StatusCode, string(body))
	}

	var result struct {
		Data struct {
			Translations []struct {
				TranslatedText     string `json:"translatedText"`
				DetectedSourceLang string `json:"detectedSourceLanguage"`
			} `json:"translations"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, fmt.Errorf("parse google response failed: %w", err)
	}
	if len(result.Data.Translations) != len(texts) {
		return nil, fmt.Errorf("google translate returned %d result(s) for %d input(s)", len(result.Data.Translations), len(texts))
	}

	out := make([]string, 0, len(result.Data.Translations))
	for _, item := range result.Data.Translations {
		out = append(out, html.UnescapeString(item.TranslatedText))
	}
	return out, nil
}

// ---- 百度翻译 ----

func baiduTargetLang(targetLang string) string {
	if strings.HasPrefix(targetLang, "zh") {
		return "zh"
	}
	if targetLang == "" {
		return "en"
	}
	// 百度翻译的语言代码映射
	langMap := map[string]string{
		"ja": "jp", "ko": "kor", "fr": "fra", "es": "spa",
		"pt": "pt", "de": "de", "it": "it", "ru": "ru",
	}
	if mapped, ok := langMap[targetLang]; ok {
		return mapped
	}
	return targetLang
}

func translateWithBaidu(appID, secret, text, targetLang string) (string, error) {
	results, err := translateBatchBaidu(appID, secret, []string{text}, targetLang)
	if err != nil {
		return "", err
	}
	if len(results) == 0 {
		return "", fmt.Errorf("baidu translate returned empty result")
	}
	return results[0], nil
}

// translateBatchBaidu 用换行把多条文本合并成一次请求，再按行还原
func translateBatchBaidu(appID, secret string, texts []string, targetLang string) ([]string, error) {
	if appID == "" || secret == "" {
		return nil, fmt.Errorf("baidu translate credentials not configured")
	}
	if len(texts) == 0 {
		return nil, nil
	}

	cleaned := make([]string, len(texts))
	for i, item := range texts {
		cleaned[i] = collapseNewlines(item)
	}
	q := strings.Join(cleaned, "\n")
	if len([]byte(q)) > 5800 {
		return nil, fmt.Errorf("baidu translate query too long")
	}

	salt := fmt.Sprintf("%d", time.Now().UnixNano())
	h := md5.Sum([]byte(appID + q + salt + secret))
	sign := hex.EncodeToString(h[:])

	apiURL := "https://fanyi-api.baidu.com/api/trans/vip/translate"
	params := url.Values{}
	params.Set("q", q)
	params.Set("from", "auto")
	params.Set("to", baiduTargetLang(targetLang))
	params.Set("appid", appID)
	params.Set("salt", salt)
	params.Set("sign", sign)

	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.Get(apiURL + "?" + params.Encode())
	if err != nil {
		return nil, fmt.Errorf("baidu translate request failed: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read baidu response failed: %w", err)
	}

	var result struct {
		ErrorCode   string `json:"error_code"`
		ErrorMsg    string `json:"error_msg"`
		TransResult []struct {
			Src string `json:"src"`
			Dst string `json:"dst"`
		} `json:"trans_result"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, fmt.Errorf("parse baidu response failed: %w", err)
	}
	if result.ErrorCode != "" && result.ErrorCode != "52000" {
		return nil, fmt.Errorf("baidu translate error %s: %s", result.ErrorCode, result.ErrorMsg)
	}
	if len(result.TransResult) != len(texts) {
		return nil, fmt.Errorf("baidu translate returned %d result(s) for %d input(s)", len(result.TransResult), len(texts))
	}

	out := make([]string, 0, len(result.TransResult))
	for _, item := range result.TransResult {
		out = append(out, item.Dst)
	}
	return out, nil
}

// ---- DeepL 翻译 ----

func deeplTargetLang(targetLang string) string {
	if strings.HasPrefix(targetLang, "zh") {
		return "ZH"
	}
	// DeepL 使用大写语言代码
	langMap := map[string]string{
		"en": "EN", "de": "DE", "fr": "FR", "es": "ES",
		"pt": "PT-BR", "it": "IT", "nl": "NL", "pl": "PL",
		"ru": "RU", "ja": "JA", "ko": "KO",
	}
	if mapped, ok := langMap[targetLang]; ok {
		return mapped
	}
	return strings.ToUpper(targetLang)
}

func translateWithDeepL(apiKey string, freeAPI bool, text, targetLang string) (string, error) {
	results, err := translateBatchDeepL(apiKey, freeAPI, []string{text}, targetLang)
	if err != nil {
		return "", err
	}
	if len(results) == 0 {
		return "", fmt.Errorf("deepl translate returned empty result")
	}
	return results[0], nil
}

// translateBatchDeepL 一次请求翻译多条文本（v2 接口支持重复 text 参数）
func translateBatchDeepL(apiKey string, freeAPI bool, texts []string, targetLang string) ([]string, error) {
	if apiKey == "" {
		return nil, fmt.Errorf("deepl API key not configured")
	}
	if len(texts) == 0 {
		return nil, nil
	}

	baseURL := "https://api.deepl.com/v2/translate"
	if freeAPI {
		baseURL = "https://api-free.deepl.com/v2/translate"
	}

	payload := url.Values{}
	for _, item := range texts {
		payload.Add("text", item)
	}
	payload.Set("target_lang", deeplTargetLang(targetLang))

	req, err := http.NewRequest("POST", baseURL, strings.NewReader(payload.Encode()))
	if err != nil {
		return nil, fmt.Errorf("create deepl request failed: %w", err)
	}
	req.Header.Set("Authorization", "DeepL-Auth-Key "+apiKey)
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")

	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("deepl translate request failed: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read deepl response failed: %w", err)
	}
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("deepl API error %d: %s", resp.StatusCode, string(body))
	}

	var result struct {
		Translations []struct {
			DetectedSourceLang string `json:"detected_source_language"`
			Text               string `json:"text"`
		} `json:"translations"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return nil, fmt.Errorf("parse deepl response failed: %w", err)
	}
	if len(result.Translations) != len(texts) {
		return nil, fmt.Errorf("deepl translate returned %d result(s) for %d input(s)", len(result.Translations), len(texts))
	}

	out := make([]string, 0, len(result.Translations))
	for _, item := range result.Translations {
		out = append(out, item.Text)
	}
	return out, nil
}

// ---- AI (Cloud LLM) 翻译 ----

func translateWithAI(text, targetLang string) (string, error) {
	aiCfg := LoadAIConfig()
	if !aiCfg.EnableCloudAI || aiCfg.CloudAPIKey == "" {
		return "", fmt.Errorf("AI not configured")
	}

	result, err := TranslateMetadataFields(aiCfg, map[string]string{"text": text}, targetLang)
	if err != nil {
		return "", err
	}
	if t, ok := result["text"]; ok {
		return t, nil
	}
	return "", fmt.Errorf("AI translation returned no result")
}

// ============================================================
// 引擎健康度追踪（用于智能负载均衡）
// ============================================================

const (
	// 连续失败多少次后临时熔断
	engineTripThreshold = 3
	// 熔断冷却时间（逐次递增，上限 15 分钟）
	engineCooldownBase = 2 * time.Minute
	engineCooldownMax  = 15 * time.Minute
)

type engineStats struct {
	mu            sync.Mutex
	successCount  int
	failCount     int
	consecFails   int
	totalLatency  time.Duration
	lastFailTime  time.Time
	suspendedTill time.Time
}

var (
	engineHealth   = map[TranslateEngine]*engineStats{}
	engineHealthMu sync.RWMutex
)

func getEngineStats(engine TranslateEngine) *engineStats {
	engineHealthMu.RLock()
	stats, ok := engineHealth[engine]
	engineHealthMu.RUnlock()
	if ok {
		return stats
	}

	engineHealthMu.Lock()
	defer engineHealthMu.Unlock()
	stats, ok = engineHealth[engine]
	if !ok {
		stats = &engineStats{}
		engineHealth[engine] = stats
	}
	return stats
}

func recordEngineSuccess(engine TranslateEngine, latency time.Duration) {
	stats := getEngineStats(engine)
	stats.mu.Lock()
	defer stats.mu.Unlock()
	stats.successCount++
	stats.totalLatency += latency
	stats.consecFails = 0
	stats.suspendedTill = time.Time{}
}

func recordEngineFailure(engine TranslateEngine) {
	stats := getEngineStats(engine)
	stats.mu.Lock()
	defer stats.mu.Unlock()
	stats.failCount++
	stats.consecFails++
	stats.lastFailTime = time.Now()

	if engine == EngineLocal || stats.consecFails < engineTripThreshold {
		return
	}
	cooldown := engineCooldownBase * time.Duration(stats.consecFails-engineTripThreshold+1)
	if cooldown > engineCooldownMax {
		cooldown = engineCooldownMax
	}
	stats.suspendedTill = time.Now().Add(cooldown)
}

// engineSuspended 引擎是否处于熔断冷却期。
func engineSuspended(engine TranslateEngine) bool {
	if engine == EngineLocal {
		return false
	}
	stats := getEngineStats(engine)
	stats.mu.Lock()
	defer stats.mu.Unlock()
	if stats.suspendedTill.IsZero() {
		return false
	}
	if time.Now().After(stats.suspendedTill) {
		stats.suspendedTill = time.Time{}
		stats.consecFails = 0
		return false
	}
	return true
}

// GetEngineHealth 获取所有引擎的健康度信息
func GetEngineHealth() map[string]interface{} {
	engineHealthMu.RLock()
	defer engineHealthMu.RUnlock()

	result := map[string]interface{}{}
	for engine, stats := range engineHealth {
		stats.mu.Lock()
		total := stats.successCount + stats.failCount
		var avgLatency float64
		if stats.successCount > 0 {
			avgLatency = float64(stats.totalLatency.Milliseconds()) / float64(stats.successCount)
		}
		successRate := float64(0)
		if total > 0 {
			successRate = float64(stats.successCount) / float64(total) * 100
		}
		health := map[string]interface{}{
			"successCount":     stats.successCount,
			"failCount":        stats.failCount,
			"consecutiveFails": stats.consecFails,
			"avgLatencyMs":     math.Round(avgLatency),
			"successRate":      math.Round(successRate*10) / 10,
			"lastFailTime":     stats.lastFailTime,
			"suspended":        !stats.suspendedTill.IsZero() && time.Now().Before(stats.suspendedTill),
		}
		if !stats.suspendedTill.IsZero() && time.Now().Before(stats.suspendedTill) {
			health["suspendedUntil"] = stats.suspendedTill
		}
		result[string(engine)] = health
		stats.mu.Unlock()
	}
	return result
}

// SmartSelectEngine 智能选择最佳引擎（基于成功率和延迟）
func SmartSelectEngine() TranslateEngine {
	cfg := LoadTranslateConfig()
	engines := cfg.EnginePriority

	type scored struct {
		engine TranslateEngine
		score  float64
	}

	var candidates []scored
	for _, engine := range engines {
		if !isEngineAvailable(cfg, engine) {
			continue
		}
		stats := getEngineStats(engine)
		stats.mu.Lock()
		total := stats.successCount + stats.failCount
		var s float64
		if total == 0 {
			s = 50 // 未使用过的引擎给中等分数
		} else {
			successRate := float64(stats.successCount) / float64(total)
			avgLatency := float64(0)
			if stats.successCount > 0 {
				avgLatency = float64(stats.totalLatency.Milliseconds()) / float64(stats.successCount)
			}
			// 分数 = 成功率权重 * 70 + 速度权重 * 30
			latencyScore := math.Max(0, 100-avgLatency/50)
			s = successRate*70 + latencyScore*0.3

			// 最近失败的引擎降权
			if !stats.lastFailTime.IsZero() && time.Since(stats.lastFailTime) < 5*time.Minute {
				s *= 0.5
			}
		}
		stats.mu.Unlock()
		candidates = append(candidates, scored{engine, s})
	}

	if len(candidates) == 0 {
		return EngineLocal
	}

	sort.Slice(candidates, func(i, j int) bool {
		return candidates[i].score > candidates[j].score
	})

	// 前两名引擎中随机选择（避免集中负载）
	if len(candidates) >= 2 && candidates[1].score > candidates[0].score*0.8 {
		if rand.Float64() < 0.3 {
			return candidates[1].engine
		}
	}

	return candidates[0].engine
}
