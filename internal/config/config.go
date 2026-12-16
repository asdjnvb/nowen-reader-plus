package config

import (
	"encoding/json"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

// SiteConfig represents the site-config.json file structure.
type SiteConfig struct {
	SiteName            string         `json:"siteName,omitempty"`
	SiteIcon            string         `json:"siteIcon,omitempty"` // 自定义站点图标路径
	ComicsDir           string         `json:"comicsDir,omitempty"`
	ExtraComicsDirs     []string       `json:"extraComicsDirs,omitempty"`
	NovelsDir           string         `json:"novelsDir,omitempty"`       // 电子书主目录
	ExtraNovelsDirs     []string       `json:"extraNovelsDirs,omitempty"` // 额外电子书目录
	ThumbnailWidth      int            `json:"thumbnailWidth,omitempty"`
	ThumbnailHeight     int            `json:"thumbnailHeight,omitempty"`
	PageSize            int            `json:"pageSize,omitempty"`
	Language            string         `json:"language,omitempty"`
	Theme               string         `json:"theme,omitempty"`
	ScannerConfig       *ScannerConfig `json:"scannerConfig,omitempty"`
	RegistrationMode    string         `json:"registrationMode,omitempty"`    // "open" | "invite" | "closed"，默认 "open"
	ScraperEnabled      *bool          `json:"scraperEnabled,omitempty"`      // 是否启用内容刮削功能，默认 false
	AdultSourcesEnabled *bool          `json:"adultSourcesEnabled,omitempty"` // 是否启用成人向书源/刮削源，默认 false
	// MetadataDisabledSources 记录被站点管理员关闭的刮削数据源 ID（只存被禁用的，
	// 默认全部可用）。它叠加在数据源自身的 Enabled() 之上：搜索、批量刮削、
	// 可选源列表都统一以 provider.Enabled() 为准，因此这一处开关即可全局生效。
	MetadataDisabledSources []string `json:"metadataDisabledSources,omitempty"`
	// MetadataProxy 刮削出站代理地址，支持 http:// / https:// / socks5:// 三种写法，
	// 可带账号密码（http://user:pass@host:port）。留空表示不使用代理。
	// 作用于刮削与在线书源两类出站请求（公开源搜索、哔咔、禁漫、刮削封面下载、
	// 书源搜索/目录/正文）；翻译引擎与本地静态资源不受影响。
	MetadataProxy string `json:"metadataProxy,omitempty"`
	// MetadataProxyEnabled 代理开关（nil 视为 true）。关掉后保留地址但不生效，
	// 便于临时切回直连而不必清空配置。
	MetadataProxyEnabled *bool `json:"metadataProxyEnabled,omitempty"`
	// SourceProxyEnabled 在线书源是否复用同一个代理（nil 视为 true）。
	// 单独留开关是因为书源多在国内站，用户常常只想让刮削走代理。
	SourceProxyEnabled *bool `json:"sourceProxyEnabled,omitempty"`
	// MetadataProxyBypass 直连名单：命中这些域名后缀的请求不走代理。
	// 逗号/空格/换行分隔，例如「picacomic.com, bilibili.com」。留空表示全部走代理。
	MetadataProxyBypass string `json:"metadataProxyBypass,omitempty"`
	// LocalMetadataEnabled 控制「自动读取本地内嵌元数据」：新入库时读包内 ComicInfo.xml / epub OPF，
	// 以及启动时对历史作品做一次回填。默认开启（nil 视为 true）。
	LocalMetadataEnabled *bool `json:"localMetadataEnabled,omitempty"`
	// TagScript 控制入库标签的繁简转换方向：「off」不转换（默认）、「t2s」繁体转简体、
	// 「s2t」简体转繁体。只作用于标签名，便于同一书库里繁体源与简体源的标签合并。
	TagScript string `json:"tagScript,omitempty"`
	// TitleScript 控制入库「书名标题」的繁简转换方向（off/t2s/s2t）。
	// 与 TagScript 完全独立：只作用于 Comic.title，不影响标签/genre。
	TitleScript string           `json:"titleScript,omitempty"`
	ScanRules   *ScanRulesConfig `json:"scanRules,omitempty"` // 扫描期统一规则（自动归类、目录整理等）

	// PdfRendererPath 指定 PDF 渲染外部工具所在目录或具体可执行文件路径。
	// 接受三种写法：
	//   1. 目录：例如 "D:/tools/mupdf"，会在该目录下查找 mutool/pdftoppm/pdfinfo/convert
	//   2. 单个可执行文件：例如 "D:/tools/mupdf/mutool.exe"，仅在调用同名工具时生效
	//   3. 多路径：用 ; (Windows) 或 : (Linux) 分隔，逐个尝试
	// 留空时回退到系统 PATH 查找。
	PdfRendererPath string `json:"pdfRendererPath,omitempty"`

	// Bika（哔咔）刮削源凭据。哔咔 API 必须登录才能搜索与取图，
	// 账号密码只保存在本地 site-config.json，接口返回时永不回显密码。
	BikaEmail    string `json:"bikaEmail,omitempty"`
	BikaPassword string `json:"bikaPassword,omitempty"`
	// BikaAPI 可选：自定义 API 基址；留空时按「go2778 中转优先、官方回退」策略。
	BikaAPI string `json:"bikaApi,omitempty"`

	// 禁漫（JM）刮削源的可选域名覆盖。留空时使用内置域名轮询 +
	// 域名服务器兜底；域名变动时可在站点设置里手工指定。
	JmAPI   string `json:"jmApi,omitempty"`
	JmImage string `json:"jmImage,omitempty"`

	// 阅读页画质压缩：单页原始体积超过阈值时，
	// 查看时等比缩小并重编码为 WebP，以节省带宽。
	// PageCompressEnabled 是总开关（nil 视为 true）；关闭时前端传来的参数一律忽略。
	PageCompressEnabled *bool `json:"pageCompressEnabled,omitempty"`
	// PageCompressClientEnabled 允许第三方客户端主动请求压缩。
	// 与 PageCompressEnabled 相互独立：网页端受总开关约束，客户端带显式标识
	// （?client=1 或 X-Nowen-Client: 1）时改由本开关决定。缺省关闭。
	PageCompressClientEnabled *bool `json:"pageCompressClientEnabled,omitempty"`
	// PageCompressThresholdKB 触发压缩的单页体积阈值（KB），默认 1024。
	PageCompressThresholdKB int `json:"pageCompressThresholdKB,omitempty"`
	// PageCompressMaxWidth 压缩后的最大宽度（像素），默认 1600。
	PageCompressMaxWidth int `json:"pageCompressMaxWidth,omitempty"`
	// PageCompressQuality 压缩质量档（1~100），默认 75。
	PageCompressQuality int `json:"pageCompressQuality,omitempty"`
	// PageCompressTargetKB 目标体积（KB），0 表示不启用目标体积模式（沿用固定宽度+质量）。
	PageCompressTargetKB int `json:"pageCompressTargetKB,omitempty"`
	// SharePageCompressMode 公开分享页的在线阅读画质：original | clarity | balanced | saver。
	// 与登录阅读器的压缩设置相互独立，缺省 balanced（压缩）；下载接口始终给原文件。
	SharePageCompressMode string `json:"sharePageCompressMode,omitempty"`
	// PageCompressMode 站内阅读页的默认画质档：original | clarity | balanced | saver。
	// 只存档位，不再暴露阈值/宽度/质量等具体参数；缺省 balanced。
	PageCompressMode string `json:"pageCompressMode,omitempty"`

	// StorageThreshold 存储用量预警阈值（数据管理模块）。
	// 任一字段为 0 表示不启用对应阈值。
	StorageThreshold *StorageThresholdConfig `json:"storageThreshold,omitempty"`
}

// StorageThresholdConfig 存储用量阈值（单位 MB）
type StorageThresholdConfig struct {
	CacheMaxMB    int64 `json:"cacheMaxMB,omitempty"`    // 缓存上限
	DBMaxMB       int64 `json:"dbMaxMB,omitempty"`       // 数据库上限
	DiskFreeMinMB int64 `json:"diskFreeMinMB,omitempty"` // 磁盘剩余下限
}

// ScanRulesConfig 描述扫描入库后自动执行的"规则流水线"。
// 设计原则：默认全关，用户主动启用；默认采用安全的数据库归类/硬链接镜像，
// 只有用户明确选择 move 模式时才会修改当前扫描目录。
type ScanRulesConfig struct {
	Enabled     bool   `json:"enabled,omitempty"`     // 总开关
	ApplyOn     string `json:"applyOn,omitempty"`     // newOnly | all | manual（默认 newOnly）
	Concurrency int    `json:"concurrency,omitempty"` // 并发数，默认 2

	// 虚拟归类（仅创建/合并 ComicGroup，不动磁盘）
	Organize *OrganizeRule `json:"organize,omitempty"`
	// 本子名字命名规则：具体清洗/翻译配置集中在这里；书库侧只保留启用开关
	Naming *NamingRuleConfig `json:"naming,omitempty"`
	// 物理目录整理（可选择硬链接镜像或直接移动/重命名当前目录）
	DirectoryOrganize *DirectoryOrganizeRule `json:"directoryOrganize,omitempty"`

	// 过滤器（决定哪些 Comic 走规则引擎）
	Filters *ScanRuleFilters `json:"filters,omitempty"`
}

// NamingRuleConfig 集中保存「本子名字命名规则」的具体配置（①②③ + ④）。
//
// 启用范围仍是书库级：只有 LibraryNamingRule.Enabled=true 的书库才会应用。
// 正则与翻译开关统一放在扫描规则页维护，书库创建/编辑只保留启用开关。
// 正则字段不使用 omitempty，确保用户可以显式清空。
type NamingRuleConfig struct {
	Enabled          bool   `json:"enabled,omitempty"`
	StripPrefixRegex string `json:"stripPrefixRegex"`
	StripSuffixRegex string `json:"stripSuffixRegex"`
	TranslateTitle   bool   `json:"translateTitle,omitempty"`

	// Configured 标记用户是否在界面上保存过这个分区。
	// 老配置（只有 enabled / 整个 naming 段都不存在）为 false，此时才回填默认模板、
	// 并允许回退书库历史正则；一旦用户保存过，正则字段就是权威值 ——
	// 清空即表示「不清洗」，不能再被默认模板盖回去。
	Configured bool `json:"configured,omitempty"`
}

// 本子命名模板默认值：删作者/社团前缀 + 删翻译/修正后缀。
const (
	DefaultNamingStripPrefixRegex = `^\[[^\]]*\]\s*`
	DefaultNamingStripSuffixRegex = `\s*\[[^\]]+\].*$`
)

// OrganizeRule 控制虚拟归类（仅 DB 层面，不动磁盘）。
type OrganizeRule struct {
	Enabled        bool `json:"enabled,omitempty"`
	AutoGroupByDir bool `json:"autoGroupByDir,omitempty"` // 入库后自动按目录创建/合并分组（默认 true）
	InheritMeta    bool `json:"inheritMeta,omitempty"`    // 创建分组后从首卷继承元数据（默认 true）
}

// DirectoryOrganizeRule 控制扫描后的物理目录整理。
// mode:
//   - hardlink: 默认安全模式，将文件硬链接到目标整理目录，不改变当前扫描目录
//   - move:     直接移动/重命名当前扫描目录中的文件，数据库 ID 会同步级联更新
//
// strategy:
//   - smartDir: 自动识别多层目录，按"作品名[/分卷层级]"生成整理路径
//   - flat:     仅按作品名整理为一级目录
//
// hardlinkTargetDir 为空时，使用 DataDir()/organized-library 作为默认硬链接目录。
type DirectoryOrganizeRule struct {
	Enabled           bool   `json:"enabled,omitempty"`
	Mode              string `json:"mode,omitempty"`              // hardlink | move
	Strategy          string `json:"strategy,omitempty"`          // smartDir | flat
	HardlinkTargetDir string `json:"hardlinkTargetDir,omitempty"` // 自定义硬链接目标目录
}

// ScanRuleFilters 决定哪些 Comic 受规则引擎影响。
type ScanRuleFilters struct {
	IncludeExt       []string `json:"includeExt,omitempty"` // 空=全部
	ExcludeExt       []string `json:"excludeExt,omitempty"`
	IncludePathRegex string   `json:"includePathRegex,omitempty"`
	ExcludePathRegex string   `json:"excludePathRegex,omitempty"`
}

// ResolvedScanRules 返回 ScanRules 的可用副本（缺省字段填充默认值）。
func (c *SiteConfig) ResolvedScanRules() *ScanRulesConfig {
	r := c.ScanRules
	if r == nil {
		r = &ScanRulesConfig{}
	}
	if r.ApplyOn == "" {
		r.ApplyOn = "newOnly"
	}
	if r.Concurrency <= 0 {
		r.Concurrency = 2
	}
	if r.Organize == nil {
		r.Organize = &OrganizeRule{}
	}
	if r.Naming == nil {
		r.Naming = &NamingRuleConfig{}
	}
	// 只有「从没在界面上保存过」的旧配置才补默认模板。
	// 保存过（Configured=true）则原样返回：两个正则都空表示用户主动关掉了清洗，
	// 这里若再回填，用户就永远清不空了。
	if !r.Naming.Configured &&
		strings.TrimSpace(r.Naming.StripPrefixRegex) == "" &&
		strings.TrimSpace(r.Naming.StripSuffixRegex) == "" {
		r.Naming.StripPrefixRegex = DefaultNamingStripPrefixRegex
		r.Naming.StripSuffixRegex = DefaultNamingStripSuffixRegex
	}
	if r.DirectoryOrganize == nil {
		r.DirectoryOrganize = &DirectoryOrganizeRule{}
	}
	if r.DirectoryOrganize.Mode == "" {
		r.DirectoryOrganize.Mode = "hardlink"
	}
	if r.DirectoryOrganize.Strategy == "" {
		r.DirectoryOrganize.Strategy = "smartDir"
	}
	if strings.TrimSpace(r.DirectoryOrganize.HardlinkTargetDir) == "" {
		r.DirectoryOrganize.HardlinkTargetDir = DefaultOrganizedLibraryDir()
	}
	if r.Filters == nil {
		r.Filters = &ScanRuleFilters{}
	}
	return r
}

// ScannerConfig 保存可配置化的扫描参数。
type ScannerConfig struct {
	SyncCooldownSec      int    `json:"syncCooldownSec,omitempty"`
	FSDebounceMs         int    `json:"fsDebounceMs,omitempty"`
	FullSyncBatchSize    int    `json:"fullSyncBatchSize,omitempty"`
	QuickSyncIntervalSec int    `json:"quickSyncIntervalSec,omitempty"`
	FullSyncIntervalSec  int    `json:"fullSyncIntervalSec,omitempty"`
	MD5Workers           int    `json:"md5Workers,omitempty"`       // MD5 计算并发数，网盘场景建议设为 1-2
	ExcludePathRegex     string `json:"excludePathRegex,omitempty"` // 相对书库根目录的路径；仅控制扫描入库

	// EbookTypeAutoDetect 控制电子书（EPUB/MOBI/AZW3）的内容类型自动识别策略：
	//   "off"       完全关闭，文件类型严格按所在目录决定（漫画目录=comic，小说目录=novel）
	//   "comics"    仅对位于"漫画目录"中的电子书做 image-heavy 检测；放在小说目录的文件锁定为 novel（默认，避免图文教材被误识别为漫画）
	//   "all"       对所有电子书都做 image-heavy 检测（旧版行为，可能把图文混排教材误识别为漫画）
	EbookTypeAutoDetect  string `json:"ebookTypeAutoDetect,omitempty"`
	AutoGroupNovelsByDir *bool  `json:"autoGroupNovelsByDir,omitempty"` // 是否按目录自动将小说归为合集（几十万册分仓建议关闭）
}

// ShouldAutoGroupNovelsByDir 返回扫描后是否自动按目录归并小说合集（默认 true）。
func (c *ScannerConfig) ShouldAutoGroupNovelsByDir() bool {
	if c == nil || c.AutoGroupNovelsByDir == nil {
		return true
	}
	return *c.AutoGroupNovelsByDir
}

// EbookAutoDetectMode 返回电子书内容类型自动识别策略，缺省返回 "comics"。
func (c *ScannerConfig) EbookAutoDetectMode() string {
	if c == nil {
		return "comics"
	}
	switch c.EbookTypeAutoDetect {
	case "off", "comics", "all":
		return c.EbookTypeAutoDetect
	default:
		return "comics"
	}
}

var (
	siteConfigCache    *SiteConfig
	siteConfigCacheTs  time.Time
	siteConfigCacheTTL = 5 * time.Second
	siteConfigMu       sync.RWMutex
)

// SiteConfigPath returns the path to site-config.json.
func SiteConfigPath() string {
	return filepath.Join(DataDir(), "site-config.json")
}

// DataDir returns the base data/cache directory.
func DataDir() string {
	if d := os.Getenv("DATA_DIR"); d != "" {
		return d
	}
	cwd, _ := os.Getwd()
	return filepath.Join(cwd, ".cache")
}

// loadSiteConfig reads and caches site-config.json with a 5-second TTL.
func loadSiteConfig() *SiteConfig {
	siteConfigMu.RLock()
	if siteConfigCache != nil && time.Since(siteConfigCacheTs) < siteConfigCacheTTL {
		defer siteConfigMu.RUnlock()
		return siteConfigCache
	}
	siteConfigMu.RUnlock()

	siteConfigMu.Lock()
	defer siteConfigMu.Unlock()

	// Double-check after acquiring write lock
	if siteConfigCache != nil && time.Since(siteConfigCacheTs) < siteConfigCacheTTL {
		return siteConfigCache
	}

	cfg := &SiteConfig{}
	data, err := os.ReadFile(SiteConfigPath())
	if err == nil {
		_ = json.Unmarshal(data, cfg)
	}
	siteConfigCache = cfg
	siteConfigCacheTs = time.Now()
	return cfg
}

// SaveSiteConfig writes the site config to disk.
func SaveSiteConfig(cfg *SiteConfig) error {
	dir := filepath.Dir(SiteConfigPath())
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}

	siteConfigMu.Lock()
	siteConfigCache = cfg
	siteConfigCacheTs = time.Now()
	siteConfigMu.Unlock()

	return os.WriteFile(SiteConfigPath(), data, 0644)
}

// GetSiteConfig returns a copy of the current site config.
func GetSiteConfig() SiteConfig {
	return *loadSiteConfig()
}

// ============================================================
// Derived config getters
// ============================================================

// GetComicsDir returns the primary comics directory.
// Priority: COMICS_DIR env > site-config.json > default ./comics
func GetComicsDir() string {
	if d := os.Getenv("COMICS_DIR"); d != "" {
		return d
	}
	cfg := loadSiteConfig()
	if cfg.ComicsDir != "" {
		return cfg.ComicsDir
	}
	cwd, _ := os.Getwd()
	return filepath.Join(cwd, "comics")
}

// GetAllComicsDirs returns all comic directories (main + extras).
func GetAllComicsDirs() []string {
	dirs := []string{GetComicsDir()}
	cfg := loadSiteConfig()
	for _, d := range cfg.ExtraComicsDirs {
		d = strings.TrimSpace(d)
		if d == "" {
			continue
		}
		// Deduplicate
		found := false
		for _, existing := range dirs {
			if existing == d {
				found = true
				break
			}
		}
		if !found {
			dirs = append(dirs, d)
		}
	}
	return dirs
}

// GetNovelsDir returns the primary novels/ebook directory.
// Priority: NOVELS_DIR env > site-config.json > default ./novels
func GetNovelsDir() string {
	if d := os.Getenv("NOVELS_DIR"); d != "" {
		return d
	}
	cfg := loadSiteConfig()
	if cfg.NovelsDir != "" {
		return cfg.NovelsDir
	}
	cwd, _ := os.Getwd()
	return filepath.Join(cwd, "novels")
}

// GetAllNovelsDirs returns all novel/ebook directories (main + extras).
func GetAllNovelsDirs() []string {
	dirs := []string{GetNovelsDir()}
	cfg := loadSiteConfig()
	for _, d := range cfg.ExtraNovelsDirs {
		d = strings.TrimSpace(d)
		if d == "" {
			continue
		}
		// Deduplicate
		found := false
		for _, existing := range dirs {
			if existing == d {
				found = true
				break
			}
		}
		if !found {
			dirs = append(dirs, d)
		}
	}
	return dirs
}

// GetAllScanDirs returns all directories that need to be scanned (comics + novels).
func GetAllScanDirs() []string {
	allDirs := GetAllComicsDirs()
	novelDirs := GetAllNovelsDirs()
	for _, d := range novelDirs {
		// Deduplicate
		found := false
		for _, existing := range allDirs {
			if existing == d {
				found = true
				break
			}
		}
		if !found {
			allDirs = append(allDirs, d)
		}
	}
	return allDirs
}

// DefaultOrganizedLibraryDir 返回硬链接整理的默认目标目录。
// 优先放在第一个漫画扫描目录的同级目录，尽量与源文件同盘，降低 Windows 跨盘硬链接失败概率。
func DefaultOrganizedLibraryDir() string {
	for _, d := range GetAllComicsDirs() {
		d = strings.TrimSpace(d)
		if d == "" {
			continue
		}
		return filepath.Join(filepath.Dir(filepath.Clean(d)), "_nowen_organized")
	}
	return filepath.Join(DataDir(), "organized-library")
}

// ClassifyPathSource 根据文件的绝对路径判断它属于哪类来源目录：
//   - "comics" : 位于任一漫画目录之内
//   - "novels" : 位于任一电子书目录之内（且不在漫画目录中）
//   - ""       : 不属于任何已配置目录
//
// 当同一目录同时配置在 comics 与 novels 中时，优先视为 comics（与扫描器去重逻辑一致）。
func ClassifyPathSource(absPath string) string {
	if absPath == "" {
		return ""
	}
	clean := filepath.Clean(absPath)

	// 漫画目录优先
	for _, d := range GetAllComicsDirs() {
		if d == "" {
			continue
		}
		if pathHasPrefix(clean, filepath.Clean(d)) {
			return "comics"
		}
	}
	for _, d := range GetAllNovelsDirs() {
		if d == "" {
			continue
		}
		if pathHasPrefix(clean, filepath.Clean(d)) {
			return "novels"
		}
	}
	return ""
}

// pathHasPrefix 判断 path 是否在 prefix 目录之内（按路径分隔符严格匹配，避免
// "/data/novels-extra" 误命中 "/data/novels"）。
func pathHasPrefix(path, prefix string) bool {
	if prefix == "" {
		return false
	}
	if path == prefix {
		return true
	}
	// 统一带末尾分隔符再前缀比较
	pfx := prefix
	if !strings.HasSuffix(pfx, string(filepath.Separator)) {
		pfx += string(filepath.Separator)
	}
	return strings.HasPrefix(path, pfx)
}

// GetThumbnailsDir returns the thumbnails cache directory.
func GetThumbnailsDir() string {
	return filepath.Join(DataDir(), "thumbnails")
}

// GetPagesCacheDir returns the pages cache directory.
func GetPagesCacheDir() string {
	return filepath.Join(DataDir(), "pages")
}

// GetThumbnailWidth returns configured thumbnail width.
func GetThumbnailWidth() int {
	if w := loadSiteConfig().ThumbnailWidth; w > 0 {
		return w
	}
	return 400
}

// GetThumbnailHeight returns configured thumbnail height.
func GetThumbnailHeight() int {
	if h := loadSiteConfig().ThumbnailHeight; h > 0 {
		return h
	}
	return 560
}

// 阅读页压缩的默认值与可取范围。
const (
	DefaultPageCompressThresholdKB = 1024
	DefaultPageCompressMaxWidth    = 1600
	DefaultPageCompressQuality     = 75

	MinPageCompressThresholdKB = 64
	MaxPageCompressThresholdKB = 51200
	MinPageCompressMaxWidth    = 320
	MaxPageCompressMaxWidth    = 4096
	MinPageCompressQuality     = 30
	MaxPageCompressQuality     = 95

	// 目标体积模式：0 表示关闭。
	DefaultPageCompressTargetKB = 0
	MinPageCompressTargetKB     = 32
	MaxPageCompressTargetKB     = 10240
)

// GetPageCompressEnabled 返回站点级压缩总开关，缺省开启。
func GetPageCompressEnabled() bool {
	cfg := loadSiteConfig()
	return cfg.PageCompressEnabled == nil || *cfg.PageCompressEnabled
}

// GetPageCompressClientEnabled 返回「允许客户端主动请求压缩」开关，缺省关闭。
// 该开关只影响带显式客户端标识的请求，网页阅读器仍由 GetPageCompressEnabled 控制。
func GetPageCompressClientEnabled() bool {
	cfg := loadSiteConfig()
	return cfg.PageCompressClientEnabled != nil && *cfg.PageCompressClientEnabled
}

// GetPageCompressThresholdKB 返回站点级默认阈值（KB）。
func GetPageCompressThresholdKB() int {
	if v := loadSiteConfig().PageCompressThresholdKB; v > 0 {
		return clampInt(v, MinPageCompressThresholdKB, MaxPageCompressThresholdKB)
	}
	return DefaultPageCompressThresholdKB
}

// GetPageCompressMaxWidth 返回站点级默认最大宽度。
func GetPageCompressMaxWidth() int {
	if v := loadSiteConfig().PageCompressMaxWidth; v > 0 {
		return clampInt(v, MinPageCompressMaxWidth, MaxPageCompressMaxWidth)
	}
	return DefaultPageCompressMaxWidth
}

// GetPageCompressQuality 返回站点级默认质量档。
func GetPageCompressQuality() int {
	if v := loadSiteConfig().PageCompressQuality; v > 0 {
		return clampInt(v, MinPageCompressQuality, MaxPageCompressQuality)
	}
	return DefaultPageCompressQuality
}

func clampInt(v, min, max int) int {
	if v < min {
		return min
	}
	if v > max {
		return max
	}
	return v
}

// ClampPageCompressThresholdKB 把前端传来的阈值夹到合法范围内。
func ClampPageCompressThresholdKB(v int) int {
	return clampInt(v, MinPageCompressThresholdKB, MaxPageCompressThresholdKB)
}

// ClampPageCompressMaxWidth 把前端传来的最大宽度夹到合法范围内。
func ClampPageCompressMaxWidth(v int) int {
	return clampInt(v, MinPageCompressMaxWidth, MaxPageCompressMaxWidth)
}

// ClampPageCompressQuality 把前端传来的质量档夹到合法范围内。
func ClampPageCompressQuality(v int) int {
	return clampInt(v, MinPageCompressQuality, MaxPageCompressQuality)
}

// GetPageCompressTargetKB 返回站点级默认目标体积（KB），0 表示未启用目标体积模式。
func GetPageCompressTargetKB() int {
	if v := loadSiteConfig().PageCompressTargetKB; v > 0 {
		return clampInt(v, MinPageCompressTargetKB, MaxPageCompressTargetKB)
	}
	return DefaultPageCompressTargetKB
}

// ClampPageCompressTargetKB 夹取目标体积；非正数一律视为「关闭目标体积模式」。
func ClampPageCompressTargetKB(v int) int {
	if v <= 0 {
		return 0
	}
	return clampInt(v, MinPageCompressTargetKB, MaxPageCompressTargetKB)
}

// 公开分享页的阅读画质档位。
const (
	ShareCompressOriginal = "original"
	ShareCompressClarity  = "clarity"
	ShareCompressBalanced = "balanced"
	ShareCompressSaver    = "saver"

	DefaultSharePageCompressMode = ShareCompressBalanced
)

// NormalizeSharePageCompressMode 把非法值归一到合法档位，缺省按「均衡」压缩。
func NormalizeSharePageCompressMode(v string) string {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case ShareCompressOriginal, ShareCompressClarity, ShareCompressBalanced, ShareCompressSaver:
		return strings.ToLower(strings.TrimSpace(v))
	default:
		return DefaultSharePageCompressMode
	}
}

// NormalizeCompressQualityMode 归一画质档位，非法值一律回落到「均衡」。
func NormalizeCompressQualityMode(v string) string {
	return NormalizeSharePageCompressMode(v)
}

// GetSharePageCompressMode 返回公开分享页当前配置的画质档位。
func GetSharePageCompressMode() string {
	return NormalizeSharePageCompressMode(loadSiteConfig().SharePageCompressMode)
}

// GetPageCompressMode 返回站内阅读页默认的画质档位。
func GetPageCompressMode() string {
	return NormalizeCompressQualityMode(loadSiteConfig().PageCompressMode)
}

// CompressQualityPreset 是某一画质档位对应的页面压缩参数。
type CompressQualityPreset struct {
	Mode        string
	Enabled     bool
	ThresholdKB int
	MaxWidth    int
	Quality     int
	TargetKB    int
}

// SharePageCompressPreset 保留旧名称，供既有调用方使用。
type SharePageCompressPreset = CompressQualityPreset

// GetCompressQualityPreset 返回指定档位的具体参数，分享页与阅读页共用同一套档位。
func GetCompressQualityPreset(mode string) CompressQualityPreset {
	switch NormalizeCompressQualityMode(mode) {
	case ShareCompressOriginal:
		return CompressQualityPreset{Mode: ShareCompressOriginal}
	case ShareCompressClarity:
		return CompressQualityPreset{
			Mode: ShareCompressClarity, Enabled: true,
			ThresholdKB: MinPageCompressThresholdKB, MaxWidth: 2000, Quality: 85, TargetKB: 300,
		}
	case ShareCompressSaver:
		return CompressQualityPreset{
			Mode: ShareCompressSaver, Enabled: true,
			ThresholdKB: MinPageCompressThresholdKB, MaxWidth: 1100, Quality: 60, TargetKB: 80,
		}
	default:
		return CompressQualityPreset{
			Mode: ShareCompressBalanced, Enabled: true,
			ThresholdKB: MinPageCompressThresholdKB, MaxWidth: 1600, Quality: 75, TargetKB: 150,
		}
	}
}

// GetSharePageCompressPreset 返回当前分享页画质档位的具体参数。
// 与阅读器的站点开关无关：分享页需要独立配置，下载永远返回原文件。
func GetSharePageCompressPreset() CompressQualityPreset {
	return GetCompressQualityPreset(GetSharePageCompressMode())
}

// GetPageCompressPreset 返回站内阅读页默认档位的具体参数。
func GetPageCompressPreset() CompressQualityPreset {
	return GetCompressQualityPreset(GetPageCompressMode())
}

// GetPageSize returns configured items per page.
func GetPageSize() int {
	if ps := loadSiteConfig().PageSize; ps > 0 {
		return ps
	}
	return 24
}

// GetSiteName returns the configured site name.
func GetSiteName() string {
	if n := loadSiteConfig().SiteName; n != "" {
		return n
	}
	return "NowenReader"
}

// GetSiteIcon 返回自定义站点图标路径，为空则使用默认图标。
func GetSiteIcon() string {
	return loadSiteConfig().SiteIcon
}

// GetRegistrationMode 返回注册策略。
// "open"（默认，开放注册）| "invite"（仅管理员邀请）| "closed"（关闭注册）
func GetRegistrationMode() string {
	if m := loadSiteConfig().RegistrationMode; m != "" {
		return m
	}
	return "open"
}

// IsScraperEnabled 返回是否启用内容刮削功能，默认为 false（关闭）。
func IsScraperEnabled() bool {
	cfg := loadSiteConfig()
	if cfg.ScraperEnabled != nil {
		return *cfg.ScraperEnabled
	}
	return false
}

// IsAdultSourcesEnabled 返回是否允许成人向刮削源，默认为 false。
// 管理员可通过站点设置开启，也可用环境变量在部署层面强制开启。
func IsAdultSourcesEnabled() bool {
	value := strings.TrimSpace(os.Getenv("NOWEN_ENABLE_ADULT_SOURCES"))
	if strings.EqualFold(value, "1") || strings.EqualFold(value, "true") {
		return true
	}
	cfg := loadSiteConfig()
	if cfg.AdultSourcesEnabled != nil {
		return *cfg.AdultSourcesEnabled
	}
	return false
}

// IsMetadataSourceDisabled 返回指定刮削数据源是否被站点管理员关闭。
// 只记录「被禁用」的源，默认全部开启；未配置时一律返回 false。
func IsMetadataSourceDisabled(id string) bool {
	id = strings.ToLower(strings.TrimSpace(id))
	if id == "" {
		return false
	}
	for _, disabled := range loadSiteConfig().MetadataDisabledSources {
		if strings.EqualFold(strings.TrimSpace(disabled), id) {
			return true
		}
	}
	return false
}

// ============================================================
// 刮削出站代理
// ============================================================

// MetadataProxyEnvVar 是刮削代理的部署层覆盖变量：设置后优先级高于站点设置，
// 便于在容器/无 UI 环境里统一指定出口。
const MetadataProxyEnvVar = "NOWEN_METADATA_PROXY"

// maskedProxyPassword 是回显给前端时替换真实密码的占位符。
// 前端原样回传时再换回已保存的密码，避免明文密码经过网络与页面。
const maskedProxyPassword = "***"

// MetadataProxyRaw 返回代理地址原文（可能带掩码或非法内容），供设置页回显。
func MetadataProxyRaw() string {
	if v := strings.TrimSpace(os.Getenv(MetadataProxyEnvVar)); v != "" {
		return v
	}
	return strings.TrimSpace(loadSiteConfig().MetadataProxy)
}

// MetadataProxyFromEnv 报告当前生效的代理是否来自环境变量覆盖。
func MetadataProxyFromEnv() bool {
	return strings.TrimSpace(os.Getenv(MetadataProxyEnvVar)) != ""
}

// IsMetadataProxyEnabled 返回代理开关是否打开。未显式配置时视为开启，
// 是否真的使用代理仍取决于地址是否配置且合法。
func IsMetadataProxyEnabled() bool {
	cfg := loadSiteConfig()
	if cfg.MetadataProxyEnabled != nil {
		return *cfg.MetadataProxyEnabled
	}
	return true
}

// IsSourceProxyEnabled 返回「在线书源是否复用同一代理」的开关。
// 未显式配置时视为开启：配了代理就两个场景一起走，关掉只会让书源回到直连。
func IsSourceProxyEnabled() bool {
	cfg := loadSiteConfig()
	if cfg.SourceProxyEnabled != nil {
		return *cfg.SourceProxyEnabled
	}
	return true
}

// MetadataProxyAddress 返回规范化后的代理地址，不考虑开关。
// 地址为空或格式非法时返回空串；供「刮削」与「在线书源」两处按各自的开关取用。
func MetadataProxyAddress() string {
	normalized, err := NormalizeMetadataProxyURL(MetadataProxyRaw())
	if err != nil {
		return ""
	}
	return normalized
}

// GetMetadataProxy 返回规范化后可直接使用的代理地址（刮削链路，受总开关约束）。
// 关闭开关、未配置或格式非法时返回空串（此时调用方按直连处理，不报错中断刮削）。
func GetMetadataProxy() string {
	if !IsMetadataProxyEnabled() {
		return ""
	}
	return MetadataProxyAddress()
}

// GetMetadataProxyBypass 返回直连名单（已小写、去重、去掉通配前缀）。
func GetMetadataProxyBypass() []string {
	return parseMetadataProxyBypass(loadSiteConfig().MetadataProxyBypass)
}

// parseMetadataProxyBypass 把「逗号/空格/换行分隔」的名单解析成规范化的域名后缀列表。
// 允许直接粘贴整条 URL 或 *.example.com 这类写法，最终只保留可比较的主机名部分。
func parseMetadataProxyBypass(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	fields := strings.FieldsFunc(raw, func(r rune) bool {
		switch r {
		case ',', ';', '，', '；', ' ', '\t', '\n', '\r':
			return true
		}
		return false
	})
	out := make([]string, 0, len(fields))
	seen := make(map[string]bool, len(fields))
	for _, field := range fields {
		item := strings.ToLower(strings.TrimSpace(field))
		if item == "" {
			continue
		}
		// 允许直接粘贴整条 URL，只取主机名。
		if u, err := url.Parse(item); err == nil && u.Host != "" {
			item = strings.ToLower(u.Hostname())
		}
		item = strings.TrimPrefix(item, "*.")
		item = strings.TrimPrefix(item, ".")
		item = strings.TrimSuffix(item, ".")
		if item == "" || seen[item] {
			continue
		}
		seen[item] = true
		out = append(out, item)
	}
	return out
}

// ShouldBypassMetadataProxy 判断主机是否命中直连名单。
func ShouldBypassMetadataProxy(host string) bool {
	return proxyBypassMatches(host, GetMetadataProxyBypass())
}

// proxyBypassMatches 的匹配规则是「等于」或「以 .后缀 结尾」，
// 所以 example.com 能匹配 a.example.com，但不会误匹配 notexample.com。
func proxyBypassMatches(host string, suffixes []string) bool {
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" || len(suffixes) == 0 {
		return false
	}
	// host 可能带端口。
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = strings.ToLower(h)
	}
	for _, suffix := range suffixes {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}

// NormalizeMetadataProxyURL 校验并规范化代理地址。
// 允许省略协议（默认 http://），支持 http / https / socks5 / socks5h，
// 可带账号密码。路径与查询串会被丢弃——代理地址只需要协议、凭证和主机端口。
func NormalizeMetadataProxyURL(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", fmt.Errorf("代理地址为空")
	}
	if !strings.Contains(raw, "://") {
		raw = "http://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil {
		return "", fmt.Errorf("代理地址格式不合法")
	}
	switch strings.ToLower(u.Scheme) {
	case "http", "https", "socks5", "socks5h":
	default:
		return "", fmt.Errorf("不支持的代理协议 %q，只支持 http / https / socks5", u.Scheme)
	}
	if u.Host == "" || u.Hostname() == "" {
		return "", fmt.Errorf("代理地址缺少主机名或端口")
	}
	u.Scheme = strings.ToLower(u.Scheme)
	u.Path = ""
	u.RawPath = ""
	u.RawQuery = ""
	u.Fragment = ""
	return u.String(), nil
}

// MaskMetadataProxyURL 把地址里的密码替换成占位符，用于回显。
// 不用 url.UserPassword 是因为它会把 * 转义成 %2A，回显出来是一串难看的编码；
// 这里按「协议://用户名:***@主机端口」手工拼接，保证界面上看到的就是三个星号。
func MaskMetadataProxyURL(raw string) string {
	original := strings.TrimSpace(raw)
	if original == "" {
		return ""
	}
	parseTarget := original
	if !strings.Contains(parseTarget, "://") {
		parseTarget = "http://" + parseTarget
	}
	u, err := url.Parse(parseTarget)
	if err != nil || u.Host == "" || u.User == nil {
		return original
	}
	if _, hasPassword := u.User.Password(); !hasPassword {
		return original
	}
	username := url.User(u.User.Username()).String()
	return strings.ToLower(u.Scheme) + "://" + username + ":" + maskedProxyPassword + "@" + u.Host
}

// ProxyURLHasPassword 报告地址里是否带了真实密码（掩码占位符不算），供设置页显示「已配置」。
func ProxyURLHasPassword(raw string) bool {
	parseTarget := strings.TrimSpace(raw)
	if parseTarget == "" {
		return false
	}
	if !strings.Contains(parseTarget, "://") {
		parseTarget = "http://" + parseTarget
	}
	u, err := url.Parse(parseTarget)
	if err != nil || u.User == nil {
		return false
	}
	password, hasPassword := u.User.Password()
	return hasPassword && password != maskedProxyPassword
}

// MergeMetadataProxyPassword 把前端回传的掩码占位符换回已保存的密码。
// 前端只拿到 ***，直接保存会把真实密码覆盖成三个星号。
func MergeMetadataProxyPassword(incoming, stored string) string {
	incoming = strings.TrimSpace(incoming)
	stored = strings.TrimSpace(stored)
	if incoming == "" || stored == "" {
		return incoming
	}
	parseOf := func(s string) (*url.URL, error) {
		if !strings.Contains(s, "://") {
			s = "http://" + s
		}
		return url.Parse(s)
	}
	iu, err := parseOf(incoming)
	if err != nil || iu.User == nil {
		return incoming
	}
	password, hasPassword := iu.User.Password()
	if !hasPassword || password != maskedProxyPassword {
		return incoming
	}
	su, err := parseOf(stored)
	if err != nil || su.User == nil {
		return incoming
	}
	storedPassword, hasStoredPassword := su.User.Password()
	if !hasStoredPassword {
		return incoming
	}
	iu.User = url.UserPassword(iu.User.Username(), storedPassword)
	return iu.String()
}

// IsLocalMetadataEnabled 返回是否自动读取本地内嵌元数据（ComicInfo.xml / epub OPF）。
// 未显式配置时默认开启，保持原有的「入库即读元数据」行为。
func IsLocalMetadataEnabled() bool {
	cfg := loadSiteConfig()
	if cfg.LocalMetadataEnabled != nil {
		return *cfg.LocalMetadataEnabled
	}
	return true
}

// GetTagScript 返回标签繁简转换方向：""/"off" 不转换、"t2s" 繁转简、"s2t" 简转繁。
func GetTagScript() string {
	cfg := loadSiteConfig()
	switch strings.ToLower(strings.TrimSpace(cfg.TagScript)) {
	case "t2s":
		return "t2s"
	case "s2t":
		return "s2t"
	default:
		return ""
	}
}

// GetTitleScript 返回书名标题繁简转换方向：""/"off" 不转换、"t2s" 繁转简、"s2t" 简转繁。
// 独立于 GetTagScript：只作用于入库书名，供扫描器与扫描规则引擎使用。
func GetTitleScript() string {
	cfg := loadSiteConfig()
	switch strings.ToLower(strings.TrimSpace(cfg.TitleScript)) {
	case "t2s":
		return "t2s"
	case "s2t":
		return "s2t"
	default:
		return ""
	}
}

// GetBikaCredentials 返回哔咔刮削源账号密码。
// 优先级：环境变量 NOWEN_BIKA_EMAIL / NOWEN_BIKA_PASSWORD > site-config.json。
func GetBikaCredentials() (email, password string) {
	email = strings.TrimSpace(os.Getenv("NOWEN_BIKA_EMAIL"))
	password = os.Getenv("NOWEN_BIKA_PASSWORD")
	cfg := loadSiteConfig()
	if email == "" {
		email = strings.TrimSpace(cfg.BikaEmail)
	}
	if password == "" {
		password = cfg.BikaPassword
	}
	return email, password
}

// GetBikaAPIOverride 返回自定义哔咔 API 基址；留空表示使用默认线路策略。
func GetBikaAPIOverride() string {
	if v := strings.TrimSpace(os.Getenv("NOWEN_BIKA_API")); v != "" {
		return strings.TrimRight(v, "/")
	}
	return strings.TrimRight(strings.TrimSpace(loadSiteConfig().BikaAPI), "/")
}

// GetJMAPIOverride 返回自定义禁漫 API 基址；留空表示使用内置域名轮询。
// 环境变量 NOWEN_JM_API 优先；NOWEN_JM_BASE 是旧版 HTML 实现的遗留变量，这里兼容。
func GetJMAPIOverride() string {
	for _, key := range []string{"NOWEN_JM_API", "NOWEN_JM_BASE"} {
		if value := strings.TrimSpace(os.Getenv(key)); value != "" {
			return strings.TrimRight(value, "/")
		}
	}
	return strings.TrimRight(strings.TrimSpace(loadSiteConfig().JmAPI), "/")
}

// GetJMImageOverride 返回自定义禁漫图床基址；留空表示使用内置图床列表。
func GetJMImageOverride() string {
	if value := strings.TrimSpace(os.Getenv("NOWEN_JM_IMAGE")); value != "" {
		return strings.TrimRight(value, "/")
	}
	return strings.TrimRight(strings.TrimSpace(loadSiteConfig().JmImage), "/")
}

// GetPdfRendererPath 返回用户配置的 PDF 渲染工具路径（目录或可执行文件）。
// 优先级：环境变量 PDF_RENDERER > site-config.json > 空字符串
func GetPdfRendererPath() string {
	if p := strings.TrimSpace(os.Getenv("PDF_RENDERER")); p != "" {
		return p
	}
	return strings.TrimSpace(loadSiteConfig().PdfRendererPath)
}

// ResolvePdfTool 在用户配置的目录/文件中查找指定 PDF 工具的可执行路径。
// 找不到时返回空字符串（调用方可继续 fallback 到 exec.LookPath）。
//
// name: 工具名（不带扩展名），例如 "mutool"、"pdftoppm"、"pdfinfo"、"convert"。
func ResolvePdfTool(name string) string {
	if name == "" {
		return ""
	}
	raw := GetPdfRendererPath()
	if raw == "" {
		return ""
	}

	sep := ":"
	if filepath.Separator == '\\' {
		sep = ";"
	}
	candidates := strings.Split(raw, sep)

	// Windows 下尝试加 .exe 扩展
	exeExts := []string{""}
	if filepath.Separator == '\\' {
		exeExts = []string{"", ".exe", ".bat", ".cmd"}
	}

	for _, c := range candidates {
		c = strings.TrimSpace(c)
		if c == "" {
			continue
		}

		info, err := os.Stat(c)
		if err == nil && !info.IsDir() {
			// 直接指向文件：仅当文件名（去扩展）匹配 name 时返回
			base := strings.ToLower(strings.TrimSuffix(filepath.Base(c), filepath.Ext(c)))
			if base == strings.ToLower(name) {
				return c
			}
			continue
		}

		// 当作目录处理（即便 stat 失败也尝试拼接，让 os.Stat 给出最终判断）
		for _, ext := range exeExts {
			candidate := filepath.Join(c, name+ext)
			if st, err := os.Stat(candidate); err == nil && !st.IsDir() {
				return candidate
			}
		}
	}
	return ""
}

// LookPdfTool 在用户配置目录优先查找指定 PDF 工具，找不到再回退 exec.LookPath。
// 注意：本函数定义在 config 包，避免 archive 包反向依赖；调用方传入查询结果即可。
// 返回 (路径, 是否找到)。
func LookPdfTool(name string, lookPath func(string) (string, error)) (string, bool) {
	if p := ResolvePdfTool(name); p != "" && isUsablePdfTool(name, p, runtime.GOOS) {
		return p, true
	}
	if lookPath == nil {
		return "", false
	}
	if p, err := lookPath(name); err == nil && p != "" && isUsablePdfTool(name, p, runtime.GOOS) {
		return p, true
	}
	return "", false
}

func isUsablePdfTool(name, toolPath, goos string) bool {
	if !strings.EqualFold(name, "convert") || goos != "windows" {
		return true
	}
	path := strings.ToLower(strings.ReplaceAll(toolPath, `\`, "/"))
	return !strings.Contains(path, "/windows/system32/") &&
		!strings.Contains(path, "/windows/syswow64/")
}

// DatabaseURL returns the SQLite database path.
// Priority: DATABASE_URL env > default ./data/nowen-reader.db
func DatabaseURL() string {
	if u := os.Getenv("DATABASE_URL"); u != "" {
		return u
	}
	cwd, _ := os.Getwd()
	return filepath.Join(cwd, "data", "nowen-reader.db")
}

// Supported file extensions
var (
	SupportedExtensions = []string{".zip", ".cbz", ".cbr", ".rar", ".7z", ".cb7", ".pdf", ".azw3"}
	NovelExtensions     = []string{".txt", ".epub", ".mobi", ".azw3", ".html", ".htm", ".pdf"}
	ImageExtensions     = []string{".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".avif"}
)

// IsSupportedArchive checks if a filename has a supported archive extension.
func IsSupportedArchive(filename string) bool {
	ext := strings.ToLower(filepath.Ext(filename))
	for _, e := range SupportedExtensions {
		if ext == e {
			return true
		}
	}
	return false
}

// IsNovelFile checks if a filename is a supported novel/ebook extension.
func IsNovelFile(filename string) bool {
	ext := strings.ToLower(filepath.Ext(filename))
	for _, e := range NovelExtensions {
		if ext == e {
			return true
		}
	}
	return false
}

// IsSupportedFile checks if a filename is any supported format (archive or novel).
func IsSupportedFile(filename string) bool {
	return IsSupportedArchive(filename) || IsNovelFile(filename)
}

// IsImageFile checks if a filename has a supported image extension.
func IsImageFile(filename string) bool {
	ext := strings.ToLower(filepath.Ext(filename))
	for _, e := range ImageExtensions {
		if ext == e {
			return true
		}
	}
	return false
}

// NormalizeBasePath normalizes a raw base path input.
// Rules:
// - Empty string or "/" returns "/"
// - Non-root path MUST start with "/" and MUST NOT end with "/"
// - Cleans redundant multiple slashes (e.g. "//reader//" -> "/reader")
// - Rejects invalid inputs (http://, https://, ?, #, .., \, control characters)
func NormalizeBasePath(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || raw == "/" {
		return "/", nil
	}

	// Validation checks
	if strings.Contains(raw, "http://") || strings.Contains(raw, "https://") {
		return "", fmt.Errorf("BASE_PATH cannot contain protocol (http:// or https://): %q", raw)
	}
	if strings.ContainsAny(raw, "?#\\") {
		return "", fmt.Errorf("BASE_PATH contains invalid characters (?, #, or \\): %q", raw)
	}
	if strings.Contains(raw, "..") {
		return "", fmt.Errorf("BASE_PATH cannot contain path traversal '..': %q", raw)
	}
	for _, r := range raw {
		if r < 32 || r == 127 {
			return "", fmt.Errorf("BASE_PATH contains control characters: %q", raw)
		}
	}

	// Split by slashes and filter empty parts
	parts := strings.Split(raw, "/")
	var cleanParts []string
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p != "" {
			cleanParts = append(cleanParts, p)
		}
	}

	if len(cleanParts) == 0 {
		return "/", nil
	}

	return "/" + strings.Join(cleanParts, "/"), nil
}

// BasePath returns the normalized base path from the BASE_PATH environment variable.
// Returns "/" by default. If the environment variable contains an invalid path, it panics.
func BasePath() string {
	raw := os.Getenv("BASE_PATH")
	bp, err := NormalizeBasePath(raw)
	if err != nil {
		panic(fmt.Sprintf("invalid BASE_PATH environment variable: %v", err))
	}
	return bp
}

// TrustProxyHeaders reports whether reverse-proxy forwarding headers should be
// used to build externally visible absolute URLs. It is disabled by default so
// direct clients cannot spoof OPDS links with X-Forwarded-* headers.
func TrustProxyHeaders() bool {
	value := strings.TrimSpace(os.Getenv("TRUST_PROXY_HEADERS"))
	trusted, err := strconv.ParseBool(value)
	return err == nil && trusted
}

// JoinBasePath joins the BasePath with a relative or absolute subpath.
// If BasePath is "/", JoinBasePath("/api/health") -> "/api/health".
// If BasePath is "/reader", JoinBasePath("/api/health") -> "/reader/api/health".
func JoinBasePath(subPath string) string {
	bp := BasePath()
	if bp == "/" {
		if subPath == "" {
			return "/"
		}
		if !strings.HasPrefix(subPath, "/") {
			return "/" + subPath
		}
		return subPath
	}

	if subPath == "" || subPath == "/" {
		return bp
	}

	if !strings.HasPrefix(subPath, "/") {
		subPath = "/" + subPath
	}
	return bp + subPath
}
