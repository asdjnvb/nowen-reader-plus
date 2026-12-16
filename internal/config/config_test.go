package config

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSiteConfigPath(t *testing.T) {
	path := SiteConfigPath()
	if path == "" {
		t.Error("SiteConfigPath returned empty string")
	}
	if filepath.Ext(path) != ".json" {
		t.Errorf("Expected .json extension, got %s", filepath.Ext(path))
	}
}

func TestDataDir(t *testing.T) {
	// Default (no env)
	os.Unsetenv("DATA_DIR")
	dir := DataDir()
	if dir == "" {
		t.Error("DataDir returned empty string")
	}

	// With env
	t.Setenv("DATA_DIR", "/custom/data")
	dir = DataDir()
	if dir != "/custom/data" {
		t.Errorf("Expected '/custom/data', got '%s'", dir)
	}
}

func TestGetComicsDir(t *testing.T) {
	// Reset cache
	siteConfigCache = nil

	// Default (no env, no config file)
	os.Unsetenv("COMICS_DIR")
	dir := GetComicsDir()
	if dir == "" {
		t.Error("GetComicsDir returned empty string")
	}

	// With env override
	t.Setenv("COMICS_DIR", "/custom/comics")
	dir = GetComicsDir()
	if dir != "/custom/comics" {
		t.Errorf("Expected '/custom/comics', got '%s'", dir)
	}
}

func TestGetAllComicsDirs(t *testing.T) {
	siteConfigCache = nil
	os.Unsetenv("COMICS_DIR")

	dirs := GetAllComicsDirs()
	if len(dirs) == 0 {
		t.Error("GetAllComicsDirs returned empty slice")
	}

	// First dir should be the main comics dir
	if dirs[0] != GetComicsDir() {
		t.Errorf("First dir should be main comics dir")
	}
}

func TestSaveAndLoadSiteConfig(t *testing.T) {
	tmpDir := t.TempDir()
	t.Setenv("DATA_DIR", tmpDir)

	// Clear cache
	siteConfigCache = nil

	cfg := &SiteConfig{
		SiteName:        "TestReader",
		ComicsDir:       "/test/comics",
		ThumbnailWidth:  300,
		ThumbnailHeight: 420,
		PageSize:        12,
		Language:        "en",
		Theme:           "light",
	}

	if err := SaveSiteConfig(cfg); err != nil {
		t.Fatalf("SaveSiteConfig failed: %v", err)
	}

	// Verify file was created
	cfgPath := SiteConfigPath()
	if _, err := os.Stat(cfgPath); os.IsNotExist(err) {
		t.Fatal("Config file was not created")
	}

	// Clear cache and reload
	siteConfigCache = nil

	loaded := GetSiteConfig()
	if loaded.SiteName != "TestReader" {
		t.Errorf("Expected SiteName 'TestReader', got '%s'", loaded.SiteName)
	}
	if loaded.ThumbnailWidth != 300 {
		t.Errorf("Expected ThumbnailWidth 300, got %d", loaded.ThumbnailWidth)
	}
}

func TestDefaults(t *testing.T) {
	siteConfigCache = nil
	os.Unsetenv("DATA_DIR")

	if GetThumbnailWidth() != 400 {
		t.Errorf("Default ThumbnailWidth should be 400, got %d", GetThumbnailWidth())
	}
	if GetThumbnailHeight() != 560 {
		t.Errorf("Default ThumbnailHeight should be 560, got %d", GetThumbnailHeight())
	}
	if GetPageSize() != 24 {
		t.Errorf("Default PageSize should be 24, got %d", GetPageSize())
	}
	if GetSiteName() != "NowenReader" {
		t.Errorf("Default SiteName should be 'NowenReader', got '%s'", GetSiteName())
	}
}

func TestDatabaseURL(t *testing.T) {
	// Default
	os.Unsetenv("DATABASE_URL")
	url := DatabaseURL()
	if url == "" {
		t.Error("DatabaseURL returned empty string")
	}

	// With env override
	t.Setenv("DATABASE_URL", "/custom/db.sqlite")
	url = DatabaseURL()
	if url != "/custom/db.sqlite" {
		t.Errorf("Expected '/custom/db.sqlite', got '%s'", url)
	}
}

func TestSupportedExtensions(t *testing.T) {
	supported := []string{"test.zip", "test.cbz", "test.cbr", "test.rar", "test.7z", "test.cb7", "test.pdf", "test.azw3"}
	for _, f := range supported {
		if !IsSupportedArchive(f) {
			t.Errorf("Expected %s to be supported", f)
		}
	}

	unsupported := []string{"test.txt", "test.jpg", "test.doc", "test.mp4"}
	for _, f := range unsupported {
		if IsSupportedArchive(f) {
			t.Errorf("Expected %s to not be supported", f)
		}
	}
}

func TestUsablePdfToolRejectsWindowsSystemConvert(t *testing.T) {
	tests := []struct {
		name     string
		tool     string
		path     string
		goos     string
		expected bool
	}{
		{name: "system32 convert", tool: "convert", path: `C:\Windows\System32\convert.exe`, goos: "windows", expected: false},
		{name: "syswow64 convert", tool: "convert", path: `C:\Windows\SysWOW64\convert.exe`, goos: "windows", expected: false},
		{name: "imagemagick convert", tool: "convert", path: `C:\Program Files\ImageMagick\convert.exe`, goos: "windows", expected: true},
		{name: "non-windows convert", tool: "convert", path: "/usr/bin/convert", goos: "linux", expected: true},
		{name: "other renderer", tool: "pdftoppm", path: `C:\Windows\System32\pdftoppm.exe`, goos: "windows", expected: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if actual := isUsablePdfTool(tt.tool, tt.path, tt.goos); actual != tt.expected {
				t.Fatalf("isUsablePdfTool(%q, %q, %q) = %v, want %v", tt.tool, tt.path, tt.goos, actual, tt.expected)
			}
		})
	}
}

func TestImageExtensions(t *testing.T) {
	images := []string{"test.jpg", "test.jpeg", "test.png", "test.gif", "test.webp", "test.bmp", "test.avif"}
	for _, f := range images {
		if !IsImageFile(f) {
			t.Errorf("Expected %s to be an image", f)
		}
	}

	nonImages := []string{"test.txt", "test.zip", "test.html"}
	for _, f := range nonImages {
		if IsImageFile(f) {
			t.Errorf("Expected %s to not be an image", f)
		}
	}
}

func TestExtraComicsDirsDedup(t *testing.T) {
	tmpDir := t.TempDir()
	t.Setenv("DATA_DIR", tmpDir)
	os.Unsetenv("COMICS_DIR")

	siteConfigCache = nil

	cfg := &SiteConfig{
		ComicsDir: "/comics/main",
		ExtraComicsDirs: []string{
			"/comics/extra1",
			"/comics/main",   // duplicate of main dir
			"/comics/extra1", // duplicate
			"  ",             // empty/whitespace
			"/comics/extra2",
		},
	}
	SaveSiteConfig(cfg)
	siteConfigCache = nil

	dirs := GetAllComicsDirs()

	// Should have 3 unique dirs: /comics/main, /comics/extra1, /comics/extra2
	if len(dirs) != 3 {
		t.Errorf("Expected 3 unique dirs, got %d: %v", len(dirs), dirs)
	}
}

func TestResolvedScanRulesNamingDefaults(t *testing.T) {
	// 旧配置（没有 configured 标记）：补默认模板。
	cfg := &SiteConfig{ScanRules: &ScanRulesConfig{
		Naming: &NamingRuleConfig{Enabled: true},
	}}
	rules := cfg.ResolvedScanRules()
	if rules.Naming.StripPrefixRegex != DefaultNamingStripPrefixRegex {
		t.Errorf("prefix regex = %q, want %q", rules.Naming.StripPrefixRegex, DefaultNamingStripPrefixRegex)
	}
	if rules.Naming.StripSuffixRegex != DefaultNamingStripSuffixRegex {
		t.Errorf("suffix regex = %q, want %q", rules.Naming.StripSuffixRegex, DefaultNamingStripSuffixRegex)
	}

	// 只清空一侧时保持用户自定义，不补默认值。
	cfg.ScanRules.Naming = &NamingRuleConfig{Enabled: true, StripPrefixRegex: "^custom"}
	rules = cfg.ResolvedScanRules()
	if rules.Naming.StripPrefixRegex != "^custom" || rules.Naming.StripSuffixRegex != "" {
		t.Errorf("custom regex changed unexpectedly: %+v", rules.Naming)
	}

	// 用户保存过并把两个正则都清空：表示"不清洗"，不能被默认模板盖回去。
	cfg.ScanRules.Naming = &NamingRuleConfig{Enabled: true, Configured: true}
	rules = cfg.ResolvedScanRules()
	if rules.Naming.StripPrefixRegex != "" || rules.Naming.StripSuffixRegex != "" {
		t.Errorf("cleared regex must stay empty after user save: %+v", rules.Naming)
	}

	// naming 段整体缺失（更老的配置）同样补默认模板。
	cfg.ScanRules.Naming = nil
	rules = cfg.ResolvedScanRules()
	if rules.Naming.StripPrefixRegex != DefaultNamingStripPrefixRegex {
		t.Errorf("nil naming should fall back to default template: %+v", rules.Naming)
	}
	if rules.Naming.Configured {
		t.Error("defaulted naming must not be marked as configured")
	}
}

func TestSharePageCompressMode(t *testing.T) {
	// 非法值归一到默认值「均衡」。
	if got := NormalizeSharePageCompressMode(""); got != ShareCompressBalanced {
		t.Fatalf("empty mode = %q, want balanced", got)
	}
	if got := NormalizeSharePageCompressMode("bogus"); got != ShareCompressBalanced {
		t.Fatalf("invalid mode = %q, want balanced", got)
	}
	if got := NormalizeSharePageCompressMode(" SAVER "); got != ShareCompressSaver {
		t.Fatalf("normalize saver = %q", got)
	}

	// 注入临时配置，验证各档位的压缩参数。
	t.Setenv("DATA_DIR", t.TempDir())
	siteConfigMu.Lock()
	oldCache, oldTs := siteConfigCache, siteConfigCacheTs
	siteConfigCache = &SiteConfig{}
	siteConfigCacheTs = time.Now()
	siteConfigMu.Unlock()
	t.Cleanup(func() {
		siteConfigMu.Lock()
		siteConfigCache, siteConfigCacheTs = oldCache, oldTs
		siteConfigMu.Unlock()
	})

	preset := GetSharePageCompressPreset()
	if !preset.Enabled || preset.Mode != ShareCompressBalanced || preset.TargetKB != 150 || preset.MaxWidth != 1600 {
		t.Fatalf("default preset: %+v", preset)
	}

	for _, mode := range []string{ShareCompressOriginal, ShareCompressClarity, ShareCompressSaver} {
		siteConfigMu.Lock()
		siteConfigCache.SharePageCompressMode = mode
		siteConfigCacheTs = time.Now()
		siteConfigMu.Unlock()
		p := GetSharePageCompressPreset()
		if p.Mode != mode {
			t.Fatalf("preset mode = %q, want %q", p.Mode, mode)
		}
		if mode == ShareCompressOriginal && p.Enabled {
			t.Fatal("original preset must disable compression")
		}
		if mode != ShareCompressOriginal && !p.Enabled {
			t.Fatalf("%s preset must enable compression", mode)
		}
	}
}

func TestPageCompressMode(t *testing.T) {
	if got := NormalizeCompressQualityMode("bogus"); got != ShareCompressBalanced {
		t.Fatalf("normalize reader mode = %q", got)
	}
	if got := GetCompressQualityPreset(" SAVER ").TargetKB; got != 80 {
		t.Fatalf("saver target = %d, want 80", got)
	}

	t.Setenv("DATA_DIR", t.TempDir())
	siteConfigMu.Lock()
	oldCache, oldTs := siteConfigCache, siteConfigCacheTs
	siteConfigCache = &SiteConfig{}
	siteConfigCacheTs = time.Now()
	siteConfigMu.Unlock()
	t.Cleanup(func() {
		siteConfigMu.Lock()
		siteConfigCache, siteConfigCacheTs = oldCache, oldTs
		siteConfigMu.Unlock()
	})

	// 缺省档位与分享页一致：均衡。
	if got := GetPageCompressMode(); got != ShareCompressBalanced {
		t.Fatalf("default reader mode = %q", got)
	}
	preset := GetPageCompressPreset()
	if !preset.Enabled || preset.MaxWidth != 1600 || preset.TargetKB != 150 {
		t.Fatalf("default reader preset: %+v", preset)
	}

	for _, tc := range []struct {
		mode    string
		enabled bool
		width   int
		target  int
	}{
		{ShareCompressOriginal, false, 0, 0},
		{ShareCompressClarity, true, 2000, 300},
		{ShareCompressSaver, true, 1100, 80},
	} {
		siteConfigMu.Lock()
		siteConfigCache.PageCompressMode = tc.mode
		siteConfigCacheTs = time.Now()
		siteConfigMu.Unlock()
		p := GetPageCompressPreset()
		if p.Mode != tc.mode || p.Enabled != tc.enabled || p.MaxWidth != tc.width || p.TargetKB != tc.target {
			t.Fatalf("reader preset %q = %+v", tc.mode, p)
		}
	}
}
