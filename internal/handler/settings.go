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
	EbookTypeAutoDetect  string   `json:"ebookTypeAutoDetect"` // off | comics | all
	PdfRendererPath      string   `json:"pdfRendererPath"`     // PDF 渲染外部工具路径
	TagScript            string   `json:"tagScript"`           // 标签繁简：off | t2s | s2t
	// 哔咔（Bika）刮削源凭据。密码只回传「是否已配置」，永不回显明文。
	BikaEmail       string `json:"bikaEmail"`
	BikaPasswordSet bool   `json:"bikaPasswordSet"`
	BikaAPI         string `json:"bikaApi"`
	// 禁漫（JM）可选域名覆盖；留空使用内置域名轮询。
	JmAPI   string `json:"jmApi"`
	JmImage string `json:"jmImage"`
	// 阅读页画质压缩（站点级默认值与总开关）。
	PageCompressEnabled     bool `json:"pageCompressEnabled"`
	PageCompressThresholdKB int  `json:"pageCompressThresholdKB"`
	PageCompressMaxWidth    int  `json:"pageCompressMaxWidth"`
	PageCompressQuality     int  `json:"pageCompressQuality"`
	PageCompressTargetKB    int  `json:"pageCompressTargetKB"`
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
		EbookTypeAutoDetect:  cfg.ScannerConfig.EbookAutoDetectMode(),
		PdfRendererPath:      cfg.PdfRendererPath,
		TagScript:            config.GetTagScript(),
		BikaEmail:            cfg.BikaEmail,
		BikaPasswordSet:      cfg.BikaPassword != "",
		BikaAPI:              cfg.BikaAPI,
		JmAPI:                cfg.JmAPI,
		JmImage:              cfg.JmImage,

		PageCompressEnabled:     config.GetPageCompressEnabled(),
		PageCompressThresholdKB: config.GetPageCompressThresholdKB(),
		PageCompressMaxWidth:    config.GetPageCompressMaxWidth(),
		PageCompressQuality:     config.GetPageCompressQuality(),
		PageCompressTargetKB:    config.GetPageCompressTargetKB(),
	}

	if resp.TagScript == "" {
		resp.TagScript = "off"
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
		SiteName                *string  `json:"siteName"`
		ComicsDir               *string  `json:"comicsDir"`
		ExtraComicsDirs         []string `json:"extraComicsDirs"`
		NovelsDir               *string  `json:"novelsDir"`
		ExtraNovelsDirs         []string `json:"extraNovelsDirs"`
		ThumbnailWidth          *int     `json:"thumbnailWidth"`
		ThumbnailHeight         *int     `json:"thumbnailHeight"`
		PageSize                *int     `json:"pageSize"`
		Language                *string  `json:"language"`
		Theme                   *string  `json:"theme"`
		RegistrationMode        *string  `json:"registrationMode"`
		ScraperEnabled          *bool    `json:"scraperEnabled"`
		AdultSourcesEnabled     *bool    `json:"adultSourcesEnabled"`
		LocalMetadataEnabled    *bool    `json:"localMetadataEnabled"`
		EbookTypeAutoDetect     *string  `json:"ebookTypeAutoDetect"`
		PdfRendererPath         *string  `json:"pdfRendererPath"`
		TagScript               *string  `json:"tagScript"`
		BikaEmail               *string  `json:"bikaEmail"`
		BikaPassword            *string  `json:"bikaPassword"` // 留空表示不修改
		BikaAPI                 *string  `json:"bikaApi"`
		JmAPI                   *string  `json:"jmApi"`
		JmImage                 *string  `json:"jmImage"`
		PageCompressEnabled     *bool    `json:"pageCompressEnabled"`
		PageCompressThresholdKB *int     `json:"pageCompressThresholdKB"`
		PageCompressMaxWidth    *int     `json:"pageCompressMaxWidth"`
		PageCompressQuality     *int     `json:"pageCompressQuality"`
		PageCompressTargetKB    *int     `json:"pageCompressTargetKB"`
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

	// 响应里的 config 必须脱敏，避免把哔咔密码回传给前端。
	sanitized := current
	sanitized.BikaPassword = ""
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
