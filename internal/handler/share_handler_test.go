package handler

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/nowen-reader/nowen-reader/internal/config"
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
