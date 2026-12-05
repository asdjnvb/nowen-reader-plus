package service

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// ============================================================
// Bika（哔咔）元数据源
// ============================================================
//
// 哔咔官方 API 需要三层东西才能调通：
//  1. 固定客户端标识（api-key / app-* 头）；
//  2. 每个请求的 HMAC-SHA256 签名（signature + time + nonce）；
//  3. 登录后的 authorization token。
//
// 国内网络直连 picaapi.picacomic.com 常常不通，因此默认走 go2778 中转
// （picaapi.go2778.com），失败再回退官方直连；图片同理，把域名里的
// picacomic 换成 go2778。
//
// 账号密码只用于换取 token，不会随请求发往除上述两个域名之外的任何地方。

const (
	bikaAPIKey     = "C69BAF41DA5ABD1FFEDC6D2FEA56B"
	bikaSecretKey  = "~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn"
	bikaNonce      = "4ce7a7aa759b40f794d189a88b84aba8"
	bikaAccept     = "application/vnd.picacomic.com.v1+json"
	bikaUserAgent  = "okhttp/3.8.1"
	bikaAppVersion = "2.2.1.3.3.4"
	bikaAppBuild   = "45"

	// BikaRelayHost 是国内中转站，优先使用。
	BikaRelayHost = "https://picaapi.go2778.com"
	// BikaOriginHost 是官方直连，中转不可用时回退。
	BikaOriginHost = "https://picaapi.picacomic.com"

	// BikaImageProxyPath 是封面图片代理路径。哔咔图片域名在国内常被拦，
	// 且部分节点会校验来源，因此统一由后端代取，前端不直连。
	BikaImageProxyPath = "/api/metadata/bika/image"

	bikaTokenTTL  = 6 * time.Hour
	bikaTimeout   = 20 * time.Second
	bikaImageSize = 12 << 20 // 12MB 上限，防止异常响应撑爆内存
)

type bikaMetadataProvider struct{}

func (bikaMetadataProvider) ID() string          { return "bika" }
func (bikaMetadataProvider) DisplayName() string { return "Bika（哔咔）" }
func (bikaMetadataProvider) ContentType() string { return "comic" }
func (bikaMetadataProvider) Adult() bool         { return true }

// Enabled 要求同时满足：成人源开关已打开、账号密码已配置。
// 没配凭据时直接不参与并发搜索，避免每次都白等一次必然失败的登录。
func (bikaMetadataProvider) Enabled() bool {
	if !config.IsAdultSourcesEnabled() {
		return false
	}
	email, password := config.GetBikaCredentials()
	return email != "" && password != ""
}

func (bikaMetadataProvider) Search(query, lang string) []ComicMetadata {
	return SearchBika(query, lang)
}

// ============================================================
// 签名与请求
// ============================================================

// bikaSignature 按官方算法生成签名：
// HMAC-SHA256(secretKey, lower(path + time + nonce + method + apiKey)) 的小写十六进制。
func bikaSignature(path, timestamp, method string) string {
	key := strings.ToLower(path + timestamp + bikaNonce + method + bikaAPIKey)
	mac := hmac.New(sha256.New, []byte(bikaSecretKey))
	mac.Write([]byte(key))
	return hex.EncodeToString(mac.Sum(nil))
}

// bikaHeaders 生成一次请求所需的全部头。path 参与签名，必须与实际请求路径
// （含查询串）完全一致，否则服务端会拒绝。
func bikaHeaders(path, method, token string) map[string]string {
	timestamp := strconv.FormatInt(time.Now().Unix(), 10)
	headers := map[string]string{
		"accept":            bikaAccept,
		"User-Agent":        bikaUserAgent,
		"Content-Type":      "application/json; charset=UTF-8",
		"api-key":           bikaAPIKey,
		"app-build-version": bikaAppBuild,
		"app-platform":      "android",
		"app-uuid":          "defaultUuid",
		"app-version":       bikaAppVersion,
		"nonce":             bikaNonce,
		"app-channel":       "1",
		"time":              timestamp,
		"signature":         bikaSignature(path, timestamp, method),
		"image-quality":     "original",
	}
	if token != "" {
		headers["authorization"] = token
	}
	return headers
}

// bikaHosts 返回按优先级排列的 API 基址。
func bikaHosts() []string {
	if override := config.GetBikaAPIOverride(); override != "" {
		return []string{override}
	}
	return []string{BikaRelayHost, BikaOriginHost}
}

// bikaDo 发一次请求，返回状态码与响应体（不做业务判断）。
func bikaDo(host, method, path string, body []byte, token string) (int, []byte, error) {
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, strings.TrimRight(host, "/")+"/"+path, reader)
	if err != nil {
		return 0, nil, err
	}
	for k, v := range bikaHeaders(path, method, token) {
		req.Header.Set(k, v)
	}

	client := &http.Client{Timeout: bikaTimeout}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return resp.StatusCode, nil, err
	}
	return resp.StatusCode, data, nil
}

// ============================================================
// 登录与 token 缓存
// ============================================================

var (
	bikaTokenMu sync.Mutex
	bikaToken   string
	bikaTokenAt time.Time
)

// bikaTokenValue 返回可用 token；force 为 true 时强制重新登录。
func bikaTokenValue(force bool) (string, error) {
	bikaTokenMu.Lock()
	defer bikaTokenMu.Unlock()

	if !force && bikaToken != "" && time.Since(bikaTokenAt) < bikaTokenTTL {
		return bikaToken, nil
	}

	email, password := config.GetBikaCredentials()
	if email == "" || password == "" {
		return "", errors.New("bika: 未配置账号密码")
	}

	body, _ := json.Marshal(map[string]string{"email": email, "password": password})
	var lastErr error
	for _, host := range bikaHosts() {
		status, data, err := bikaDo(host, "POST", "auth/sign-in", body, "")
		if err != nil {
			lastErr = err
			continue
		}
		if status == 401 || status == 400 {
			// 账号密码错误属于确定性失败，换线路也没用。
			return "", fmt.Errorf("bika: 登录被拒绝（HTTP %d）", status)
		}
		if status >= 400 {
			lastErr = fmt.Errorf("bika: 登录 HTTP %d", status)
			continue
		}
		var payload struct {
			Data struct {
				Token string `json:"token"`
			} `json:"data"`
		}
		if err := json.Unmarshal(data, &payload); err != nil || payload.Data.Token == "" {
			lastErr = errors.New("bika: 登录响应缺少 token")
			continue
		}
		bikaToken = payload.Data.Token
		bikaTokenAt = time.Now()
		return bikaToken, nil
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 登录失败")
	}
	return "", lastErr
}

// bikaRequest 带线路回退与 401 重登的请求封装。
func bikaRequest(method, path string, body []byte) ([]byte, error) {
	var lastErr error
	// 第二次循环用于 token 失效时强制重新登录后再试。
	for attempt := 0; attempt < 2; attempt++ {
		token, err := bikaTokenValue(attempt > 0)
		if err != nil {
			return nil, err
		}
		relogin := false
		for _, host := range bikaHosts() {
			status, data, err := bikaDo(host, method, path, body, token)
			if err != nil {
				// 网络层失败（超时/DNS/连接被拒）——换下一条线路。
				lastErr = err
				continue
			}
			if status == 401 {
				lastErr = errors.New("bika: 登录失效")
				relogin = true
				break
			}
			if status >= 400 {
				lastErr = fmt.Errorf("bika: HTTP %d", status)
				continue
			}
			return data, nil
		}
		if !relogin {
			break
		}
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 请求失败")
	}
	return nil, lastErr
}

// ============================================================
// 搜索
// ============================================================

type bikaImage struct {
	FileServer string `json:"fileServer"`
	Path       string `json:"path"`
}

type bikaComic struct {
	ID          string    `json:"_id"`
	Title       string    `json:"title"`
	Author      string    `json:"author"`
	Description string    `json:"description"`
	Categories  []string  `json:"categories"`
	Tags        []string  `json:"tags"`
	ChineseTeam string    `json:"chineseTeam"`
	Finished    bool      `json:"finished"`
	UpdatedAt   string    `json:"updated_at"`
	Thumb       bikaImage `json:"thumb"`
}

// SearchBika 搜索哔咔漫画并转换为统一的元数据结构。
func SearchBika(query, lang string) []ComicMetadata {
	keyword := strings.TrimSpace(query)
	if keyword == "" {
		return nil
	}

	// 签名必须覆盖带 page 的完整路径。
	path := "comics/advanced-search?page=1"
	body, _ := json.Marshal(map[string]interface{}{
		"keyword": keyword,
		"sort":    "ua",
	})

	raw, err := bikaRequest("POST", path, body)
	if err != nil {
		log.Printf("[metadata] Bika search failed: %v", err)
		return nil
	}

	var payload struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			Comics struct {
				Docs  []bikaComic `json:"docs"`
				Total int         `json:"total"`
			} `json:"comics"`
		} `json:"data"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		log.Printf("[metadata] Bika decode failed: %v", err)
		return nil
	}

	results := make([]ComicMetadata, 0, len(payload.Data.Comics.Docs))
	for _, comic := range payload.Data.Comics.Docs {
		title := strings.TrimSpace(comic.Title)
		if title == "" {
			continue
		}
		// 分类与标签一起并入 Genre，刮削写回时会拆成标签。
		genres := make([]string, 0, len(comic.Categories)+len(comic.Tags))
		for _, item := range append(append([]string{}, comic.Categories...), comic.Tags...) {
			if trimmed := strings.TrimSpace(item); trimmed != "" {
				genres = append(genres, trimmed)
			}
		}

		results = append(results, ComicMetadata{
			Title:       title,
			Author:      strings.TrimSpace(comic.Author),
			Description: strings.TrimSpace(comic.Description),
			Genre:       strings.Join(genres, ", "),
			CoverURL:    BikaCoverProxyURL(comic.Thumb.FileServer, comic.Thumb.Path),
			Year:        bikaYear(comic.UpdatedAt),
			Source:      "bika",
			NSFW:        true,
		})
	}
	return results
}

// bikaYear 从 updated_at（形如 2024-05-01T...）里取年份。
func bikaYear(updatedAt string) *int {
	if len(updatedAt) < 4 {
		return nil
	}
	year, err := strconv.Atoi(updatedAt[:4])
	if err != nil || year < 1900 || year > 2100 {
		return nil
	}
	return &year
}

// ============================================================
// 图片
// ============================================================

// BikaDirectImageURL 拼官方图片直链：fileServer 已含 static 时不再补前缀。
func BikaDirectImageURL(fileServer, path string) string {
	fileServer = strings.TrimRight(strings.TrimSpace(fileServer), "/")
	path = strings.TrimLeft(strings.TrimSpace(path), "/")
	if fileServer == "" || path == "" {
		return ""
	}
	if strings.Contains(fileServer, "static") {
		return fileServer + "/" + path
	}
	return fileServer + "/static/" + path
}

// BikaCoverProxyURL 生成前端可直接使用的封面代理地址。
func BikaCoverProxyURL(fileServer, path string) string {
	if strings.TrimSpace(fileServer) == "" || strings.TrimSpace(path) == "" {
		return ""
	}
	query := url.Values{}
	query.Set("fs", fileServer)
	query.Set("p", path)
	return BikaImageProxyPath + "?" + query.Encode()
}

// BikaFetchImage 由后端代取图片字节，返回内容类型。
// 先走中转域名，失败再试官方域名。
func BikaFetchImage(fileServer, path string) ([]byte, string, error) {
	direct := BikaDirectImageURL(fileServer, path)
	if direct == "" {
		return nil, "", errors.New("bika: 图片参数不完整")
	}
	// go2778 中转：把域名里的 picacomic 换成 go2778，只替换第一处。
	relay := strings.Replace(direct, "picacomic", "go2778", 1)
	candidates := []string{relay, direct}
	if config.GetBikaAPIOverride() != "" {
		candidates = []string{direct}
	}

	token, err := bikaTokenValue(false)
	if err != nil {
		return nil, "", err
	}
	return fetchImageFromCandidates(candidates, token)
}

// fetchImageFromCandidates 依次尝试候选地址，取到第一张成功返回的图片。
func fetchImageFromCandidates(candidates []string, token string) ([]byte, string, error) {
	client := &http.Client{Timeout: bikaTimeout}
	var lastErr error
	for _, target := range candidates {
		req, err := http.NewRequest("GET", target, nil)
		if err != nil {
			lastErr = err
			continue
		}
		// 图片本身不校验签名，但带上登录态与来源可避开部分节点的防盗链。
		req.Header.Set("User-Agent", bikaUserAgent)
		req.Header.Set("authorization", token)
		req.Header.Set("Referer", "https://picaapi.picacomic.com/")

		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		if resp.StatusCode >= 400 {
			resp.Body.Close()
			lastErr = fmt.Errorf("bika: 图片 HTTP %d", resp.StatusCode)
			continue
		}
		data, err := io.ReadAll(io.LimitReader(resp.Body, bikaImageSize+1))
		resp.Body.Close()
		if err != nil {
			lastErr = err
			continue
		}
		if len(data) == 0 {
			lastErr = errors.New("bika: 图片响应为空")
			continue
		}
		if len(data) > bikaImageSize {
			lastErr = errors.New("bika: 图片过大")
			continue
		}
		contentType := resp.Header.Get("Content-Type")
		if contentType == "" {
			contentType = http.DetectContentType(data)
		}
		return data, contentType, nil
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 图片获取失败")
	}
	return nil, "", lastErr
}

// BikaImageFromProxyURL 解析本项目生成的封面代理地址并取回图片，
// 供刮削写回时缓存封面使用（通用下载器不带登录态，取不到哔咔图片）。
func BikaImageFromProxyURL(rawURL string) ([]byte, string, error) {
	if !strings.HasPrefix(rawURL, BikaImageProxyPath) {
		return nil, "", errors.New("not a bika proxy url")
	}
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return nil, "", err
	}
	query := parsed.Query()
	return BikaFetchImage(query.Get("fs"), query.Get("p"))
}

// ResetBikaToken 丢弃内存中的登录态，下次请求会重新登录。
// 凭据变更时必须调用，否则会一直沿用上一个账号的 token。
func ResetBikaToken() {
	bikaTokenMu.Lock()
	bikaToken = ""
	bikaTokenAt = time.Time{}
	bikaTokenMu.Unlock()
}

func init() {
	RegisterMetadataProvider(bikaMetadataProvider{})
}
