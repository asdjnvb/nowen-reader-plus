package handler

import (
	"encoding/json"
	"net/http"
	"strconv"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// 标记「跳过元数据刮削」的书库不得出现在元数据抓取页的书库列表、文件夹树、合集/系列视图中；
// 其他页面仍可正常读取这些书库的内容。
func TestMetadataScrapePageHidesSkipScrapeLibraries(t *testing.T) {
	t.Setenv("DATA_DIR", t.TempDir())
	originalConfig := config.GetSiteConfig()
	enabled := true
	siteConfig := originalConfig
	siteConfig.ScraperEnabled = &enabled
	if err := config.SaveSiteConfig(&siteConfig); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = config.SaveSiteConfig(&originalConfig) })

	router := setupTestRouter(t)
	cookie := registerAndLogin(t, router)

	libs := []*model.Library{
		{ID: "skipvis_normal", Name: "正常库", Type: "comic", RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private", ScanEnabled: true},
		{ID: "skipvis_skipped", Name: "跳过刮削库", Type: "comic", RootPath: t.TempDir(), Enabled: true, DefaultAccess: "private", ScanEnabled: true, SkipScrape: true},
	}
	for _, lib := range libs {
		if err := store.CreateLibrary(lib); err != nil {
			t.Fatalf("create library %s: %v", lib.ID, err)
		}
	}
	if _, err := store.DB().Exec(`
		INSERT INTO "Comic" ("id", "filename", "title", "type", "libraryId", "relativePath") VALUES
			('skipvis_comic_normal', 'normal/01.cbz', '正常作品', 'comic', 'skipvis_normal', 'normal/01.cbz'),
			('skipvis_comic_skipped', 'skipped/02.cbz', '跳过作品', 'comic', 'skipvis_skipped', 'skipped/02.cbz')
	`); err != nil {
		t.Fatal(err)
	}
	groupID, err := store.CreateGroupWithItems("混合合集", "", []string{"skipvis_comic_normal", "skipvis_comic_skipped"}, nil)
	if err != nil {
		t.Fatalf("create group: %v", err)
	}

	// 1. GET /api/metadata/library — 只返回正常库的作品
	w := performAuthedRequest(router, http.MethodGet, "/api/metadata/library?page=1&pageSize=50", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("metadata library status = %d, body = %s", w.Code, w.Body.String())
	}
	var libResp struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
		Total int `json:"total"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &libResp); err != nil {
		t.Fatal(err)
	}
	if libResp.Total != 1 || len(libResp.Items) != 1 || libResp.Items[0].ID != "skipvis_comic_normal" {
		t.Fatalf("unexpected metadata library items: %#v", libResp)
	}

	// 2. GET /api/metadata/folder-tree — 文件夹树不含跳过库
	w = performAuthedRequest(router, http.MethodGet, "/api/metadata/folder-tree", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("folder-tree status = %d, body = %s", w.Code, w.Body.String())
	}
	var tree []struct {
		Name      string `json:"name"`
		FileCount int    `json:"fileCount"`
		Children  []struct {
			Name      string `json:"name"`
			FileCount int    `json:"fileCount"`
		} `json:"children"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &tree); err != nil {
		t.Fatal(err)
	}
	var rootCount int
	for _, n := range tree {
		if n.Name == "skipped" {
			t.Fatalf("folder-tree still contains skipped library: %s", w.Body.String())
		}
		rootCount += n.FileCount
	}
	if rootCount != 1 {
		t.Fatalf("folder-tree total fileCount = %d, want 1; tree = %s", rootCount, w.Body.String())
	}

	// 3. GET /api/groups — 默认含全部，excludeSkipScrape=true 只含正常库成员
	w = performAuthedRequest(router, http.MethodGet, "/api/groups", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("groups status = %d", w.Code)
	}
	var allGroups struct {
		Groups []struct {
			ID        int `json:"id"`
			ComicCount int `json:"comicCount"`
		} `json:"groups"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &allGroups); err != nil {
		t.Fatal(err)
	}
	if len(allGroups.Groups) != 1 || allGroups.Groups[0].ComicCount != 2 {
		t.Fatalf("unexpected default groups: %#v", allGroups)
	}

	w = performAuthedRequest(router, http.MethodGet, "/api/groups?excludeSkipScrape=true", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("groups excludeSkipScrape status = %d", w.Code)
	}
	var visibleGroups struct {
		Groups []struct {
			ID        int `json:"id"`
			ComicCount int `json:"comicCount"`
		} `json:"groups"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &visibleGroups); err != nil {
		t.Fatal(err)
	}
	if len(visibleGroups.Groups) != 1 || visibleGroups.Groups[0].ComicCount != 1 {
		t.Fatalf("unexpected excludeSkipScrape groups: %#v", visibleGroups)
	}

	// 4. GET /api/groups/:id?excludeSkipScrape=true — 详情仅含正常库成员
	groupPath := "/api/groups/" + strconv.FormatInt(groupID, 10) + "?excludeSkipScrape=true"
	w = performAuthedRequest(router, http.MethodGet, groupPath, nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("group detail status = %d, body = %s", w.Code, w.Body.String())
	}
	var detail struct {
		Comics []struct {
			ComicID string `json:"id"`
		} `json:"comics"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &detail); err != nil {
		t.Fatal(err)
	}
	if len(detail.Comics) != 1 || detail.Comics[0].ComicID != "skipvis_comic_normal" {
		t.Fatalf("unexpected group detail comics: %#v", detail)
	}
}
