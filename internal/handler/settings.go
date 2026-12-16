package handler

import (
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/service"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// SettingsHandler handles site settings API endpoints.
type SettingsHandler struct{}

// NewSettingsHandler creates a new SettingsHandler.
func NewSettingsHandler() *SettingsHandler {
	return &SettingsHandler{}
}

// SiteConfigResponse is the full settings response.
type SiteConfigResponse struct {
	SiteName             string   `json:"siteName"`
	SiteIcon             string   `json:"siteIcon"`
	ComicsDir            string   `json:"comicsDir"`
	ExtraComicsDirs      []string `json:"extraComicsDirs"`
	NovelsDir            string   `json:"novelsDir"`
	ExtraNovelsDirs      []string `json:"extraNovelsDirs"`
	ThumbnailWidth       int      `json:"thumbnailWidth"`
	ThumbnailHeight      int      `json:"thumbnailHeight"`
	PageSize             int      `json:"pageSize"`
	Language             string   `json:"language"`
	Theme                string   `json:"theme"`
	RegistrationMode     string   `json:"registrationMode"`
	ScraperEnabled       bool     `json:"scraperEnabled"`
	AdultSourcesEnabled  bool     `json:"adultSourcesEnabled"`
	LocalMetadataEnabled bool     `json:"localMetadataEnabled"`
	// 被站点关闭的刮削数据源 ID 列表；空列表表示全部启用。
	MetadataDisabledSources []string `json:"metadataDisabledSources"`
	// 出站代理（刮削 + 在线书源共用同一地址，各自开关）：
	// 地址回显时密码替换成 ***，用 hasPassword 标记是否已配置。
	MetadataProxy            string `json:"metadataProxy"`
	MetadataProxyPasswordSet bool   `json:"metadataProxyPasswordSet"`
	MetadataProxyEnabled     bool   `json:"metadataProxyEnabled"`
	SourceProxyEnabled       bool   `json:"sourceProxyEnabled"`
	MetadataProxyBypass      string `json:"metadataProxyBypass"`
	MetadataProxyFromEnv     bool   `json:"metadataProxyFromEnv"`
	// 实际生效的地址（已掩码），空表示当前按直连处理。
	MetadataProxyEffective string `json:"metadataProxyEffective"`
	// 已保存地址不合法时给出原因，前端直接提示，不必等下一次刮削失败。
	MetadataProxyError  string `json:"metadataProxyError"`
	EbookTypeAutoDetect string `json:"ebookTypeAutoDetect"` // off | comics | all
	PdfRendererPath     string `json:"pdfRendererPath"`     // PDF 渲染外部工具路径
	TagScript           string `json:"tagScript"`           // 标签繁简：off | t2s | s2t
	TitleScript         string `json:"titleScript"`         // 书名繁简：off | t2s | s2t
	// 哔咔（Bika）刮削源凭据。密码只回传「是否已配置」，永不回显明文。
	BikaEmail       string `json:"bikaEmail"`
	BikaPasswordSet bool   `json:"bikaPasswordSet"`
	BikaAPI         string `json:"bikaApi"`
	// 禁漫（JM）可选域名覆盖；留空使用内置域名轮询。
	JmAPI   string `json:"jmApi"`
	JmImage string `json:"jmImage"`
	// 阅读页画质压缩（站点级默认值与总开关）。
	PageCompressEnabled       bool `json:"pageCompressEnabled"`
	PageCompressClientEnabled bool `json:"pageCompressClientEnabled"`
	PageCompressThresholdKB   int  `json:"pageCompressThresholdKB"`
	PageCompressMaxWidth      int  `json:"pageCompressMaxWidth"`
	PageCompressQuality       int  `json:"pageCompressQuality"`
	PageCompressTargetKB      int  `json:"pageCompressTargetKB"`
	// 站内阅读页的默认画质档：original | clarity | balanced | saver（不再暴露具体参数）。
	PageCompressMode string `json:"pageCompressMode"`
	// 公开分享页的在线阅读画质：original | clarity | balanced | saver。
	SharePageCompressMode string `json:"sharePageCompressMode"`
}

// GET /api/site-settings — Get site settings
func (h *SettingsHandler) GetSettings(c *gin.Context) {
	cfg := config.GetSiteConfig()

	// Apply defaults
	comicsDir := cfg.ComicsDir
	if comicsDir == "" {
		if d := os.Getenv("COMICS_DIR"); d != "" {
			comicsDir = d
		} else {
			cwd, _ := os.Getwd()
			comicsDir = filepath.Join(cwd, "comics")
		}
	}

	extraDirs := cfg.ExtraComicsDirs
	if extraDirs == nil {
		extraDirs = []string{}
	}

	// 电子书目录
	novelsDir := cfg.NovelsDir
	if novelsDir == "" {
		if d := os.Getenv("NOVELS_DIR"); d != "" {
			novelsDir = d
		} else {
			cwd, _ := os.Getwd()
			novelsDir = filepath.Join(cwd, "novels")
		}
	}

	extraNovelsDirs := cfg.ExtraNovelsDirs
	if extraNovelsDirs == nil {
		extraNovelsDirs = []string{}
	}

	resp := SiteConfigResponse{
		SiteName:             config.GetSiteName(),
		SiteIcon:             config.GetSiteIcon(),
		ComicsDir:            comicsDir,
		ExtraComicsDirs:      extraDirs,
		NovelsDir:            novelsDir,
		ExtraNovelsDirs:      extraNovelsDirs,
		ThumbnailWidth:       config.GetThumbnailWidth(),
		ThumbnailHeight:      config.GetThumbnailHeight(),
		PageSize:             config.GetPageSize(),
		Language:             cfg.Language,
		Theme:                cfg.Theme,
		RegistrationMode:     config.GetRegistrationMode(),
		ScraperEnabled:       config.IsScraperEnabled(),
		AdultSourcesEnabled:  config.IsAdultSourcesEnabled(),
		LocalMetadataEnabled: config.IsLocalMetadataEnabled(),
		MetadataDisabledSources: func() []string {
			if cfg.MetadataDisabledSources == nil {
				return []string{}
			}
			return cfg.MetadataDisabledSources
		}(),
		EbookTypeAutoDetect: cfg.ScannerConfig.EbookAutoDetectMode(),
		PdfRendererPath:     cfg.PdfRendererPath,
		TagScript:           config.GetTagScript(),
		TitleScript:         config.GetTitleScript(),
		BikaEmail:           cfg.BikaEmail,
		BikaPasswordSet:     cfg.BikaPassword != "",
		BikaAPI:             cfg.BikaAPI,
		JmAPI:               cfg.JmAPI,
		JmImage:             cfg.JmImage,

		PageCompressEnabled:       config.GetPageCompressEnabled(),
		PageCompressClientEnabled: config.GetPageCompressClientEnabled(),
		PageCompressThresholdKB:   config.GetPageCompressThresholdKB(),
		PageCompressMaxWidth:      config.GetPageCompressMaxWidth(),
		PageCompressQuality:       config.GetPageCompressQuality(),
		PageCompressTargetKB:      config.GetPageCompressTargetKB(),
		PageCompressMode:          config.GetPageCompressMode(),
		SharePageCompressMode:     config.GetSharePageCompressMode(),
	}

	// 代理信息：地址按原文回显（密码掩码），另给出「实际生效」与「格式是否合法」，
	// 便于前端区分「没配」「关了」「配错了」三种状态。
	proxyRaw := config.MetadataProxyRaw()
	resp.MetadataProxy = config.MaskMetadataProxyURL(proxyRaw)
	resp.MetadataProxyPasswordSet = config.ProxyURLHasPassword(proxyRaw)
	resp.MetadataProxyEnabled = config.IsMetadataProxyEnabled()
	resp.SourceProxyEnabled = config.IsSourceProxyEnabled()
	resp.MetadataProxyBypass = cfg.MetadataProxyBypass
	resp.MetadataProxyFromEnv = config.MetadataProxyFromEnv()
	if proxyRaw != "" {
		if _, err := config.NormalizeMetadataProxyURL(proxyRaw); err != nil {
			resp.MetadataProxyError = err.Error()
		}
	}
	// 回显「已配置且合法」的地址，是否真正生效由两个场景开关决定，前端自行组合。
	resp.MetadataProxyEffective = config.MaskMetadataProxyURL(config.MetadataProxyAddress())

	if resp.TagScript == "" {
		resp.TagScript = "off"
	}
	if resp.TitleScript == "" {
		resp.TitleScript = "off"
	}
	if resp.Language == "" {
		resp.Language = "auto"
	}
	if resp.Theme == "" {
		resp.Theme = "dark"
	}

	c.JSON(http.StatusOK, resp)
}

// PUT /api/site-settings — Update site settings
func (h *SettingsHandler) UpdateSettings(c *gin.Context) {
	var body struct {
		SiteName             *string  `json:"siteName"`
		ComicsDir            *string  `json:"comicsDir"`
		ExtraComicsDirs      []string `json:"extraComicsDirs"`
		NovelsDir            *string  `json:"novelsDir"`
		ExtraNovelsDirs      []string `json:"extraNovelsDirs"`
		ThumbnailWidth       *int     `json:"thumbnailWidth"`
		ThumbnailHeight      *int     `json:"thumbnailHeight"`
		PageSize             *int     `json:"pageSize"`
		Language             *string  `json:"language"`
		Theme                *string  `json:"theme"`
		RegistrationMode     *string  `json:"registrationMode"`
		ScraperEnabled       *bool    `json:"scraperEnabled"`
		AdultSourcesEnabled  *bool    `json:"adultSourcesEnabled"`
		LocalMetadataEnabled *bool    `json:"localMetadataEnabled"`
		// nil 表示不修改；传入数组则整表替换被禁用的数据源。
		MetadataDisabledSources *[]string `json:"metadataDisabledSources"`
		// 出站代理：传空串表示清空（恢复直连）；密码可用 *** 占位表示沿用已保存的值。
		MetadataProxy             *string `json:"metadataProxy"`
		MetadataProxyEnabled      *bool   `json:"metadataProxyEnabled"`
		SourceProxyEnabled        *bool   `json:"sourceProxyEnabled"`
		MetadataProxyBypass       *string `json:"metadataProxyBypass"`
		EbookTypeAutoDetect       *string `json:"ebookTypeAutoDetect"`
		PdfRendererPath           *string `json:"pdfRendererPath"`
		TagScript                 *string `json:"tagScript"`
		TitleScript               *string `json:"titleScript"`
		BikaEmail                 *string `json:"bikaEmail"`
		BikaPassword              *string `json:"bikaPassword"` // 留空表示不修改
		BikaAPI                   *string `json:"bikaApi"`
		JmAPI                     *string `json:"jmApi"`
		JmImage                   *string `json:"jmImage"`
		PageCompressEnabled       *bool   `json:"pageCompressEnabled"`
		PageCompressClientEnabled *bool   `json:"pageCompressClientEnabled"`
		PageCompressThresholdKB   *int    `json:"pageCompressThresholdKB"`
		PageCompressMaxWidth      *int    `json:"pageCompressMaxWidth"`
		PageCompressQuality       *int    `json:"pageCompressQuality"`
		PageCompressTargetKB      *int    `json:"pageCompressTargetKB"`
		PageCompressMode          *string `json:"pageCompressMode"`
		SharePageCompressMode     *string `json:"sharePageCompressMode"`
		// ConvertExistingTags 为 true 时，保存后立刻把库里已有标签也转成目标字形。
		ConvertExistingTags bool `json:"convertExistingTags"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Invalid request body"})
		return
	}

	// Load current config and apply updates
	current := config.GetSiteConfig()

	if body.SiteName != nil {
		current.SiteName = *body.SiteName
	}
	if body.ComicsDir != nil {
		current.ComicsDir = *body.ComicsDir
	}
	if body.ExtraComicsDirs != nil {
		current.ExtraComicsDirs = body.ExtraComicsDirs
	}
	if body.NovelsDir != nil {
		current.NovelsDir = *body.NovelsDir
	}
	if body.ExtraNovelsDirs != nil {
		current.ExtraNovelsDirs = body.ExtraNovelsDirs
	}
	if body.ThumbnailWidth != nil && *body.ThumbnailWidth > 0 {
		current.ThumbnailWidth = *body.ThumbnailWidth
	}
	if body.ThumbnailHeight != nil && *body.ThumbnailHeight > 0 {
		current.ThumbnailHeight = *body.ThumbnailHeight
	}
	if body.PageSize != nil && *body.PageSize > 0 {
		current.PageSize = *body.PageSize
	}
	if body.Language != nil {
		current.Language = *body.Language
	}
	if body.Theme != nil {
		current.Theme = *body.Theme
	}
	if body.RegistrationMode != nil {
		mode := *body.RegistrationMode
		if mode == "open" || mode == "invite" || mode == "closed" {
			current.RegistrationMode = mode
		}
	}
	if body.ScraperEnabled != nil {
		current.ScraperEnabled = body.ScraperEnabled
	}
	if body.AdultSourcesEnabled != nil {
		current.AdultSourcesEnabled = body.AdultSourcesEnabled
	}
	if body.LocalMetadataEnabled != nil {
		current.LocalMetadataEnabled = body.LocalMetadataEnabled
	}
	if body.MetadataDisabledSources != nil {
		// 只保留已注册的源 ID，顺带去重与规整大小写，避免脏数据写进配置。
		known := map[string]bool{}
		for _, id := range service.MetadataProviderIDs() {
			known[strings.ToLower(id)] = true
		}
		clean := make([]string, 0, len(*body.MetadataDisabledSources))
		seen := map[string]bool{}
		for _, raw := range *body.MetadataDisabledSources {
			id := strings.ToLower(strings.TrimSpace(raw))
			if id == "" || !known[id] || seen[id] {
				continue
			}
			seen[id] = true
			clean = append(clean, id)
		}
		current.MetadataDisabledSources = clean
	}
	if body.MetadataProxyEnabled != nil {
		enabled := *body.MetadataProxyEnabled
		current.MetadataProxyEnabled = &enabled
	}
	if body.SourceProxyEnabled != nil {
		enabled := *body.SourceProxyEnabled
		current.SourceProxyEnabled = &enabled
	}
	if body.MetadataProxy != nil {
		if strings.TrimSpace(*body.MetadataProxy) == "" {
			// 清空地址同时把开关收回默认，避免留下「开着但没地址」的暧昧状态。
			current.MetadataProxy = ""
			current.MetadataProxyEnabled = nil
		} else {
			// 前端回传的是掩码后的地址，先把 *** 换回已保存的密码再校验。
			merged := config.MergeMetadataProxyPassword(*body.MetadataProxy, current.MetadataProxy)
			normalized, proxyErr := config.NormalizeMetadataProxyURL(merged)
			if proxyErr != nil {
				c.JSON(http.StatusBadRequest, gin.H{
					"error":  "代理地址不合法",
					"detail": proxyErr.Error(),
					"field":  "metadataProxy",
				})
				return
			}
			current.MetadataProxy = normalized
		}
	}
	if body.MetadataProxyBypass != nil {
		current.MetadataProxyBypass = strings.TrimSpace(*body.MetadataProxyBypass)
	}
	if body.EbookTypeAutoDetect != nil {
		mode := *body.EbookTypeAutoDetect
		if mode == "off" || mode == "comics" || mode == "all" {
			if current.ScannerConfig == nil {
				current.ScannerConfig = &config.ScannerConfig{}
			}
			current.ScannerConfig.EbookTypeAutoDetect = mode
		}
	}
	if body.PdfRendererPath != nil {
		current.PdfRendererPath = strings.TrimSpace(*body.PdfRendererPath)
	}
	if body.TagScript != nil {
		switch strings.ToLower(strings.TrimSpace(*body.TagScript)) {
		case "t2s", "s2t":
			current.TagScript = strings.ToLower(strings.TrimSpace(*body.TagScript))
		default:
			current.TagScript = "off"
		}
	}
	if body.TitleScript != nil {
		switch strings.ToLower(strings.TrimSpace(*body.TitleScript)) {
		case "t2s", "s2t":
			current.TitleScript = strings.ToLower(strings.TrimSpace(*body.TitleScript))
		default:
			current.TitleScript = "off"
		}
	}

	credentialsChanged := false
	if body.BikaEmail != nil {
		trimmed := strings.TrimSpace(*body.BikaEmail)
		if trimmed != current.BikaEmail {
			current.BikaEmail = trimmed
			credentialsChanged = true
		}
	}
	if body.BikaPassword != nil && *body.BikaPassword != "" {
		if *body.BikaPassword != current.BikaPassword {
			current.BikaPassword = *body.BikaPassword
			credentialsChanged = true
		}
	}
	if body.BikaAPI != nil {
		current.BikaAPI = strings.TrimRight(strings.TrimSpace(*body.BikaAPI), "/")
	}
	if body.JmAPI != nil {
		current.JmAPI = strings.TrimRight(strings.TrimSpace(*body.JmAPI), "/")
	}
	if body.JmImage != nil {
		current.JmImage = strings.TrimRight(strings.TrimSpace(*body.JmImage), "/")
	}
	// 阅读页压缩：数值一律夹到合法范围，避免存进一个能把机器拖死的值。
	if body.PageCompressEnabled != nil {
		enabled := *body.PageCompressEnabled
		current.PageCompressEnabled = &enabled
	}
	if body.PageCompressClientEnabled != nil {
		enabled := *body.PageCompressClientEnabled
		current.PageCompressClientEnabled = &enabled
	}
	if body.PageCompressThresholdKB != nil {
		current.PageCompressThresholdKB = config.ClampPageCompressThresholdKB(*body.PageCompressThresholdKB)
	}
	if body.PageCompressMaxWidth != nil {
		current.PageCompressMaxWidth = config.ClampPageCompressMaxWidth(*body.PageCompressMaxWidth)
	}
	if body.PageCompressQuality != nil {
		current.PageCompressQuality = config.ClampPageCompressQuality(*body.PageCompressQuality)
	}
	if body.PageCompressTargetKB != nil {
		current.PageCompressTargetKB = config.ClampPageCompressTargetKB(*body.PageCompressTargetKB)
	}
	if body.PageCompressMode != nil {
		mode := config.NormalizeCompressQualityMode(*body.PageCompressMode)
		current.PageCompressMode = mode
		// 兼容只认数值参数的旧客户端/接口调用方：同步写入该档位的参数，
		// 避免「界面选了省流、缺省参数还是均衡」这种两套行为。
		if preset := config.GetCompressQualityPreset(mode); preset.Enabled {
			current.PageCompressThresholdKB = preset.ThresholdKB
			current.PageCompressMaxWidth = preset.MaxWidth
			current.PageCompressQuality = preset.Quality
			current.PageCompressTargetKB = preset.TargetKB
		}
	}
	if body.SharePageCompressMode != nil {
		current.SharePageCompressMode = config.NormalizeSharePageCompressMode(*body.SharePageCompressMode)
	}
	if credentialsChanged {
		// 凭据变了，旧 token 必须作废，否则会一直沿用上一个账号的登录态。
		service.ResetBikaToken()
	}

	if err := config.SaveSiteConfig(&current); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{
			"error":  "Failed to save settings",
			"detail": err.Error(),
		})
		return
	}

	// 响应里的 config 必须脱敏，避免把哔咔密码、代理密码回传给前端。
	sanitized := current
	sanitized.BikaPassword = ""
	sanitized.MetadataProxy = config.MaskMetadataProxyURL(current.MetadataProxy)
	resp := gin.H{"success": true, "config": sanitized}
	if body.ConvertExistingTags && current.TagScript != "" && current.TagScript != "off" {
		if result, convErr := store.ConvertTagScript(current.TagScript); convErr != nil {
			resp["tagConversionError"] = convErr.Error()
		} else {
			resp["tagConversion"] = result
		}
	}
	c.JSON(http.StatusOK, resp)
}

// POST /api/site-settings/icon — Upload site icon
func (h *SettingsHandler) UploadIcon(c *gin.Context) {
	file, err := c.FormFile("file")
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请选择要上传的图标文件"})
		return
	}

	// 验证文件类型（不支持 SVG，存在 XSS 风险）
	ext := strings.ToLower(filepath.Ext(file.Filename))
	allowedExts := map[string]bool{
		".png": true, ".jpg": true, ".jpeg": true, ".webp": true,
	}
	if !allowedExts[ext] {
		c.JSON(http.StatusBadRequest, gin.H{"error": "不支持的文件格式，请上传 PNG、JPG 或 WebP 格式的图标"})
		return
	}

	// 验证文件大小（最大 2MB）
	if file.Size > 2*1024*1024 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "图标文件大小不能超过 2MB"})
		return
	}

	// 保存图标文件
	dataDir := config.DataDir()
	iconPath := filepath.Join(dataDir, "site-icon"+ext)

	// 删除旧的图标文件（如果有，且在安全目录内）
	oldIcon := config.GetSiteIcon()
	if oldIcon != "" && oldIcon != iconPath {
		cleanDataDir := filepath.Clean(dataDir)
		cleanOldIcon := filepath.Clean(oldIcon)
		if strings.HasPrefix(cleanOldIcon, cleanDataDir) {
			if err := os.Remove(oldIcon); err != nil {
				log.Printf("[settings] Failed to remove old icon: %v", err)
			}
		}
	}

	if err := c.SaveUploadedFile(file, iconPath); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存图标文件失败"})
		return
	}

	// 更新配置
	current := config.GetSiteConfig()
	current.SiteIcon = iconPath
	if err := config.SaveSiteConfig(&current); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存配置失败"})
		return
	}

	c.JSON(http.StatusOK, gin.H{"success": true, "iconPath": iconPath})
}

// GET /api/site-settings/icon — Get site icon
func (h *SettingsHandler) GetIcon(c *gin.Context) {
	iconPath := config.GetSiteIcon()
	if iconPath == "" {
		c.JSON(http.StatusNotFound, gin.H{"error": "未设置自定义图标"})
		return
	}

	// 检查文件是否存在
	if _, err := os.Stat(iconPath); os.IsNotExist(err) {
		c.JSON(http.StatusNotFound, gin.H{"error": "图标文件不存在"})
		return
	}

	// 根据扩展名设置 Content-Type
	ext := strings.ToLower(filepath.Ext(iconPath))
	contentTypes := map[string]string{
		".png":  "image/png",
		".jpg":  "image/jpeg",
		".jpeg": "image/jpeg",
		".svg":  "image/svg+xml",
		".webp": "image/webp",
	}
	contentType := contentTypes[ext]
	if contentType == "" {
		contentType = "application/octet-stream"
	}

	c.Header("Content-Type", contentType)
	c.Header("Cache-Control", "public, max-age=3600")
	c.File(iconPath)
}

// DELETE /api/site-settings/icon — Delete site icon (reset to default)
func (h *SettingsHandler) DeleteIcon(c *gin.Context) {
	iconPath := config.GetSiteIcon()
	if iconPath != "" {
		// 验证路径在安全目录内
		dataDir := config.DataDir()
		cleanDataDir := filepath.Clean(dataDir)
		cleanIconPath := filepath.Clean(iconPath)
		if strings.HasPrefix(cleanIconPath, cleanDataDir) {
			if err := os.Remove(iconPath); err != nil {
				log.Printf("[settings] Failed to remove icon: %v", err)
			}
		}
	}

	current := config.GetSiteConfig()
	current.SiteIcon = ""
	if err := config.SaveSiteConfig(&current); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存配置失败"})
		return
	}

	c.JSON(http.StatusOK, gin.H{"success": true})
}
