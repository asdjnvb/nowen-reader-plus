package comicsource

// Bika（哔咔）在线阅读适配器。
//
// 与元数据刮削（internal/service/metadata_bika.go）共用同一套官方 APP 协议：
//  1. 固定 api-key / app-* 头，每个请求带 HMAC-SHA256 签名；
//  2. 账号密码换 token，token 失效时重登一次；
//  3. 图片统一由后端代取，前端只拿到本项目的图片代理地址。
//
// 与刮削实现的区别：在线阅读要把「章节」展开成「页」，因为在线阅读骨架
// （/api/comics/:id/pages → /page/:index）是按页定位的。展开方式是把每页
// 的图片地址直接编码进 ManifestItem.Ref，Content 只做解码，不再发请求，
// 这样翻页时不会为每一页重新拉一次章节接口。
//
// 账号凭据与 API 线路沿用站点配置（NOWEN_BIKA_EMAIL / NOWEN_BIKA_PASSWORD /
// NOWEN_BIKA_API），因此刮削里配好账号后，在线阅读不需要再配一遍。

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/netproxy"
)

const (
	bikaAPIKey     = "C69BAF41DA5ABD1FFEDC6D2FEA56B"
	bikaSecretKey  = "~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn"
	bikaNonce      = "4ce7a7aa759b40f794d189a88b84aba8"
	bikaAccept     = "application/vnd.picacomic.com.v1+json"
	bikaUserAgent  = "okhttp/3.8.1"
	bikaAppVersion = "2.2.1.3.3.4"
	bikaAppBuild   = "45"

	bikaRelayHost  = "https://picaapi.go2778.com"
	bikaOriginHost = "https://picaapi.picacomic.com"

	bikaTimeout       = 20 * time.Second // 中转站抖动明显：单次给 20s，靠重试兜底
	bikaOriginTimeout = 6 * time.Second  // 官方域名在多数国内网络已不可达，只给一次握手机会
	bikaTokenTTL      = 6 * time.Hour
	bikaMaxResponse   = 8 << 20
	bikaMaxChapters   = 300  // 单本最多展开的话数，防止异常数据把目录撑爆
	bikaMaxPages      = 5000 // 单本最多页数
	bikaProbeOrders   = 5    // 章节接口失败时按话号探测的上限
	bikaPageSize      = 20   // 哔咔分页接口的每页条目数（服务端返回 limit 时以返回值为准）

	// 图床冷缓存回源很慢（实测 30s+），命中后 1~2s。给足单次超时再重试一轮，
	// 首轮超时通常已经把回源打热，第二轮就能秒回。
	bikaImageTimeout    = 30 * time.Second
	bikaImageAttempts   = 2
	bikaImageRetryDelay = 2 * time.Second
)

type bikaProvider struct {
	instance Instance
	hosts    []string

	hostMu        sync.RWMutex
	preferredHost string

	imageMu    sync.RWMutex
	imageHosts map[string]bool
}

// DefaultBaseURL 返回内置源在未填地址时使用的默认线路。
// 只有自带固定端点的适配器（哔咔 / 禁漫）需要实现，其余源返回空串。
func DefaultBaseURL(provider string) string {
	switch strings.ToLower(strings.TrimSpace(provider)) {
	case "bika":
		if override := config.GetBikaAPIOverride(); override != "" {
			return override
		}
		return bikaRelayHost
	case "jm":
		// 禁漫域名变动频繁，这里只给首个内置域名，实例内部会自行轮询全部域名。
		return defaultJMBaseURL()
	}
	return ""
}

func newBikaProvider(instance Instance) (Provider, error) {
	hosts := make([]string, 0, 3)
	appendHost := func(raw string) {
		raw = strings.TrimRight(strings.TrimSpace(raw), "/")
		if raw == "" {
			return
		}
		for _, existing := range hosts {
			if existing == raw {
				return
			}
		}
		hosts = append(hosts, raw)
	}
	appendHost(instance.BaseURL)
	appendHost(config.GetBikaAPIOverride())
	appendHost(bikaRelayHost)
	appendHost(bikaOriginHost)
	return &bikaProvider{
		instance:   instance,
		hosts:      hosts,
		imageHosts: map[string]bool{},
	}, nil
}

// ============================================================
// 签名与登录态（进程级共享：账号是全局配置，所有实例共用一份 token）
// ============================================================

var (
	bikaStateMu sync.Mutex
	bikaToken   string
	bikaTokenAt time.Time
)

func bikaSignature(path, timestamp, method string) string {
	key := strings.ToLower(path + timestamp + bikaNonce + method + bikaAPIKey)
	mac := hmac.New(sha256.New, []byte(bikaSecretKey))
	mac.Write([]byte(key))
	return hex.EncodeToString(mac.Sum(nil))
}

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

// bikaLogin 用站点配置里的账号密码换 token。
//
// 多线路并行竞速：官方域名在部分网络下完全不可达（会白等一个超时），
// 中转有时也会抖；并发发出后取第一个成功的响应，最坏耗时等于单次超时。
func bikaLogin(ctx context.Context, hosts []string) (string, error) {
	email, password := config.GetBikaCredentials()
	if email == "" || password == "" {
		return "", errors.New("bika: 未配置账号密码（设置 → 刮削 → 哔咔）")
	}
	body, _ := json.Marshal(map[string]string{"email": email, "password": password})

	type loginOutcome struct {
		token string
		err   error
	}
	loginCtx, cancel := context.WithCancel(ctx)
	defer cancel()

	ch := make(chan loginOutcome, len(hosts))
	for _, host := range hosts {
		go func(target string) {
			status, data, err := bikaCall(loginCtx, target, "POST", "auth/sign-in", body, "")
			if err != nil {
				ch <- loginOutcome{err: err}
				return
			}
			if status == 401 || status == 400 {
				ch <- loginOutcome{err: fmt.Errorf("bika: 登录被拒绝（HTTP %d），请检查账号密码", status)}
				return
			}
			if status >= 400 {
				ch <- loginOutcome{err: fmt.Errorf("bika: 登录 HTTP %d", status)}
				return
			}
			var payload struct {
				Data struct {
					Token string `json:"token"`
				} `json:"data"`
			}
			if err := json.Unmarshal(data, &payload); err != nil || payload.Data.Token == "" {
				ch <- loginOutcome{err: errors.New("bika: 登录响应缺少 token")}
				return
			}
			ch <- loginOutcome{token: payload.Data.Token}
		}(host)
	}

	var lastErr error
	for range hosts {
		result := <-ch
		if result.err == nil && result.token != "" {
			return result.token, nil
		}
		if result.err != nil {
			lastErr = result.err
		}
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 登录失败")
	}
	return "", lastErr
}

// bikaTokenValue 返回可用 token；force 为 true 时强制重登。
func bikaTokenValue(ctx context.Context, hosts []string, force bool) (string, error) {
	bikaStateMu.Lock()
	defer bikaStateMu.Unlock()
	if !force && bikaToken != "" && time.Since(bikaTokenAt) < bikaTokenTTL {
		return bikaToken, nil
	}
	token, err := bikaLogin(ctx, hosts)
	if err != nil {
		return "", err
	}
	bikaToken = token
	bikaTokenAt = time.Now()
	return token, nil
}

// ResetBikaSourceToken 丢弃在线书源侧的 token，供账号变更后排障使用。
func ResetBikaSourceToken() {
	bikaStateMu.Lock()
	bikaToken = ""
	bikaTokenAt = time.Time{}
	bikaStateMu.Unlock()
}

// bikaCall 发一次请求，返回状态码与响应体。
func bikaCall(ctx context.Context, host, method, path string, body []byte, token string) (int, []byte, error) {
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	target := strings.TrimRight(host, "/") + "/" + path
	if err := checkPublicHost(target, netproxy.UsesProxy(netproxy.ScopeMetadata, hostOf(target))); err != nil {
		return 0, nil, err
	}
	req, err := http.NewRequestWithContext(ctx, method, target, reader)
	if err != nil {
		return 0, nil, err
	}
	for name, value := range bikaHeaders(path, method, token) {
		req.Header.Set(name, value)
	}
	client := &http.Client{Timeout: bikaHostTimeout(host), Transport: netproxy.Transport(netproxy.ScopeMetadata)}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, bikaMaxResponse))
	if err != nil {
		return resp.StatusCode, nil, err
	}
	return resp.StatusCode, data, nil
}

// bikaHostTimeout 给不同线路不同的等待时间：官方域名在部分网络下已不可达，
// 在它身上等满一个完整超时纯属浪费，只要给它足够做一次 TCP+TLS 的机会即可。
func bikaHostTimeout(host string) time.Duration {
	if strings.Contains(strings.ToLower(host), "picacomic.com") {
		return bikaOriginTimeout
	}
	return bikaTimeout
}

// bikaEnvelope 是哔咔接口的统一外层。
type bikaEnvelope struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data"`
}

// bikaRequest 在瞬态失败（超时、连接被重置、5xx）时重试，其它错误直接返回。
// 中转站对详情/章节接口的抖动是常态：同一个 URL 可能这次 20s 超时、下次 1s 返回。
func (p *bikaProvider) bikaRequest(ctx context.Context, method, path string, body []byte) (json.RawMessage, error) {
	var lastErr error
	for try := 0; try < 2; try++ {
		data, err := p.bikaRequestOnce(ctx, method, path, body)
		if err == nil {
			return data, nil
		}
		lastErr = err
		if ctx.Err() != nil || !isTransientBikaError(err) {
			break
		}
		select {
		case <-ctx.Done():
			return nil, lastErr
		case <-time.After(time.Duration(try+1) * 500 * time.Millisecond):
		}
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 请求失败")
	}
	return nil, lastErr
}

// isTransientBikaError 判断是否值得重试：网络层错误与 5xx 都是瞬态的，
// 4xx（签名错、无权限、参数错）重试只会浪费时间。
func isTransientBikaError(err error) bool {
	if err == nil {
		return false
	}
	message := strings.ToLower(err.Error())
	if strings.Contains(message, "http 4") {
		return false
	}
	if strings.Contains(message, "未配置账号密码") || strings.Contains(message, "登录被拒绝") {
		return false
	}
	return true
}

// bikaRequestOnce 带线路回退与 401 重登的单次请求封装。
func (p *bikaProvider) bikaRequestOnce(ctx context.Context, method, path string, body []byte) (json.RawMessage, error) {
	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		token, err := bikaTokenValue(ctx, p.hosts, attempt > 0)
		if err != nil {
			return nil, err
		}
		relogin := false
		for _, host := range p.orderedHosts() {
			status, data, err := bikaCall(ctx, host, method, path, body, token)
			if err != nil {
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
			var envelope bikaEnvelope
			if err := json.Unmarshal(data, &envelope); err != nil {
				lastErr = fmt.Errorf("bika: 响应解析失败: %w", err)
				continue
			}
			if envelope.Code != 200 {
				lastErr = fmt.Errorf("bika: 接口返回 code=%d %s", envelope.Code, envelope.Message)
				continue
			}
			p.markHostAlive(host)
			return envelope.Data, nil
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

// orderedHosts 把最近成功过的线路提到最前：官方域名在部分网络下不可达，
// 每次都先撞一次会白白多等一个超时。
func (p *bikaProvider) orderedHosts() []string {
	p.hostMu.RLock()
	preferred := p.preferredHost
	p.hostMu.RUnlock()
	if preferred == "" {
		return p.hosts
	}
	for _, host := range p.hosts {
		if host == preferred {
			ordered := make([]string, 0, len(p.hosts))
			ordered = append(ordered, preferred)
			for _, other := range p.hosts {
				if other != preferred {
					ordered = append(ordered, other)
				}
			}
			return ordered
		}
	}
	return p.hosts
}

func (p *bikaProvider) markHostAlive(host string) {
	p.hostMu.Lock()
	p.preferredHost = host
	p.hostMu.Unlock()
}

// ============================================================
// 数据结构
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
	PagesCount  int       `json:"pagesCount"`
	EpsCount    int       `json:"epsCount"`
	Finished    bool      `json:"finished"`
	UpdatedAt   string    `json:"updated_at"`
	Thumb       bikaImage `json:"thumb"`
}

type bikaChapter struct {
	ID    string `json:"_id"`
	Title string `json:"title"`
	Order int    `json:"order"`
}

type bikaPage struct {
	ID    string    `json:"_id"`
	Media bikaImage `json:"media"`
}

// ============================================================
// Provider 实现
// ============================================================

func (p *bikaProvider) ID() string { return SourceBika }

func (p *bikaProvider) Search(ctx context.Context, query string, page int) ([]Book, error) {
	keyword := strings.TrimSpace(query)
	if keyword == "" {
		return nil, nil
	}
	if page < 1 {
		page = 1
	}
	body, _ := json.Marshal(map[string]interface{}{"keyword": keyword, "sort": "ua"})
	// 签名必须覆盖完整的带查询串路径。
	raw, err := p.bikaRequest(ctx, "POST", fmt.Sprintf("comics/advanced-search?page=%d", page), body)
	if err != nil {
		return nil, err
	}
	var payload struct {
		Comics struct {
			Docs []bikaComic `json:"docs"`
		} `json:"comics"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, fmt.Errorf("bika: 搜索响应解析失败: %w", err)
	}
	books := make([]Book, 0, len(payload.Comics.Docs))
	for _, comic := range payload.Comics.Docs {
		if book := p.toBook(comic); book != nil {
			books = append(books, *book)
		}
	}
	return books, nil
}

func (p *bikaProvider) toBook(comic bikaComic) *Book {
	title := strings.TrimSpace(comic.Title)
	if strings.TrimSpace(comic.ID) == "" || title == "" {
		return nil
	}
	return &Book{
		ID:           comic.ID,
		Title:        title,
		Author:       strings.TrimSpace(comic.Author),
		Description:  strings.TrimSpace(comic.Description),
		CoverURL:     p.imageURL(comic.Thumb),
		Type:         "comic",
		SourceID:     SourceBika,
		Categories:   trimList(comic.Categories),
		Tags:         trimList(comic.Tags),
		ChineseTeam:  strings.TrimSpace(comic.ChineseTeam),
		PageCount:    comic.PagesCount,
		EpisodeCount: comic.EpsCount,
		Finished:     comic.Finished,
		UpdatedAt:    strings.TrimSpace(comic.UpdatedAt),
	}
}

func (p *bikaProvider) Detail(ctx context.Context, ref string) (*Book, error) {
	comicID := strings.TrimSpace(ref)
	if comicID == "" {
		return nil, errors.New("bika: 缺少漫画 ID")
	}
	raw, err := p.bikaRequest(ctx, "GET", "comics/"+url.PathEscape(comicID), nil)
	if err != nil {
		return nil, err
	}
	var payload struct {
		Comic bikaComic `json:"comic"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, fmt.Errorf("bika: 详情响应解析失败: %w", err)
	}
	book := p.toBook(payload.Comic)
	if book == nil {
		return nil, errors.New("bika: 详情为空")
	}
	return book, nil
}

// Manifest 把全部章节展开成页级条目。
//
// 每个条目对应一张图，Ref 直接编码图片地址，因此 Content 不再发请求；
// 代价是首次打开目录要多拉几次章节分页接口，之后由 Manager 缓存。
func (p *bikaProvider) Manifest(ctx context.Context, ref string) (*Manifest, error) {
	comicID := strings.TrimSpace(ref)
	if comicID == "" {
		return nil, errors.New("bika: 缺少漫画 ID")
	}
	// 章节接口（/eps）在中转线路下经常返回空 body，页图接口却稳定，
	// 因此这里不依赖 /eps：先取详情里的 epsCount，再按话号直接拉页。
	// 单话本子（哔咔大多数）只发两次请求。
	count := p.chapterCount(ctx, comicID)
	if count <= 0 {
		count = 1
	}
	if count > bikaMaxChapters {
		count = bikaMaxChapters
	}
	chapters := make([]bikaChapter, 0, count)
	for order := 1; order <= count; order++ {
		chapters = append(chapters, bikaChapter{Order: order, Title: fmt.Sprintf("第 %d 话", order)})
	}
	manifest, err := p.buildManifest(ctx, comicID, chapters, nil)
	if err != nil {
		return nil, err
	}
	if len(manifest.Items) == 0 {
		return nil, errors.New("bika: 未取到任何页，可能是线路抖动，请重试")
	}
	return manifest, nil
}

// chapterCount 从详情接口取话数；失败时返回 0，由调用方按单话处理。
func (p *bikaProvider) chapterCount(ctx context.Context, comicID string) int {
	detailCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	raw, err := p.bikaRequest(detailCtx, "GET", "comics/"+url.PathEscape(comicID), nil)
	if err != nil {
		return 0
	}
	var payload struct {
		Comic struct {
			EpsCount int `json:"epsCount"`
		} `json:"comic"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return 0
	}
	return payload.Comic.EpsCount
}

// buildManifest 把章节展开成页级条目；preset 里的章节页已拉好，不再重复请求。
func (p *bikaProvider) buildManifest(ctx context.Context, comicID string, chapters []bikaChapter, preset map[int][]bikaPage) (*Manifest, error) {

	items := make([]ManifestItem, 0, 64)
	seq := 0

	// 章节页并发拉取：中转站单次 TTFB 可达十余秒，串行展开一本多话漫画
	// 会把首屏拖到几分钟。并发 4 路既压住耗时，也不至于把对方站点打疼。
	limit := len(chapters)
	if limit > bikaMaxChapters {
		limit = bikaMaxChapters
	}
	pageLists := make([][]bikaPage, limit)
	sem := make(chan struct{}, 4)
	var wg sync.WaitGroup
	var errMu sync.Mutex
	var firstErr error
	for index := 0; index < limit; index++ {
		if pages, ok := preset[chapters[index].Order]; ok {
			pageLists[index] = pages
			continue
		}
		wg.Add(1)
		go func(slot int, chapter bikaChapter) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-ctx.Done():
				errMu.Lock()
				if firstErr == nil {
					firstErr = ctx.Err()
				}
				errMu.Unlock()
				return
			}
			pages, err := p.chapterPages(ctx, comicID, chapter.Order)
			if err != nil {
				// 下载场景必须是完整的一本：任意一话页清单失败都中止任务，
				// 不能像在线阅读那样静默跳过（否则会产出缺话的 CBZ）。
				errMu.Lock()
				if firstErr == nil {
					firstErr = fmt.Errorf("第 %d 话页图清单拉取失败: %w", chapter.Order, err)
				}
				errMu.Unlock()
				return
			}
			pageLists[slot] = pages
		}(index, chapters[index])
	}
	wg.Wait()
	if firstErr != nil {
		return nil, fmt.Errorf("bika: %w", firstErr)
	}

	for index := 0; index < limit; index++ {
		chapter := chapters[index]
		for _, page := range pageLists[index] {
			if seq >= bikaMaxPages {
				break
			}
			imageURL := p.imageURL(page.Media)
			if imageURL == "" {
				continue
			}
			items = append(items, ManifestItem{
				Seq:       seq,
				ID:        fmt.Sprintf("%s-%d", chapter.ID, seq),
				Title:     bikaPageTitle(chapter, seq),
				Ref:       encodeBikaPageRef(imageURL),
				Kind:      "page",
				MediaType: "image",
				Volume:    chapter.Title,
			})
			seq++
		}
	}
	return &Manifest{Items: items}, nil
}

func bikaPageTitle(chapter bikaChapter, seq int) string {
	title := strings.TrimSpace(chapter.Title)
	label := fmt.Sprintf("第 %d 页", seq+1)
	if title == "" {
		return label
	}
	return title + " · " + label
}

// chapters 拉取全部章节，自动跟随分页。
func (p *bikaProvider) chapters(ctx context.Context, comicID string) ([]bikaChapter, error) {
	var all []bikaChapter
	page := 1
	for page <= bikaMaxChapters {
		raw, err := p.bikaRequest(ctx, "GET", fmt.Sprintf("comics/%s/eps?page=%d", url.PathEscape(comicID), page), nil)
		if err != nil {
			if page == 1 {
				return nil, err
			}
			break
		}
		var payload struct {
			Eps struct {
				Docs  []bikaChapter `json:"docs"`
				Total int           `json:"total"`
				Pages int           `json:"pages"`
				Page  int           `json:"page"`
			} `json:"eps"`
		}
		if err := json.Unmarshal(raw, &payload); err != nil {
			if page == 1 {
				return nil, fmt.Errorf("bika: 章节响应解析失败: %w", err)
			}
			break
		}
		all = append(all, payload.Eps.Docs...)
		if payload.Eps.Pages <= 0 || page >= payload.Eps.Pages || len(payload.Eps.Docs) == 0 {
			break
		}
		page++
	}
	// 按 order 升序：接口偶尔乱序，阅读顺序必须稳定。
	sortBikaChapters(all)
	return all, nil
}

func sortBikaChapters(chapters []bikaChapter) {
	for i := 1; i < len(chapters); i++ {
		for j := i; j > 0 && chapters[j].Order < chapters[j-1].Order; j-- {
			chapters[j], chapters[j-1] = chapters[j-1], chapters[j]
		}
	}
}

// chapterPages 拉取某一章的图片列表，自动跟随分页。
func (p *bikaProvider) chapterPages(ctx context.Context, comicID string, order int) ([]bikaPage, error) {
	var all []bikaPage
	page := 1
	for page <= 200 {
		raw, err := p.bikaRequest(ctx, "GET", fmt.Sprintf("comics/%s/order/%d/pages?page=%d", url.PathEscape(comicID), order, page), nil)
		if err != nil {
			if page == 1 {
				return nil, err
			}
			break
		}
		var payload struct {
			Pages struct {
				Docs  []bikaPage `json:"docs"`
				Total int        `json:"total"`
				Pages int        `json:"pages"`
				Limit int        `json:"limit"`
			} `json:"pages"`
		}
		if err := json.Unmarshal(raw, &payload); err != nil {
			if page == 1 {
				return nil, fmt.Errorf("bika: 页图响应解析失败: %w", err)
			}
			break
		}
		all = append(all, payload.Pages.Docs...)
		if payload.Pages.Pages <= 0 || page >= payload.Pages.Pages || len(payload.Pages.Docs) == 0 {
			break
		}
		page++
	}
	return all, nil
}

// Content 只解码 Manifest 里存好的图片地址，不发任何请求。
func (p *bikaProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	imageURL, err := decodeBikaPageRef(itemRef)
	if err != nil {
		return nil, err
	}
	return &Content{Images: []string{imageURL}, MediaType: "image"}, nil
}

// Image 代取一页图片。哔咔图床单独发防盗链，因此带上来源与 UA。
//
// 网络现实（国内线路实测）：
//   - storage1.picacomic.com 已不可达，域名解析到黑洞；
//   - storage1.go2778.com 是中转镜像，可用；
//   - 封面走 /static/tobeimg/<token>/rs:fill:.../g:sm/<base64> 缩略图外壳，
//     该地址会 301 跳到被封的 img.safedataplj.com，必须解出 base64 里的原图；
//   - 冷缓存首包要 30s 以上（回源），命中 CDN 缓存后 1~2s。
//
// 因此候选顺序为「解包后的镜像 → 直接镜像 → 原始地址」，并给图片单独的
// 长超时与一轮重试：首轮超时往往已经把回源打热，第二轮能秒回。
func (p *bikaProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	target, err := resolveBikaImageTarget(rawURL)
	if err != nil {
		return nil, "", err
	}
	if target == "" {
		return nil, "", errors.New("bika: 图片地址为空")
	}
	if !p.ValidateImageHost(target) {
		return nil, "", errors.New("bika: 图片主机不在白名单内")
	}
	headers := map[string]string{
		"User-Agent": bikaUserAgent,
		"Referer":    bikaOriginHost + "/",
	}
	candidates := bikaImageCandidates(target)
	var lastErr error
	for attempt := 0; attempt < bikaImageAttempts; attempt++ {
		if attempt > 0 {
			// 回源已被上一轮触发，稍等缓存落地。
			select {
			case <-ctx.Done():
				return nil, "", ctx.Err()
			case <-time.After(bikaImageRetryDelay):
			}
		}
		for _, candidate := range candidates {
			// 官方图床域名已不可达，别在首轮就白等一个完整超时，留到最后一轮兜底。
			if attempt == 0 && bikaHostTimeout(candidate) == bikaOriginTimeout {
				continue
			}
			data, mediaType, err := FetchWithOptions(ctx, candidate, headers["Referer"], DefaultMaxImageBytes, headers, RequestOptions{Timeout: bikaHostTimeoutForImage(candidate)})
			if err != nil {
				lastErr = err
				continue
			}
			if len(data) == 0 {
				lastErr = errors.New("bika: 图片为空")
				continue
			}
			p.rememberImageHost(candidate)
			return data, mediaType, nil
		}
	}
	if lastErr == nil {
		lastErr = errors.New("bika: 图片获取失败")
	}
	return nil, "", lastErr
}

// bikaHostTimeoutForImage 图床需要比接口更宽的等待：冷缓存回源实测 30s 起步。
// 已经不可达的官方域名仍只给一次握手机会。
func bikaHostTimeoutForImage(rawURL string) time.Duration {
	if strings.Contains(strings.ToLower(rawURL), "picacomic.com") {
		return bikaOriginTimeout
	}
	return bikaImageTimeout
}

// bikaImageCandidates 给出按可用性排序的候选地址，去重后返回。
func bikaImageCandidates(target string) []string {
	out := make([]string, 0, 3)
	add := func(raw string) {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			return
		}
		for _, existing := range out {
			if existing == raw {
				return
			}
		}
		out = append(out, raw)
	}
	// tobeimg 缩略图外壳里裹着原图地址，解出来直接走镜像。
	if original := bikaUnwrapThumb(target); original != "" {
		add(bikaMirrorURL(original))
	}
	add(bikaMirrorURL(target))
	add(target)
	return out
}

// bikaUnwrapThumb 从 /static/tobeimg/<token>/rs:.../<base64> 里取出原图地址。
func bikaUnwrapThumb(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	segments := strings.Split(strings.Trim(parsed.EscapedPath(), "/"), "/")
	index := -1
	for i, segment := range segments {
		if segment == "tobeimg" {
			index = i
			break
		}
	}
	if index < 0 || len(segments) <= index+1 {
		return ""
	}
	payload := segments[len(segments)-1]
	if dot := strings.LastIndex(payload, "."); dot > 0 {
		payload = payload[:dot]
	}
	if payload == "" {
		return ""
	}
	for _, encoding := range []*base64.Encoding{base64.RawURLEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.StdEncoding} {
		decoded, decodeErr := encoding.DecodeString(payload)
		if decodeErr != nil {
			continue
		}
		text := strings.TrimSpace(string(decoded))
		if strings.HasPrefix(text, "http://") || strings.HasPrefix(text, "https://") {
			return text
		}
	}
	return ""
}

// bikaMirrorURL 把 picacomic.com 域名换成 go2778.com 镜像，其它域名原样返回。
func bikaMirrorURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Host == "" {
		return raw
	}
	host := parsed.Hostname()
	lower := strings.ToLower(host)
	if strings.Contains(lower, "go2778.com") || !strings.HasSuffix(lower, "picacomic.com") {
		return raw
	}
	mirrored := strings.Replace(lower, "picacomic.com", "go2778.com", 1)
	parsed.Host = strings.Replace(parsed.Host, host, mirrored, 1)
	return parsed.String()
}

// ValidateImageHost 只允许实际见过的图床域名，避免图片代理被当成开放代理。
func (p *bikaProvider) ValidateImageHost(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Hostname() == "" {
		return false
	}
	host := strings.ToLower(parsed.Hostname())
	if strings.HasSuffix(host, "picacomic.com") || strings.HasSuffix(host, "go2778.com") {
		return true
	}
	p.imageMu.RLock()
	seen := p.imageHosts[host]
	p.imageMu.RUnlock()
	return seen
}

// rememberImageHost 记录接口返回过的图床域名。
func (p *bikaProvider) rememberImageHost(rawURL string) {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Hostname() == "" {
		return
	}
	p.imageMu.Lock()
	p.imageHosts[strings.ToLower(parsed.Hostname())] = true
	p.imageMu.Unlock()
}

// imageURL 拼图片直链并顺手登记图床域名。
func (p *bikaProvider) imageURL(image bikaImage) string {
	fileServer := strings.TrimRight(strings.TrimSpace(image.FileServer), "/")
	path := strings.TrimLeft(strings.TrimSpace(image.Path), "/")
	if fileServer == "" || path == "" {
		return ""
	}
	direct := fileServer + "/static/" + path
	if strings.Contains(fileServer, "static") {
		direct = fileServer + "/" + path
	}
	if _, err := url.Parse(direct); err != nil {
		return ""
	}
	p.rememberImageHost(direct)
	return direct
}

// ============================================================
// Ref 编解码
// ============================================================

const bikaRefPrefix = "bika:"

// resolveBikaImageTarget 同时兼容 Manifest 的不透明页引用（bika:<base64(url)>）
// 与封面/调试直接传入的原始 URL；下载器传的是 ManifestItem.Ref。
func resolveBikaImageTarget(raw string) (string, error) {
	target := strings.TrimSpace(raw)
	if strings.HasPrefix(target, bikaRefPrefix) {
		decoded, err := decodeBikaPageRef(target)
		if err != nil {
			return "", err
		}
		return strings.TrimSpace(decoded), nil
	}
	return target, nil
}

func encodeBikaPageRef(imageURL string) string {
	return bikaRefPrefix + base64.RawURLEncoding.EncodeToString([]byte(imageURL))
}

func decodeBikaPageRef(ref string) (string, error) {
	encoded := strings.TrimPrefix(strings.TrimSpace(ref), bikaRefPrefix)
	if encoded == "" {
		return "", errors.New("bika: 页引用为空")
	}
	raw, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return "", fmt.Errorf("bika: 页引用解码失败: %w", err)
	}
	return string(raw), nil
}

// trimList 去空去重，保留原顺序。
func trimList(values []string) []string {
	if len(values) == 0 {
		return nil
	}
	seen := make(map[string]bool, len(values))
	out := make([]string, 0, len(values))
	for _, value := range values {
		trimmed := strings.TrimSpace(value)
		if trimmed == "" || seen[trimmed] {
			continue
		}
		seen[trimmed] = true
		out = append(out, trimmed)
	}
	return out
}
