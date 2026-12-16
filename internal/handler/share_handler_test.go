package handler

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/middleware"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func TestShareInactiveStatus(t *testing.T) {
	now := time.Now().UTC()
	past := now.Add(-time.Hour)
	future := now.Add(time.Hour)

	if status, _, _ := shareInactiveStatus(nil, now); status != http.StatusNotFound {
		t.Fatalf("nil share status = %d, want 404", status)
	}
	if status, code, _ := shareInactiveStatus(&store.ComicShare{Enabled: false}, now); status != http.StatusGone || code != "disabled" {
		t.Fatalf("disabled share = %d/%s, want 410/disabled", status, code)
	}
	if status, code, _ := shareInactiveStatus(&store.ComicShare{Enabled: true, ExpiresAt: &past}, now); status != http.StatusGone || code != "expired" {
		t.Fatalf("expired share = %d/%s, want 410/expired", status, code)
	}
	if status, _, _ := shareInactiveStatus(&store.ComicShare{Enabled: true, ExpiresAt: &future}, now); status != 0 {
		t.Fatalf("active share status = %d, want 0", status)
	}
	if status, _, _ := shareInactiveStatus(&store.ComicShare{Enabled: true}, now); status != 0 {
		t.Fatalf("permanent share status = %d, want 0", status)
	}
}

func sharePageCompressContext(rawURL string) *gin.Context {
	c, _ := gin.CreateTestContext(httptest.NewRecorder())
	c.Request = httptest.NewRequest(http.MethodGet, rawURL, nil)
	c.Params = gin.Params{{Key: "token", Value: "sh_test"}}
	return c
}

func TestSharePageCompressOptions(t *testing.T) {
	// 临时切换站点配置，避免污染真实 site-config.json。
	t.Setenv("DATA_DIR", t.TempDir())
	original := config.GetSiteConfig()
	defer func() { _ = config.SaveSiteConfig(&original) }()

	cfg := original
	cfg.SharePageCompressMode = config.ShareCompressBalanced
	if err := config.SaveSiteConfig(&cfg); err != nil {
		t.Fatalf("save test config: %v", err)
	}

	// 分享页默认按均衡档自动压缩（与阅读器总开关无关）。
	opts := parsePageCompressOptions(sharePageCompressContext("/api/share/sh_test/page/0"))
	if !opts.Enabled || opts.TargetBytes != 150*1024 || opts.MaxWidth != 1600 {
		t.Fatalf("default share compress options: %+v", opts)
	}

	// orig=1 临时取原图。
	opts = parsePageCompressOptions(sharePageCompressContext("/api/share/sh_test/page/0?orig=1"))
	if opts.Enabled {
		t.Fatal("orig=1 must disable compression")
	}

	// 显式 cz 参数覆盖分享档位。
	opts = parsePageCompressOptions(sharePageCompressContext("/api/share/sh_test/page/0?cz=1&cw=900&ct=80"))
	if !opts.Enabled || opts.MaxWidth != 900 || opts.TargetBytes != 80*1024 {
		t.Fatalf("explicit params: %+v", opts)
	}

	// 配置为原图时不压缩。
	cfg.SharePageCompressMode = config.ShareCompressOriginal
	if err := config.SaveSiteConfig(&cfg); err != nil {
		t.Fatalf("save original mode: %v", err)
	}
	opts = parsePageCompressOptions(sharePageCompressContext("/api/share/sh_test/page/0"))
	if opts.Enabled {
		t.Fatalf("original mode must not compress: %+v", opts)
	}
}

func TestShareHTTPLifecycle(t *testing.T) {
	r := setupTestRouter(t)
	cookie := registerAndLogin(t, r)

	if _, err := store.DB().Exec(
		`INSERT INTO "Comic" ("id","filename","title","type","libraryId","author") VALUES (?,?,?,?,?,?)`,
		"comic-share-1", "a.cbz", "分享测试作品", "comic", "lib-x", "作者X",
	); err != nil {
		t.Fatalf("insert comic: %v", err)
	}

	// 未登录不能创建分享
	w := performRequest(r, "POST", "/api/comics/comic-share-1/share", map[string]int{"expiresInDays": 0})
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous create = %d, want 401", w.Code)
	}

	// 在线书源不支持分享
	w = performAuthedRequest(r, "POST", "/api/comics/online:inst:abc/share", map[string]int{"expiresInDays": 0}, cookie)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("online share create = %d, want 400", w.Code)
	}

	// 非法有效期
	w = performAuthedRequest(r, "POST", "/api/comics/comic-share-1/share", map[string]int{"expiresInDays": 9999}, cookie)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("invalid expiry create = %d, want 400", w.Code)
	}

	// 管理员创建 7 天分享
	w = performAuthedRequest(r, "POST", "/api/comics/comic-share-1/share", map[string]int{"expiresInDays": 7}, cookie)
	if w.Code != http.StatusCreated {
		t.Fatalf("create share = %d %s", w.Code, w.Body.String())
	}
	var created struct {
		Share store.ComicShare `json:"share"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatalf("decode create response: %v", err)
	}
	shareID := created.Share.ID
	if shareID == "" || !created.Share.Enabled || created.Share.AllowDownload || created.Share.ExpiresAt == nil {
		t.Fatalf("unexpected created share: %+v", created.Share)
	}
	if len(shareID) < 30 {
		t.Fatalf("share token too short: %q", shareID)
	}

	// 默认不允许下载：匿名下载被拒（403 download_disabled）
	w = performRequest(r, "GET", "/api/share/"+shareID+"/download", nil)
	if w.Code != http.StatusForbidden {
		t.Fatalf("download without permission = %d %s, want 403", w.Code, w.Body.String())
	}
	var downloadErr struct {
		Code string `json:"code"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &downloadErr)
	if downloadErr.Code != "download_disabled" {
		t.Fatalf("download denied code = %q, want download_disabled", downloadErr.Code)
	}

	// 管理员打开允许下载 → 响应与后续读取都应保留该选项
	w = performAuthedRequest(r, "PUT", "/api/shares/"+shareID, map[string]interface{}{"allowDownload": true}, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("enable allowDownload = %d %s", w.Code, w.Body.String())
	}
	var updated struct {
		Share store.ComicShare `json:"share"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &updated); err != nil || !updated.Share.AllowDownload || !updated.Share.Enabled {
		t.Fatalf("allowDownload not updated: %+v err=%v", updated.Share, err)
	}
	// 允许后不再返回 403（测试漫画没有真实文件，导出会在构建阶段报 400）
	w = performRequest(r, "GET", "/api/share/"+shareID+"/download", nil)
	if w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
		t.Fatalf("download with permission still denied: %d %s", w.Code, w.Body.String())
	}
	// 列表也能看到允许下载状态
	w = performAuthedRequest(r, "GET", "/api/comics/comic-share-1/share", nil, cookie)
	var listedAfter struct {
		Shares []store.ComicShare `json:"shares"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listedAfter); err != nil {
		t.Fatalf("decode list after update: %v", err)
	}
	if len(listedAfter.Shares) != 1 || !listedAfter.Shares[0].AllowDownload {
		t.Fatalf("list should reflect allowDownload: %+v", listedAfter.Shares)
	}

	// 列表
	w = performAuthedRequest(r, "GET", "/api/comics/comic-share-1/share", nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("list shares = %d", w.Code)
	}
	var listed struct {
		Shares []store.ComicShare `json:"shares"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listed); err != nil || len(listed.Shares) != 1 {
		t.Fatalf("list shares decode len=%d err=%v", len(listed.Shares), err)
	}
	if listed.Shares[0].ComicTitle != "分享测试作品" {
		t.Fatalf("comic title missing in list: %+v", listed.Shares[0])
	}

	// 无 cookie 也能访问公开接口（不是 401/403）；测试漫画没有真实文件，内容不可用。
	w = performRequest(r, "GET", "/api/share/"+shareID, nil)
	if w.Code == http.StatusUnauthorized || w.Code == http.StatusForbidden {
		t.Fatalf("public share info must not require auth, got %d", w.Code)
	}

	// 管理员停用 → 公开访问 410 disabled
	w = performAuthedRequest(r, "PUT", "/api/shares/"+shareID, map[string]interface{}{"enabled": false}, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("disable share = %d %s", w.Code, w.Body.String())
	}
	w = performRequest(r, "GET", "/api/share/"+shareID, nil)
	if w.Code != http.StatusGone {
		t.Fatalf("disabled public info = %d %s, want 410", w.Code, w.Body.String())
	}
	var errResp struct {
		Code string `json:"code"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &errResp)
	if errResp.Code != "disabled" {
		t.Fatalf("disabled code = %q, want disabled", errResp.Code)
	}

	// 恢复启用但设为已过期 → 410 expired
	past := time.Now().UTC().Add(-time.Minute)
	if _, err := store.DB().Exec(`UPDATE "ComicShare" SET "enabled" = 1, "expiresAt" = ? WHERE "id" = ?`, past, shareID); err != nil {
		t.Fatalf("force expiry: %v", err)
	}
	w = performRequest(r, "GET", "/api/share/"+shareID, nil)
	if w.Code != http.StatusGone {
		t.Fatalf("expired public info = %d %s, want 410", w.Code, w.Body.String())
	}
	_ = json.Unmarshal(w.Body.Bytes(), &errResp)
	if errResp.Code != "expired" {
		t.Fatalf("expired code = %q, want expired", errResp.Code)
	}

	// 管理员删除 → 公开访问 404
	w = performAuthedRequest(r, "DELETE", "/api/shares/"+shareID, nil, cookie)
	if w.Code != http.StatusOK {
		t.Fatalf("admin delete = %d %s", w.Code, w.Body.String())
	}
	w = performRequest(r, "GET", "/api/share/"+shareID, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("deleted public info = %d, want 404", w.Code)
	}

	// 普通用户不能访问管理接口
	// 额外注册一个普通用户，验证 /api/shares 返回 403
	w = performRequest(r, "POST", "/api/auth/register", map[string]string{
		"username": "viewer", "password": "password123",
	})
	if w.Code == http.StatusOK {
		for _, ck := range w.Result().Cookies() {
			if ck.Name == "nowen_session" {
				w2 := performAuthedRequest(r, "GET", "/api/shares", nil, ck.Value)
				if w2.Code != http.StatusForbidden {
					t.Fatalf("non-admin /api/shares = %d, want 403", w2.Code)
				}
			}
		}
	}
}

func TestSeriesShareLifecycle(t *testing.T) {
	r := setupTestRouter(t)
	adminCookie := registerAndLogin(t, r)

	libRoot := t.TempDir()
	library := &model.Library{
		ID:            "series-share-lib",
		Name:          "Series Share",
		Type:          "comic",
		RootPath:      libRoot,
		Enabled:       true,
		DefaultAccess: "private",
	}
	if err := store.CreateLibrary(library); err != nil {
		t.Fatalf("create library: %v", err)
	}
	if err := os.WriteFile(
		filepath.Join(libRoot, "series-txt-1.txt"),
		[]byte("第一章 开始\n这是系列分享测试内容。\n第二章 继续\n更多内容。\n"),
		0644,
	); err != nil {
		t.Fatalf("write txt: %v", err)
	}
	if _, err := store.DB().Exec(`
		INSERT INTO "Comic" ("id","filename","title","type","libraryId","author","relativePath") VALUES
			('ss-comic-2','missing-2.cbz','第二卷','comic','series-share-lib','作者S','missing-2.cbz'),
			('ss-txt-1','series-txt-1.txt','小说卷','novel','series-share-lib','作者S','series-txt-1.txt'),
			('ss-comic-3','missing-3.cbz','第三卷','comic','series-share-lib','作者S','missing-3.cbz')
	`); err != nil {
		t.Fatalf("insert comics: %v", err)
	}
	if _, err := store.DB().Exec(`
		INSERT INTO "ComicSeries" ("id","libraryId","rootRelativePath","title","sortTitle")
		VALUES ('series-share-main','series-share-lib','main','分享系列','分享系列')
	`); err != nil {
		t.Fatalf("insert series: %v", err)
	}
	if _, err := store.DB().Exec(`
		INSERT INTO "ComicSeriesSection" ("id","seriesId","title","relativePath","kind","sortIndex")
		VALUES ('series-share-sec','series-share-main','第一季','s1','season',0)
	`); err != nil {
		t.Fatalf("insert section: %v", err)
	}
	// 分季内 sortIndex=0/1，未分季 sortIndex=2：展开顺序应为 第二卷 → 小说卷 → 第三卷。
	if _, err := store.DB().Exec(`
		INSERT INTO "ComicSeriesItem" ("seriesId","sectionId","comicId","sortIndex","displayLabel") VALUES
			('series-share-main','series-share-sec','ss-comic-2',0,'第 2 卷'),
			('series-share-main','series-share-sec','ss-txt-1',1,'第 1 卷'),
			('series-share-main',NULL,'ss-comic-3',2,'')
	`); err != nil {
		t.Fatalf("insert series items: %v", err)
	}

	decodeCode := func(w *httptest.ResponseRecorder) string {
		t.Helper()
		var e struct {
			Code string `json:"code"`
		}
		_ = json.Unmarshal(w.Body.Bytes(), &e)
		return e.Code
	}

	const seriesID = "series-share-main"

	// 匿名不能创建；非法有效期被拒；管理员创建 7 天分享（默认不允许下载）。
	w := performRequest(r, "POST", "/api/series/"+seriesID+"/share", map[string]interface{}{"expiresInDays": 7})
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous create series share = %d, want 401", w.Code)
	}
	w = performAuthedRequest(r, "POST", "/api/series/"+seriesID+"/share", map[string]interface{}{"expiresInDays": 9999}, adminCookie)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("invalid expiry create series share = %d %s, want 400", w.Code, w.Body.String())
	}
	w = performAuthedRequest(r, "POST", "/api/series/"+seriesID+"/share", map[string]interface{}{"expiresInDays": 7}, adminCookie)
	if w.Code != http.StatusCreated {
		t.Fatalf("create series share = %d %s", w.Code, w.Body.String())
	}
	var created struct {
		Share store.ComicShare `json:"share"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatalf("decode create series share: %v", err)
	}
	share := created.Share
	token := share.ID
	if token == "" || len(token) < 30 {
		t.Fatalf("unexpected series share token: %q", token)
	}
	if share.SeriesID != seriesID || share.ComicID != "" || share.TargetType != store.ShareTargetSeries ||
		!share.Enabled || share.AllowDownload || share.ExpiresAt == nil || share.ComicTitle != "分享系列" {
		t.Fatalf("unexpected created series share: %+v", share)
	}

	// 系列分享列表带系列标题与 targetType。
	w = performAuthedRequest(r, "GET", "/api/series/"+seriesID+"/share", nil, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("list series shares = %d %s", w.Code, w.Body.String())
	}
	var listed struct {
		Shares []store.ComicShare `json:"shares"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &listed); err != nil {
		t.Fatalf("decode series share list: %v", err)
	}
	if len(listed.Shares) != 1 || listed.Shares[0].TargetType != store.ShareTargetSeries ||
		listed.Shares[0].SeriesID != seriesID || listed.Shares[0].ComicTitle != "分享系列" {
		t.Fatalf("unexpected series share list: %+v", listed.Shares)
	}

	type seriesItemBrief struct {
		Index        int    `json:"index"`
		Title        string `json:"title"`
		DisplayLabel string `json:"displayLabel"`
		CoverURL     string `json:"coverUrl"`
		IsNovel      bool   `json:"isNovel"`
		IsPdf        bool   `json:"isPdf"`
		PageCount    int    `json:"pageCount"`
		DownloadURL  string `json:"downloadUrl"`
	}
	type seriesInfoResp struct {
		ReadOnly      bool              `json:"readOnly"`
		TargetType    string            `json:"targetType"`
		Token         string            `json:"token"`
		SeriesID      string            `json:"seriesId"`
		Title         string            `json:"title"`
		Author        string            `json:"author"`
		Description   string            `json:"description"`
		CoverURL      string            `json:"coverUrl"`
		TotalItems    int               `json:"totalItems"`
		Items         []seriesItemBrief `json:"items"`
		AllowDownload bool              `json:"allowDownload"`
	}

	getSeriesInfo := func(wantAllowDownload bool) seriesInfoResp {
		t.Helper()
		resp := performRequest(r, "GET", "/api/share/"+token, nil)
		if resp.Code != http.StatusOK {
			t.Fatalf("public series info = %d %s", resp.Code, resp.Body.String())
		}
		var info seriesInfoResp
		if err := json.Unmarshal(resp.Body.Bytes(), &info); err != nil {
			t.Fatalf("decode public series info: %v", err)
		}
		if !info.ReadOnly || info.TargetType != "series" || info.Token != token || info.SeriesID != seriesID ||
			info.Title != "分享系列" || info.TotalItems != 3 || len(info.Items) != 3 || info.AllowDownload != wantAllowDownload {
			t.Fatalf("unexpected public series info: %+v", info)
		}
		if info.CoverURL != "/api/share/"+token+"/cover" {
			t.Fatalf("series cover url = %q", info.CoverURL)
		}
		return info
	}

	// 公开根信息（免登录）：卷顺序按 sortIndex 展开，默认不带下载地址。
	info := getSeriesInfo(false)
	wantTitles := []string{"第二卷", "小说卷", "第三卷"}
	wantLabels := []string{"第 2 卷", "第 1 卷", ""}
	for i, it := range info.Items {
		if it.Index != i || it.Title != wantTitles[i] || it.DisplayLabel != wantLabels[i] || it.DownloadURL != "" {
			t.Fatalf("series item %d = %+v", i, it)
		}
		wantCover := fmt.Sprintf("/api/share/%s/item/%d/cover", token, i)
		if it.CoverURL != wantCover {
			t.Fatalf("series item %d cover = %q, want %q", i, it.CoverURL, wantCover)
		}
	}
	if info.Items[0].IsNovel || !info.Items[1].IsNovel || info.Items[2].IsNovel {
		t.Fatalf("unexpected isNovel flags: %+v", info.Items)
	}

	// 越界卷序号 → item_missing。
	w = performRequest(r, "GET", "/api/share/"+token+"/item/99", nil)
	if w.Code != http.StatusNotFound || decodeCode(w) != "item_missing" {
		t.Fatalf("out-of-range series item = %d %s, want 404 item_missing", w.Code, w.Body.String())
	}

	// 小说卷（序号 1，真实 TXT）返回单本同形的只读阅读信息，章节地址走该卷只读前缀。
	base := "/api/share/" + token + "/item/1"
	w = performRequest(r, "GET", base, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("public series item = %d %s", w.Code, w.Body.String())
	}
	var itemPayload struct {
		ReadOnly      bool   `json:"readOnly"`
		TargetType    string `json:"targetType"`
		Token         string `json:"token"`
		ComicID       string `json:"comicId"`
		ItemIndex     int    `json:"itemIndex"`
		DisplayLabel  string `json:"displayLabel"`
		Title         string `json:"title"`
		ChapterBase   string `json:"chapterBase"`
		IsNovel       bool   `json:"isNovel"`
		TotalPages    int    `json:"totalPages"`
		AllowDownload bool   `json:"allowDownload"`
		DownloadURL   string `json:"downloadUrl"`
		Pages         []struct {
			Index int    `json:"index"`
			Title string `json:"title"`
			URL   string `json:"url"`
		} `json:"pages"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &itemPayload); err != nil {
		t.Fatalf("decode series item payload: %v", err)
	}
	if !itemPayload.ReadOnly || itemPayload.TargetType != "comic" || itemPayload.Token != token ||
		itemPayload.ComicID != "ss-txt-1" || itemPayload.ItemIndex != 1 || itemPayload.DisplayLabel != "第 1 卷" ||
		itemPayload.Title != "小说卷" || !itemPayload.IsNovel || itemPayload.ChapterBase != base ||
		itemPayload.TotalPages < 1 || len(itemPayload.Pages) != itemPayload.TotalPages ||
		itemPayload.AllowDownload || itemPayload.DownloadURL != "" {
		t.Fatalf("unexpected series item payload: %+v", itemPayload)
	}
	if itemPayload.Pages[0].URL != base+"/chapter/0" {
		t.Fatalf("series item chapter url = %q", itemPayload.Pages[0].URL)
	}

	// 章节正文通过该卷只读接口返回。
	w = performRequest(r, "GET", base+"/chapter/0", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("public series item chapter = %d %s", w.Code, w.Body.String())
	}
	var chapter struct {
		Content  string `json:"content"`
		Title    string `json:"title"`
		MimeType string `json:"mimeType"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &chapter); err != nil {
		t.Fatalf("decode series item chapter: %v", err)
	}
	if !strings.Contains(chapter.Content, "系列分享测试内容") {
		t.Fatalf("unexpected chapter content: %q", chapter.Content)
	}

	// 真实文件缺失的卷（序号 0）返回 content_unavailable，不泄露站内内容。
	w = performRequest(r, "GET", "/api/share/"+token+"/item/0", nil)
	if w.Code != http.StatusNotFound || decodeCode(w) != "content_unavailable" {
		t.Fatalf("missing-file series item = %d %s, want 404 content_unavailable", w.Code, w.Body.String())
	}
	// 系列 token 不能当单本 token 使用。
	w = performRequest(r, "GET", "/api/share/"+token+"/chapter/0", nil)
	if w.Code != http.StatusNotFound || decodeCode(w) != "not_found" {
		t.Fatalf("series token on single-comic route = %d %s, want 404 not_found", w.Code, w.Body.String())
	}

	// 默认禁止下载。
	w = performRequest(r, "GET", base+"/download", nil)
	if w.Code != http.StatusForbidden || decodeCode(w) != "download_disabled" {
		t.Fatalf("series item download without permission = %d %s, want 403 download_disabled", w.Code, w.Body.String())
	}

	// 管理员允许下载后，根信息与单卷都带下载地址，且单卷可下载。
	w = performAuthedRequest(r, "PUT", "/api/shares/"+token, map[string]interface{}{"allowDownload": true}, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("allow download for series share = %d %s", w.Code, w.Body.String())
	}
	info = getSeriesInfo(true)
	for i, it := range info.Items {
		wantDownload := fmt.Sprintf("/api/share/%s/item/%d/download", token, i)
		if it.DownloadURL != wantDownload {
			t.Fatalf("series item %d downloadUrl = %q, want %q", i, it.DownloadURL, wantDownload)
		}
	}
	w = performRequest(r, "GET", base+"/download", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("series item download with permission = %d %s, want 200", w.Code, w.Body.String())
	}

	// 普通用户（无该书库权限）不能查看/创建/撤销系列分享。
	w = performRequest(r, "POST", "/api/auth/register", map[string]string{"username": "series-viewer", "password": "password123"})
	if w.Code != http.StatusOK {
		t.Fatalf("register viewer = %d %s", w.Code, w.Body.String())
	}
	var viewerCookie string
	for _, ck := range w.Result().Cookies() {
		if ck.Name == middleware.SessionCookie {
			viewerCookie = ck.Value
		}
	}
	if viewerCookie == "" {
		t.Fatal("viewer session cookie missing")
	}
	w = performAuthedRequest(r, "POST", "/api/series/"+seriesID+"/share", map[string]interface{}{"expiresInDays": 0}, viewerCookie)
	if w.Code != http.StatusForbidden {
		t.Fatalf("viewer create series share = %d %s, want 403", w.Code, w.Body.String())
	}
	w = performAuthedRequest(r, "GET", "/api/series/"+seriesID+"/share", nil, viewerCookie)
	if w.Code != http.StatusForbidden {
		t.Fatalf("viewer list series shares = %d %s, want 403", w.Code, w.Body.String())
	}
	w = performAuthedRequest(r, "DELETE", "/api/series/"+seriesID+"/share/"+token, nil, viewerCookie)
	if w.Code != http.StatusForbidden {
		t.Fatalf("viewer delete series share = %d %s, want 403", w.Code, w.Body.String())
	}

	// 停用后根信息与单卷都返回 410 disabled；重新启用恢复。
	w = performAuthedRequest(r, "PUT", "/api/shares/"+token, map[string]interface{}{"enabled": false}, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("disable series share = %d %s", w.Code, w.Body.String())
	}
	for _, path := range []string{"/api/share/" + token, base} {
		w = performRequest(r, "GET", path, nil)
		if w.Code != http.StatusGone || decodeCode(w) != "disabled" {
			t.Fatalf("disabled series share %s = %d %s, want 410 disabled", path, w.Code, w.Body.String())
		}
	}
	w = performAuthedRequest(r, "PUT", "/api/shares/"+token, map[string]interface{}{"enabled": true}, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("re-enable series share = %d %s", w.Code, w.Body.String())
	}

	// 单本分享的 token 不能访问系列只读接口。
	w = performAuthedRequest(r, "POST", "/api/comics/ss-txt-1/share", map[string]interface{}{"expiresInDays": 0}, adminCookie)
	if w.Code != http.StatusCreated {
		t.Fatalf("create comic share = %d %s", w.Code, w.Body.String())
	}
	var comicCreated struct {
		Share store.ComicShare `json:"share"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &comicCreated); err != nil {
		t.Fatalf("decode comic share: %v", err)
	}
	if comicCreated.Share.TargetType != store.ShareTargetComic || comicCreated.Share.SeriesID != "" {
		t.Fatalf("unexpected comic share: %+v", comicCreated.Share)
	}
	w = performRequest(r, "GET", "/api/share/"+comicCreated.Share.ID+"/item/0", nil)
	if w.Code != http.StatusNotFound || decodeCode(w) != "not_found" {
		t.Fatalf("comic token on series route = %d %s, want 404 not_found", w.Code, w.Body.String())
	}

	// 撤销单条系列分享后链接失效。
	var deleted struct {
		Deleted int `json:"deleted"`
	}
	w = performAuthedRequest(r, "DELETE", "/api/series/"+seriesID+"/share/"+token, nil, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("delete series share = %d %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &deleted); err != nil || deleted.Deleted != 1 {
		t.Fatalf("delete series share body = %s err=%v", w.Body.String(), err)
	}
	w = performRequest(r, "GET", "/api/share/"+token, nil)
	if w.Code != http.StatusNotFound || decodeCode(w) != "not_found" {
		t.Fatalf("deleted series share = %d %s, want 404 not_found", w.Code, w.Body.String())
	}

	// 整系列批量撤销。
	w = performAuthedRequest(r, "POST", "/api/series/"+seriesID+"/share", map[string]interface{}{"expiresInDays": 0}, adminCookie)
	if w.Code != http.StatusCreated {
		t.Fatalf("recreate series share = %d %s", w.Code, w.Body.String())
	}
	w = performAuthedRequest(r, "DELETE", "/api/series/"+seriesID+"/share", nil, adminCookie)
	if w.Code != http.StatusOK {
		t.Fatalf("delete all series shares = %d %s", w.Code, w.Body.String())
	}
	deleted.Deleted = 0
	if err := json.Unmarshal(w.Body.Bytes(), &deleted); err != nil || deleted.Deleted != 1 {
		t.Fatalf("delete all series shares body = %s err=%v", w.Body.String(), err)
	}
}
