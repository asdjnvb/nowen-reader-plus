package comicsource

// 禁漫（JM / 18comic）在线阅读源。
//
// 与元数据刮削（internal/service/metadata_jm.go）共用同一套移动端 APP 协议：
//
//  1. 请求头带 token = md5(ts + APP_TOKEN_SECRET)、tokenparam = "ts,APP版本"；
//  2. 响应体是 {"code":200,"data":"<base64>"}，data 需 base64 解码后用
//     AES-256-ECB 解密，密钥为 md5(ts + APP_DATA_SECRET) 的 32 位十六进制字符串；
//  3. 接口要求携带 cookie，cookie 从 /setting 响应里取（内容不校验，但不能不带）；
//     同一个响应还会给出当前图床域名（img_host）与 APP 版本号；
//  4. 域名变动频繁，因此内置多域名轮询 + 域名服务器兜底更新；
//  5. 章节页图有纵向分块混淆，需要按 scramble_id 还原（见 jmDescramble）。
//
// service 包已经 import 了 source，因此这里不能复用它的实现：本文件是一份
// 只保留「搜索 / 详情 / 目录 / 取图」所需子集的独立实现，改动时两边都要看。

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/image/webp"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/netproxy"
)

const (
	jmTokenSecret = "185Hcomic3PAPP7R"
	jmDataSecret  = "185Hcomic3PAPP7R"
	jmAppVersion  = "2.1.14"
	jmUserAgent   = "Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/91.0.4472.114 Safari/537.36"

	jmTimeout       = 35 * time.Second
	jmDialTimeout   = 12 * time.Second
	jmMaxResponse   = 6 << 20
	jmImageMaxBytes = 16 << 20

	jmCookieTTL   = 6 * time.Hour
	jmDeadTTL     = 5 * time.Minute
	jmScrambleTTL = 12 * time.Hour

	jmFastTimeout  = 25 * time.Second // 已知可用线路的单请求上限（禁漫单次响应常在 6~12s）
	jmProbeTimeout = 30 * time.Second // 全量探测时每一批的上限

	jmProbeBatch   = 4 // 每批并发探测几个域名
	jmChapterFetch = 8 // 展开目录时并发拉几话的页图清单

	jmImageBadTTL      = 2 * time.Minute
	jmImageAttemptTTL  = 20 * time.Second
	jmImageTotalBudget = 50 * time.Second
	jmImageBatchSize   = 3
	jmMaxChapters      = 400
	jmMaxPages         = 6000
	jmDefaultLimit     = 200
)

// 内置 API 域名（顺序即优先级，失败自动换下一个）。
var jmAPIDomains = []string{
	"www.cdnutc.club",
	"www.cdnutc.cc",
	"www.cdngwc.net",
	"www.cdngwc.club",
	"www.cdnaspa.vip",
	"www.cdnaspa.club",
	"www.cdnplaystation6.vip",
	"www.cdnplaystation6.cc",
	"www.jmeadpoolcdn.one",
	"www.jmapiproxyxxx.one",
	"www.jmeadpoolcdn.life",
}

// 内置图床域名。
var jmImageDomains = []string{
	"cdn-msp.jmdanjonproxy.vip",
	"cdn-msp2.jmdanjonproxy.vip",
	"cdn-msp.jmdanjonproxy.xyz",
	"cdn-msp12.jmdanjonproxy.xyz",
	"cdn-msp.jmapiproxy3.cc",
	"cdn-msp2.jmapiproxy3.cc",
	"cdn-msp.jmapiproxy1.cc",
	"cdn-msp.jmapiproxy2.cc",
	"cdn-msp2.jmapiproxy2.cc",
	"cdn-msp3.jmapiproxy2.cc",
	"cdn-msp.jmapinodeudzn.net",
	"cdn-msp3.jmapinodeudzn.net",
}

var (
	jmStateMu   sync.Mutex
	jmCookie    string
	jmCookieAt  time.Time
	jmVersion   string
	jmCurHost   string
	jmDeadHosts = map[string]time.Time{}
	jmSeenImage = map[string]bool{}

	// 图床健康记忆：最近成功过的图床优先，短时间失败的图床后置，避免每页都白等坏线路。
	jmImageGoodOrder []string
	jmImageDeadUntil = map[string]time.Time{}
)

// DefaultBaseURLJM 返回禁漫默认 API 基址，供实例创建时兜底。
func defaultJMBaseURL() string {
	if override := config.GetJMAPIOverride(); override != "" {
		return normalizeJMHost(override)
	}
	if len(jmAPIDomains) > 0 {
		return normalizeJMHost(jmAPIDomains[0])
	}
	return ""
}

type jmProvider struct {
	instance Instance
	hosts    []string
}

func newJMProvider(instance Instance) (Provider, error) {
	hosts := make([]string, 0, len(jmAPIDomains)+2)
	appendHost := func(raw string) {
		raw = normalizeJMHost(raw)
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
	appendHost(config.GetJMAPIOverride())
	for _, domain := range jmAPIDomains {
		appendHost(domain)
	}
	return &jmProvider{instance: instance, hosts: hosts}, nil
}

func normalizeJMHost(domain string) string {
	trimmed := strings.TrimRight(strings.TrimSpace(domain), "/")
	if trimmed == "" {
		return ""
	}
	if strings.HasPrefix(trimmed, "http://") || strings.HasPrefix(trimmed, "https://") {
		return trimmed
	}
	return "https://" + trimmed
}

func jmMD5(text string) string {
	sum := md5.Sum([]byte(text))
	return hex.EncodeToString(sum[:])
}

func jmAppVersionValue() string {
	jmStateMu.Lock()
	defer jmStateMu.Unlock()
	if jmVersion == "" {
		return jmAppVersion
	}
	return jmVersion
}

// jmDecrypt 解密接口返回的 data 字段：base64 → AES-256-ECB → 去 PKCS7 填充。
func jmDecrypt(ts, encoded string) ([]byte, error) {
	trimmed := strings.TrimSpace(encoded)
	if trimmed == "" {
		return nil, errors.New("jm: 响应数据为空")
	}
	raw, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil {
		raw, err = base64.RawStdEncoding.DecodeString(trimmed)
		if err != nil {
			return nil, fmt.Errorf("jm: base64 解码失败: %w", err)
		}
	}
	block, err := aes.NewCipher([]byte(jmMD5(ts + jmDataSecret)))
	if err != nil {
		return nil, err
	}
	blockSize := block.BlockSize()
	if len(raw) == 0 || len(raw)%blockSize != 0 {
		return nil, errors.New("jm: 密文长度不是分组大小的整数倍")
	}
	out := make([]byte, len(raw))
	for offset := 0; offset < len(raw); offset += blockSize {
		block.Decrypt(out[offset:offset+blockSize], raw[offset:offset+blockSize])
	}
	pad := int(out[len(out)-1])
	if pad == 0 || pad > blockSize || pad > len(out) {
		return nil, errors.New("jm: 填充长度非法")
	}
	return out[:len(out)-pad], nil
}

func jmTransport() *http.Transport {
	return &http.Transport{
		Proxy: netproxy.ProxyFunc(netproxy.ScopeMetadata),
		DialContext: (&net.Dialer{
			Timeout:   jmDialTimeout,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		TLSHandshakeTimeout:   jmDialTimeout,
		ResponseHeaderTimeout: jmTimeout,
	}
}

// jmDo 发一次请求，返回状态码、响应体与响应 cookie。
func jmDo(ctx context.Context, host, path string, params url.Values, ts, cookie string) (int, []byte, []*http.Cookie, error) {
	target := strings.TrimRight(host, "/") + path
	if len(params) > 0 {
		target += "?" + params.Encode()
	}
	if err := checkPublicHost(target, netproxy.UsesProxy(netproxy.ScopeMetadata, hostOf(target))); err != nil {
		return 0, nil, nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return 0, nil, nil, err
	}
	req.Header.Set("User-Agent", jmUserAgent)
	req.Header.Set("token", jmMD5(ts+jmTokenSecret))
	req.Header.Set("tokenparam", ts+","+jmAppVersionValue())
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	client := &http.Client{Timeout: jmTimeout, Transport: jmTransport()}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, jmMaxResponse))
	if err != nil {
		return resp.StatusCode, nil, resp.Cookies(), err
	}
	return resp.StatusCode, data, resp.Cookies(), nil
}

type jmEnvelope struct {
	Code int             `json:"code"`
	Msg  string          `json:"msg"`
	Data json.RawMessage `json:"data"`
}

func jmDecodeData(ts string, data json.RawMessage) ([]byte, error) {
	if len(data) == 0 {
		return nil, errors.New("jm: 响应缺少 data")
	}
	var encoded string
	if err := json.Unmarshal(data, &encoded); err == nil {
		return jmDecrypt(ts, encoded)
	}
	return data, nil
}

// jmTryHost 在单个域名上完成一次完整调用（请求 + 解密）。
func jmTryHost(ctx context.Context, host, path string, params url.Values, ts, cookie string) ([]byte, error) {
	status, body, _, err := jmDo(ctx, host, path, params, ts, cookie)
	if err != nil {
		return nil, err
	}
	if status == http.StatusForbidden {
		return nil, errors.New("jm: 403 拒绝访问（当前 IP 地区被限制或被识别为爬虫）")
	}
	if status >= 400 {
		return nil, fmt.Errorf("jm: HTTP %d", status)
	}
	if text := string(body); strings.Contains(text, "Restricted Access!") {
		return nil, errors.New("jm: 禁漫拒绝当前 IP 地区的访问")
	}
	var envelope jmEnvelope
	if err := json.Unmarshal(body, &envelope); err != nil {
		jmDropCookies()
		return nil, fmt.Errorf("jm: 响应解析失败: %w", err)
	}
	if envelope.Code != 200 {
		return nil, fmt.Errorf("jm: 接口返回 code=%d %s", envelope.Code, envelope.Msg)
	}
	return jmDecodeData(ts, envelope.Data)
}

func (p *jmProvider) orderedHosts() []string {
	jmStateMu.Lock()
	current := jmCurHost
	dead := make(map[string]time.Time, len(jmDeadHosts))
	for host, at := range jmDeadHosts {
		dead[host] = at
	}
	jmStateMu.Unlock()

	now := time.Now()
	alive := make([]string, 0, len(p.hosts))
	for _, host := range p.hosts {
		if at, ok := dead[host]; ok && now.Sub(at) < jmDeadTTL {
			continue
		}
		alive = append(alive, host)
	}
	// 全部域名都在屏蔽期内时不能直接失败：禁漫域名常年抖动，短时失败很常见，
	// 宁可再撞一次也不要把在线阅读彻底锁死 5 分钟。
	if len(alive) == 0 {
		alive = append(alive, p.hosts...)
	}
	if current == "" || len(alive) == 0 {
		return alive
	}
	ordered := make([]string, 0, len(alive))
	for _, host := range alive {
		if host == current {
			ordered = append(ordered, host)
			break
		}
	}
	for _, host := range alive {
		if host != current {
			ordered = append(ordered, host)
		}
	}
	return ordered
}

func jmMarkDead(host string) {
	jmStateMu.Lock()
	jmDeadHosts[host] = time.Now()
	jmStateMu.Unlock()
}

func jmMarkAlive(host string) {
	jmStateMu.Lock()
	jmCurHost = host
	delete(jmDeadHosts, host)
	jmStateMu.Unlock()
}

// jmCall 带多域名回退的接口调用，返回解密后的 data（JSON 原文）。
//
// 快路径：已经验证过可用的线路单独试一次（12s 上限）。禁漫一次目录展开
// 可能要打十几个请求，如果每次都做全量域名探测，单次几十秒的握手超时会让
// 整本目录卡上几分钟。只有快路径失败时才进入全量并发探测。
func (p *jmProvider) jmCall(ctx context.Context, path string, params url.Values) ([]byte, error) {
	ts := strconv.FormatInt(time.Now().Unix(), 10)
	cookie := p.ensureCookie(ctx)

	jmStateMu.Lock()
	current := jmCurHost
	jmStateMu.Unlock()
	if current != "" {
		var lastErr error
		for try := 0; try < 2; try++ {
			fastCtx, cancel := context.WithTimeout(ctx, jmFastTimeout)
			data, err := jmTryHost(fastCtx, current, path, params, ts, cookie)
			cancel()
			if err == nil {
				return data, nil
			}
			lastErr = err
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			// 单次抖动不该把好线路判死：留一次重试机会。
			if try == 0 {
				select {
				case <-ctx.Done():
					return nil, ctx.Err()
				case <-time.After(250 * time.Millisecond):
				}
			}
		}
		_ = lastErr
		jmMarkDeadIfHopeless(current, lastErr)
	}

	hosts := p.orderedHosts()
	hosts = jmWithout(hosts, current)
	if len(hosts) == 0 {
		hosts = p.hosts
	}
	if len(hosts) == 0 {
		return nil, errors.New("jm: 所有 API 域名暂不可用（已短期屏蔽，可稍后重试或在设置里指定地址）")
	}

	var lastErr error
	for start := 0; start < len(hosts); start += jmProbeBatch {
		end := start + jmProbeBatch
		if end > len(hosts) {
			end = len(hosts)
		}
		batch := hosts[start:end]

		batchCtx, cancel := context.WithTimeout(ctx, jmProbeTimeout)
		type outcome struct {
			data []byte
			err  error
			host string
		}
		ch := make(chan outcome, len(batch))
		for _, host := range batch {
			go func(h string) {
				data, err := jmTryHost(batchCtx, h, path, params, ts, cookie)
				ch <- outcome{data: data, err: err, host: h}
			}(host)
		}
		for range batch {
			result := <-ch
			if result.err == nil {
				cancel()
				jmMarkAlive(result.host)
				return result.data, nil
			}
			jmMarkDeadIfHopeless(result.host, result.err)
			lastErr = result.err
		}
		cancel()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
	}
	if lastErr == nil {
		lastErr = errors.New("jm: 请求失败")
	}
	return nil, lastErr
}

// jmMarkDeadIfHopeless 只把「必然不可用」的线路判死：DNS 不存在、连接被拒、
// 403/404、返回 HTML。单纯超时只是抖动（禁漫响应本来就要 6~12s），
// 判死会让一次目录展开就把所有域名全屏蔽掉。
func jmMarkDeadIfHopeless(host string, err error) {
	if host == "" || err == nil {
		return
	}
	message := strings.ToLower(err.Error())
	switch {
	case strings.Contains(message, "no such host"),
		strings.Contains(message, "connection refused"),
		strings.Contains(message, "network is unreachable"),
		strings.Contains(message, "http 403"),
		strings.Contains(message, "http 404"),
		strings.Contains(message, "响应解析失败"),
		strings.Contains(message, "拒绝当前 ip"),
		strings.Contains(message, "403 拒绝访问"):
		jmMarkDead(host)
	}
}

func jmWithout(hosts []string, skip string) []string {
	if skip == "" {
		return hosts
	}
	filtered := make([]string, 0, len(hosts))
	for _, host := range hosts {
		if host != skip {
			filtered = append(filtered, host)
		}
	}
	return filtered
}

func (p *jmProvider) ensureCookie(ctx context.Context) string {
	jmStateMu.Lock()
	cached := jmCookie
	fresh := time.Since(jmCookieAt) < jmCookieTTL
	jmStateMu.Unlock()
	if cached != "" && fresh {
		return cached
	}
	p.fetchSetting(ctx)
	jmStateMu.Lock()
	defer jmStateMu.Unlock()
	return jmCookie
}

func (p *jmProvider) dropCookies() {
	jmStateMu.Lock()
	jmCookie = ""
	jmCookieAt = time.Time{}
	jmStateMu.Unlock()
}

func jmDropCookies() {
	jmStateMu.Lock()
	jmCookie = ""
	jmCookieAt = time.Time{}
	jmStateMu.Unlock()
}

// fetchSetting 请求 /setting：取 cookie、图床域名与 APP 版本号。
func (p *jmProvider) fetchSetting(ctx context.Context) {
	hosts := p.orderedHosts()
	if len(hosts) > 2 {
		hosts = hosts[:2]
	}
	if len(hosts) == 0 {
		return
	}
	ts := strconv.FormatInt(time.Now().Unix(), 10)
	status, body, cookies, err := jmDo(ctx, hosts[0], "/setting", nil, ts, "")
	if err != nil || status >= 400 {
		if err != nil {
			jmMarkDead(hosts[0])
		}
		return
	}
	var envelope jmEnvelope
	if json.Unmarshal(body, &envelope) != nil || envelope.Code != 200 {
		return
	}
	decoded, err := jmDecodeData(ts, envelope.Data)
	if err != nil {
		return
	}
	var setting struct {
		ImgHost string `json:"img_host"`
		JM3Ver  string `json:"jm3_version"`
	}
	_ = json.Unmarshal(decoded, &setting)

	jmStateMu.Lock()
	if cookie := jmCookieHeader(cookies); cookie != "" {
		jmCookie = cookie
		jmCookieAt = time.Now()
	}
	if version := strings.TrimSpace(setting.JM3Ver); version != "" {
		jmVersion = version
	}
	if imgHost := strings.TrimSpace(setting.ImgHost); imgHost != "" {
		jmImageDomains = jmPrependDomain(jmImageDomains, imgHost)
	}
	jmStateMu.Unlock()
	jmMarkAlive(hosts[0])
}

func jmCookieHeader(cookies []*http.Cookie) string {
	parts := make([]string, 0, len(cookies))
	for _, cookie := range cookies {
		if cookie == nil || cookie.Name == "" {
			continue
		}
		parts = append(parts, cookie.Name+"="+cookie.Value)
	}
	return strings.Join(parts, "; ")
}

func jmPrependDomain(list []string, domain string) []string {
	trimmed := strings.TrimSpace(domain)
	if trimmed == "" {
		return list
	}
	normalized := normalizeJMHost(trimmed)
	next := make([]string, 0, len(list)+1)
	next = append(next, normalized)
	for _, item := range list {
		if normalizeJMHost(item) != normalized {
			next = append(next, item)
		}
	}
	return next
}

// jmImageHosts 返回按优先级排列的图床基址（含协议）。
func jmImageHosts() []string {
	if override := config.GetJMImageOverride(); override != "" {
		return []string{normalizeJMHost(override)}
	}
	jmStateMu.Lock()
	domains := append([]string{}, jmImageDomains...)
	jmStateMu.Unlock()
	if len(domains) == 0 {
		domains = jmDefaultImageDomainsFallback
	}
	hosts := make([]string, 0, len(domains))
	for _, domain := range domains {
		if host := normalizeJMHost(domain); host != "" {
			hosts = append(hosts, host)
		}
	}
	return hosts
}

var jmDefaultImageDomainsFallback = []string{
	"cdn-msp.jmdanjonproxy.vip",
	"cdn-msp2.jmdanjonproxy.vip",
	"cdn-msp.jmapiproxy1.cc",
	"cdn-msp2.jmapiproxy2.cc",
}

func jmReferer() string {
	jmStateMu.Lock()
	host := jmCurHost
	jmStateMu.Unlock()
	if host == "" {
		host = normalizeJMHost(jmAPIDomains[0])
	}
	return host + "/"
}

// ============================================================
// 数据结构
// ============================================================

type jmCategory struct {
	Title string `json:"title"`
}

type jmSearchItem struct {
	ID          json.RawMessage `json:"id"`
	Name        string          `json:"name"`
	Author      json.RawMessage `json:"author"`
	Description string          `json:"description"`
	Category    jmCategory      `json:"category"`
	CategorySub jmCategory      `json:"category_sub"`
}

type jmSeriesItem struct {
	ID   json.RawMessage `json:"id"`
	Name string          `json:"name"`
	Sort json.RawMessage `json:"sort"`
}

type jmAlbum struct {
	ID          json.RawMessage `json:"id"`
	Name        string          `json:"name"`
	Author      json.RawMessage `json:"author"`
	Authors     json.RawMessage `json:"authors"`
	Description string          `json:"description"`
	Tags        json.RawMessage `json:"tags"`
	Category    jmCategory      `json:"category"`
	CategorySub jmCategory      `json:"category_sub"`
	SeriesID    json.RawMessage `json:"series_id"`
	Series      []jmSeriesItem  `json:"series"`
	TotalPhotos json.RawMessage `json:"total_photos"`
}

type jmPhotoImage struct {
	Name string          `json:"name"`
	Sort json.RawMessage `json:"sort"`
}

// jmImageList 兼容两种 /chapter 返回：早期节点给字符串文件名数组，
// 新节点给 {id,name,sort} 对象数组。
type jmImageList []jmPhotoImage

func (l *jmImageList) UnmarshalJSON(data []byte) error {
	var names []string
	if err := json.Unmarshal(data, &names); err == nil {
		images := make(jmImageList, 0, len(names))
		for _, name := range names {
			if trimmed := strings.TrimSpace(name); trimmed != "" {
				images = append(images, jmPhotoImage{Name: trimmed})
			}
		}
		*l = images
		return nil
	}
	var objects []jmPhotoImage
	if err := json.Unmarshal(data, &objects); err != nil {
		return err
	}
	*l = objects
	return nil
}

type jmChapter struct {
	ID       json.RawMessage `json:"id"`
	Name     string          `json:"name"`
	SeriesID json.RawMessage `json:"series_id"`
	Series   []jmSeriesItem  `json:"series"`
	Images   jmImageList     `json:"images"`
}

// jmRawText 把 string / number 混用的字段统一成文本。
func jmRawText(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var text string
	if err := json.Unmarshal(raw, &text); err == nil {
		return strings.TrimSpace(text)
	}
	var list []string
	if err := json.Unmarshal(raw, &list); err == nil {
		parts := make([]string, 0, len(list))
		for _, item := range list {
			if trimmed := strings.TrimSpace(item); trimmed != "" {
				parts = append(parts, trimmed)
			}
		}
		return strings.Join(parts, ", ")
	}
	var number json.Number
	if err := json.Unmarshal(raw, &number); err == nil {
		return number.String()
	}
	return ""
}

func jmRawTextList(raw json.RawMessage) []string {
	if len(raw) == 0 {
		return nil
	}
	var list []string
	if err := json.Unmarshal(raw, &list); err == nil {
		out := make([]string, 0, len(list))
		for _, item := range list {
			if trimmed := strings.TrimSpace(item); trimmed != "" {
				out = append(out, trimmed)
			}
		}
		return out
	}
	if text := jmRawText(raw); text != "" {
		return []string{text}
	}
	return nil
}

func jmRawInt(raw json.RawMessage) int {
	text := jmRawText(raw)
	if text == "" {
		return 0
	}
	value, err := strconv.Atoi(strings.SplitN(text, ".", 2)[0])
	if err != nil {
		return 0
	}
	return value
}

// ============================================================
// Provider 实现
// ============================================================

func (p *jmProvider) ID() string { return SourceJM }

func (p *jmProvider) Search(ctx context.Context, query string, page int) ([]Book, error) {
	keyword := strings.TrimSpace(query)
	if keyword == "" {
		return nil, nil
	}
	if page <= 0 {
		page = 1
	}
	// PID（本子编号）搜索：直接按 album id 取详情，不依赖 /search 的重定向。
	// 支持 "123456"、"JM123456"、"#123456" 或 album 链接。
	if pid := jmNormalizeID(keyword); pid != "" {
		if book, err := p.Detail(ctx, pid); err == nil && book != nil {
			return []Book{*book}, nil
		}
	}
	params := url.Values{}
	params.Set("main_tag", "0")
	params.Set("search_query", keyword)
	params.Set("page", strconv.Itoa(page))
	params.Set("o", "mr")
	params.Set("t", "a")

	raw, err := p.jmCall(ctx, "/search", params)
	if err != nil {
		return nil, err
	}
	var payload struct {
		RedirectAID json.RawMessage `json:"redirect_aid"`
		Content     []jmSearchItem  `json:"content"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, fmt.Errorf("jm: 搜索响应解析失败: %w", err)
	}
	// 直接搜车号时接口会返回重定向，改为直接取该本子详情。
	if aid := jmRawText(payload.RedirectAID); aid != "" && aid != "0" {
		if book, err := p.Detail(ctx, aid); err == nil && book != nil {
			books := []Book{*book}
			return books, nil
		}
	}
	books := make([]Book, 0, len(payload.Content))
	for _, item := range payload.Content {
		id := jmRawText(item.ID)
		title := strings.TrimSpace(item.Name)
		if id == "" || title == "" {
			continue
		}
		author := strings.Join(jmRawTextList(item.Author), ", ")
		if author == "" {
			author = jmRawText(item.Author)
		}
		book := Book{
			ID:          id,
			Title:       title,
			Author:      author,
			Description: strings.TrimSpace(item.Description),
			CoverURL:    jmCoverURL(id),
			Type:        "comic",
			SourceID:    SourceJM,
		}
		if c := strings.TrimSpace(item.Category.Title); c != "" {
			book.Categories = append(book.Categories, c)
		}
		if c := strings.TrimSpace(item.CategorySub.Title); c != "" {
			book.Categories = append(book.Categories, c)
		}
		books = append(books, book)
	}
	return books, nil
}

func (p *jmProvider) Detail(ctx context.Context, ref string) (*Book, error) {
	id := jmNormalizeID(ref)
	if id == "" {
		return nil, errors.New("jm: 本子编号无效")
	}
	album, err := p.fetchAlbum(ctx, id)
	if err != nil {
		return nil, err
	}
	author := strings.Join(jmRawTextList(album.Authors), ", ")
	if author == "" {
		author = strings.Join(jmRawTextList(album.Author), ", ")
	}
	if author == "" {
		author = jmRawText(album.Author)
	}
	episodes := len(album.Series)
	if episodes == 0 {
		episodes = 1
	}
	book := &Book{
		ID:           id,
		Title:        strings.TrimSpace(album.Name),
		Author:       author,
		Description:  strings.TrimSpace(album.Description),
		CoverURL:     jmCoverURL(id),
		Type:         "comic",
		SourceID:     SourceJM,
		Tags:         trimList(jmRawTextList(album.Tags)),
		PageCount:    jmRawInt(album.TotalPhotos),
		EpisodeCount: episodes,
	}
	if c := strings.TrimSpace(album.Category.Title); c != "" {
		book.Categories = append(book.Categories, c)
	}
	if c := strings.TrimSpace(album.CategorySub.Title); c != "" {
		book.Categories = append(book.Categories, c)
	}
	return book, nil
}

func (p *jmProvider) fetchAlbum(ctx context.Context, id string) (jmAlbum, error) {
	params := url.Values{}
	params.Set("id", id)
	raw, err := p.jmCall(ctx, "/album", params)
	if err != nil {
		return jmAlbum{}, err
	}
	var album jmAlbum
	if err := json.Unmarshal(raw, &album); err != nil {
		return jmAlbum{}, fmt.Errorf("jm: 详情响应解析失败: %w", err)
	}
	if strings.TrimSpace(album.Name) == "" {
		return jmAlbum{}, errors.New("jm: 详情缺少标题")
	}
	return album, nil
}

// Manifest 把本子的每一页展开成一项，和哔咔保持一致：
// 阅读器的 pageIndex 直接等于 Manifest 下标，前端无需特判。
func (p *jmProvider) Manifest(ctx context.Context, ref string) (*Manifest, error) {
	id := jmNormalizeID(ref)
	if id == "" {
		return nil, errors.New("jm: 本子编号无效")
	}
	album, err := p.fetchAlbum(ctx, id)
	if err != nil {
		return nil, err
	}

	type chapterRef struct {
		id    string
		title string
	}
	chapters := make([]chapterRef, 0, len(album.Series))
	for _, item := range album.Series {
		chapterID := jmRawText(item.ID)
		if chapterID == "" {
			continue
		}
		chapters = append(chapters, chapterRef{id: chapterID, title: strings.TrimSpace(item.Name)})
		if len(chapters) >= jmMaxChapters {
			break
		}
	}
	// 没有分话的本子，本子本身就是唯一一话。
	if len(chapters) == 0 {
		chapters = append(chapters, chapterRef{id: id, title: strings.TrimSpace(album.Name)})
	}

	pageLists := make([][]jmPhotoImage, len(chapters))
	sem := make(chan struct{}, jmChapterFetch)
	var wg sync.WaitGroup
	var errMu sync.Mutex
	var firstErr error
	for index := range chapters {
		wg.Add(1)
		go func(i int) {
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
			images, fetchErr := p.chapterImages(ctx, chapters[i].id)
			if fetchErr != nil {
				errMu.Lock()
				if firstErr == nil {
					firstErr = fmt.Errorf("第 %d 话页图清单拉取失败: %w", i+1, fetchErr)
				}
				errMu.Unlock()
				return
			}
			pageLists[i] = images
		}(index)
	}
	wg.Wait()
	if firstErr != nil {
		return nil, fmt.Errorf("jm: %w", firstErr)
	}

	items := make([]ManifestItem, 0, 64)
	total := 0
	for index, chapter := range chapters {
		images := pageLists[index]
		if len(images) == 0 {
			continue
		}
		title := chapter.title
		if title == "" {
			title = fmt.Sprintf("第 %d 话", index+1)
		}
		for _, photo := range images {
			name := strings.TrimSpace(photo.Name)
			if name == "" {
				continue
			}
			if total >= jmMaxPages {
				break
			}
			total++
			pageURL := jmPageURL(chapter.id, name)
			items = append(items, ManifestItem{
				Seq:       total,
				ID:        fmt.Sprintf("%s/%s", chapter.id, name),
				Title:     fmt.Sprintf("%s · 第 %d 页", title, total),
				Ref:       encodeJMPageRef(pageURL),
				Kind:      "page",
				MediaType: "image",
				Volume:    title,
			})
		}
	}
	if len(items) == 0 {
		return nil, errors.New("jm: 这本没有可读页")
	}
	return &Manifest{Items: items}, nil
}

func (p *jmProvider) chapterImages(ctx context.Context, chapterID string) ([]jmPhotoImage, error) {
	params := url.Values{}
	params.Set("id", chapterID)
	raw, err := p.jmCall(ctx, "/chapter", params)
	if err != nil {
		return nil, err
	}
	var chapter jmChapter
	if err := json.Unmarshal(raw, &chapter); err != nil {
		return nil, fmt.Errorf("jm: 章节响应解析失败: %w", err)
	}
	if len(chapter.Images) == 0 {
		return nil, errors.New("jm: 章节没有页图")
	}
	images := make([]jmPhotoImage, 0, len(chapter.Images))
	for _, image := range chapter.Images {
		if name := strings.TrimSpace(image.Name); name != "" {
			images = append(images, image)
		}
	}
	return images, nil
}

// Content 只解码 Manifest 里存好的图片地址，不发任何请求。
func (p *jmProvider) Content(ctx context.Context, bookRef, itemRef string) (*Content, error) {
	imageURL, err := decodeJMPageRef(itemRef)
	if err != nil {
		return nil, err
	}
	return &Content{Images: []string{imageURL}, MediaType: "image"}, nil
}

// ============================================================
// 图片
// ============================================================

// Image 代取一页图片并还原纵向分块混淆。
//
// 禁漫章节页图被按 scramble_id 切成若干横条并倒序拼接（见 jmDescramble），
// 直接给前端会看到错位的画面，因此这里解码 → 重排 → 重新编码为 JPEG。
// 封面（/media/albums/xxx.jpg）不参与混淆，原样返回。
func (p *jmProvider) Image(ctx context.Context, rawURL, referer string) ([]byte, string, error) {
	target, err := resolveJMImageTarget(rawURL)
	if err != nil {
		return nil, "", err
	}
	if target == "" {
		return nil, "", errors.New("jm: 图片地址为空")
	}
	if !p.ValidateImageHost(target) {
		return nil, "", errors.New("jm: 图片主机不在白名单内")
	}
	parsed, err := url.Parse(target)
	if err != nil {
		return nil, "", fmt.Errorf("jm: 图片地址无效: %w", err)
	}
	chapterID, fileName, isPage := jmParsePagePath(parsed.Path)

	headers := map[string]string{
		"User-Agent": jmUserAgent,
		"Referer":    jmReferer(),
	}
	data, mediaType, err := p.fetchImageBytes(ctx, target, headers)
	if err != nil {
		return nil, "", err
	}
	if !isPage || chapterID == "" || fileName == "" {
		return data, mediaType, nil
	}
	if !jmImageNeedsDescramble(data) {
		return data, mediaType, nil
	}
	scrambleID := p.scrambleID(ctx, chapterID)
	num := jmSegments(scrambleID, chapterID, fileName)
	if num <= 0 {
		return data, mediaType, nil
	}
	decoded, _, decodeErr := jmDecodeImage(data)
	if decodeErr != nil {
		// 下载场景不允许把错位/坏图写进本地文件：宁可让这一页失败重试。
		return nil, "", fmt.Errorf("jm: 页图解码失败: %w", decodeErr)
	}
	out, encodeErr := jmDescramble(decoded, num)
	if encodeErr != nil {
		return nil, "", fmt.Errorf("jm: 页图还原失败: %w", encodeErr)
	}
	var buffer bytes.Buffer
	if err := jpeg.Encode(&buffer, out, &jpeg.Options{Quality: 92}); err != nil {
		return nil, "", fmt.Errorf("jm: 页图重编码失败: %w", err)
	}
	return buffer.Bytes(), "image/jpeg", nil
}

// fetchImageBytes 取图床字节：按「最近成功图床 → 原地址 → 其它内置图床」分批并发尝试，
// 失败图床会短暂后置，避免像之前那样只试前 4 个域名、遇到坏线路每页白等 35s×3。
func (p *jmProvider) fetchImageBytes(ctx context.Context, target string, headers map[string]string) ([]byte, string, error) {
	candidates := jmImageCandidateURLs(target)
	if len(candidates) == 0 {
		return nil, "", errors.New("jm: 图片获取失败")
	}
	budget, cancelBudget := context.WithTimeout(ctx, jmImageTotalBudget)
	defer cancelBudget()

	type outcome struct {
		data      []byte
		mediaType string
		host      string
		err       error
	}
	var lastErr error
	tried := 0
	for start := 0; start < len(candidates); start += jmImageBatchSize {
		if budget.Err() != nil {
			break
		}
		end := start + jmImageBatchSize
		if end > len(candidates) {
			end = len(candidates)
		}
		batch := candidates[start:end]
		batchCtx, cancelBatch := context.WithTimeout(budget, jmImageAttemptTTL)
		ch := make(chan outcome, len(batch))
		for _, raw := range batch {
			host := ""
			if parsed, parseErr := url.Parse(raw); parseErr == nil {
				host = strings.ToLower(parsed.Hostname())
			}
			go func(rawURL, host string) {
				data, mediaType, err := FetchWithOptions(batchCtx, rawURL, headers["Referer"], jmImageMaxBytes, headers, RequestOptions{Timeout: jmImageAttemptTTL})
				if err == nil && len(data) == 0 {
					err = errors.New("jm: 图片为空")
				}
				ch <- outcome{data: data, mediaType: mediaType, host: host, err: err}
			}(raw, host)
		}
		for range batch {
			result := <-ch
			tried++
			if result.err == nil {
				jmRememberImageHost(result.host)
				cancelBatch()
				return result.data, result.mediaType, nil
			}
			jmMarkDeadImageHost(result.host)
			lastErr = result.err
		}
		cancelBatch()
	}
	if lastErr == nil {
		lastErr = budget.Err()
	}
	if lastErr == nil {
		lastErr = errors.New("jm: 图片获取失败")
	}
	return nil, "", fmt.Errorf("jm: 图片下载失败（已尝试 %d 个图床线路）: %w", tried, lastErr)
}

// jmImageCandidateURLs 生成按优先级排列的图床候选：最近成功的图床优先，其次是原地址，
// 最后是其它内置图床；近期失败过的图床放进兜底组，只有可用组全部失败才会尝试。
func jmImageCandidateURLs(target string) []string {
	parsed, err := url.Parse(strings.TrimSpace(target))
	if err != nil || parsed.Hostname() == "" {
		return []string{target}
	}
	suffix := parsed.EscapedPath()
	if parsed.RawQuery != "" {
		suffix += "?" + parsed.RawQuery
	}
	targetHost := strings.ToLower(parsed.Hostname())

	jmStateMu.Lock()
	goods := append([]string(nil), jmImageGoodOrder...)
	now := time.Now()
	dead := make(map[string]bool, len(jmImageDeadUntil))
	for host, until := range jmImageDeadUntil {
		if until.After(now) {
			dead[host] = true
		} else {
			delete(jmImageDeadUntil, host)
		}
	}
	jmStateMu.Unlock()

	type candidate struct {
		url  string
		host string
	}
	primary := make([]candidate, 0, len(jmImageGoodOrder)+len(jmImageDomains)+1)
	fallback := make([]candidate, 0, len(jmImageDomains)+1)
	seenPrimary := make(map[string]bool)
	seenFallback := make(map[string]bool)

	add := func(rawURL, host string, deadFallback bool) {
		host = strings.ToLower(strings.TrimSpace(host))
		if host == "" {
			return
		}
		if seenPrimary[host] {
			return
		}
		if dead[host] && !deadFallback {
			if !seenFallback[host] {
				seenFallback[host] = true
				fallback = append(fallback, candidate{url: rawURL, host: host})
			}
			return
		}
		seenPrimary[host] = true
		primary = append(primary, candidate{url: rawURL, host: host})
	}

	// 最近成功的图床优先（即使它不在内置列表，也可复用同一路径）。
	for _, host := range goods {
		add("https://"+host+suffix, host, false)
	}
	// 原始地址本身（保留 scheme/port/query）。
	if !seenPrimary[targetHost] && !dead[targetHost] {
		add(target, targetHost, false)
	} else if dead[targetHost] && !seenFallback[targetHost] {
		seenFallback[targetHost] = true
		fallback = append(fallback, candidate{url: target, host: targetHost})
	}
	// 内置/配置图床列表。
	for _, raw := range jmImageHosts() {
		base := normalizeJMHost(raw)
		parsedHost, parseErr := url.Parse(base)
		if parseErr != nil || parsedHost.Hostname() == "" {
			continue
		}
		host := strings.ToLower(parsedHost.Hostname())
		if seenPrimary[host] {
			continue
		}
		if !dead[host] {
			add(strings.TrimRight(base, "/")+suffix, host, false)
			continue
		}
		if !seenFallback[host] {
			seenFallback[host] = true
			fallback = append(fallback, candidate{url: strings.TrimRight(base, "/") + suffix, host: host})
		}
	}

	out := make([]string, 0, len(primary)+len(fallback))
	for _, c := range primary {
		out = append(out, c.url)
	}
	for _, c := range fallback {
		out = append(out, c.url)
	}
	if len(out) == 0 {
		out = append(out, target)
	}
	return out
}

// jmRememberImageHost 记录可用图床：后续页优先走它，并把对应主机加入白名单。
func jmRememberImageHost(rawHost string) {
	host := strings.ToLower(strings.TrimSpace(rawHost))
	if host == "" {
		return
	}
	if parsed, err := url.Parse(host); err == nil && parsed.Hostname() != "" {
		host = strings.ToLower(parsed.Hostname())
	}
	jmStateMu.Lock()
	defer jmStateMu.Unlock()
	jmSeenImage[host] = true
	delete(jmImageDeadUntil, host)
	next := make([]string, 0, len(jmImageGoodOrder)+1)
	next = append(next, host)
	for _, existing := range jmImageGoodOrder {
		if existing != host {
			next = append(next, existing)
		}
	}
	if len(next) > 8 {
		next = next[:8]
	}
	jmImageGoodOrder = next
}

// jmMarkDeadImageHost 把一个刚失败的图床短暂后置，避免后续页重复踩坑。
func jmMarkDeadImageHost(rawHost string) {
	host := strings.ToLower(strings.TrimSpace(rawHost))
	if host == "" {
		return
	}
	if parsed, err := url.Parse(host); err == nil && parsed.Hostname() != "" {
		host = strings.ToLower(parsed.Hostname())
	}
	jmStateMu.Lock()
	jmImageDeadUntil[host] = time.Now().Add(jmImageBadTTL)
	jmStateMu.Unlock()
}

// jmPreferredImageBase 返回当前优先使用的图床基址（最近成功 > /setting 返回 > 内置第一项）。
func jmPreferredImageBase() string {
	hosts := jmImageHosts()
	if config.GetJMImageOverride() == "" {
		jmStateMu.Lock()
		if len(jmImageGoodOrder) > 0 {
			good := jmImageGoodOrder[0]
			jmStateMu.Unlock()
			return "https://" + good
		}
		jmStateMu.Unlock()
	}
	if len(hosts) > 0 {
		return hosts[0]
	}
	return "https://cdn-msp.jmdanjonproxy.vip"
}

// ValidateImageHost 只放行禁漫图床路径，避免图片代理被当成开放代理。
func (p *jmProvider) ValidateImageHost(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Hostname() == "" {
		return false
	}
	path := parsed.Path
	if !strings.Contains(path, "/media/photos/") && !strings.Contains(path, "/media/albums/") {
		return false
	}
	host := strings.ToLower(parsed.Hostname())
	jmStateMu.Lock()
	seen := jmSeenImage[host]
	jmStateMu.Unlock()
	if seen {
		return true
	}
	// 仅放行内置/配置的图床域名，避免被拼出任意主机当作开放代理。
	for _, known := range jmImageHosts() {
		knownHost := strings.TrimPrefix(strings.TrimPrefix(strings.ToLower(known), "https://"), "http://")
		if knownHost == host {
			return true
		}
	}
	return false
}

func (p *jmProvider) rememberImageHost(rawURL string) {
	if parsed, err := url.Parse(rawURL); err == nil && parsed.Hostname() != "" {
		jmRememberImageHost(parsed.Hostname())
	}
}

// scrambleID 取章节的混淆阈值，按章节缓存。
func (p *jmProvider) scrambleID(ctx context.Context, chapterID string) int {
	jmStateMu.Lock()
	cached, ok := jmScrambleCache[chapterID]
	jmStateMu.Unlock()
	if ok && time.Since(cached.at) < jmScrambleTTL {
		return cached.value
	}
	params := url.Values{}
	params.Set("id", chapterID)
	params.Set("mode", "vertical")
	params.Set("page", "0")
	params.Set("app_img_shunt", "1")
	params.Set("express", "off")
	params.Set("v", strconv.FormatInt(time.Now().Unix(), 10))

	hosts := p.orderedHosts()
	if len(hosts) > 2 {
		hosts = hosts[:2]
	}
	value := 0
	ts := strconv.FormatInt(time.Now().Unix(), 10)
	cookie := p.ensureCookie(ctx)
	for _, host := range hosts {
		status, body, _, err := jmDo(ctx, host, "/chapter_view_template", params, ts, cookie)
		if err != nil || status >= 400 {
			continue
		}
		if match := jmScramblePattern.FindSubmatch(body); match != nil {
			if parsed, convErr := strconv.Atoi(string(match[1])); convErr == nil {
				value = parsed
			}
		}
		break
	}
	jmStateMu.Lock()
	if jmScrambleCache == nil {
		jmScrambleCache = map[string]jmScrambleEntry{}
	}
	jmScrambleCache[chapterID] = jmScrambleEntry{value: value, at: time.Now()}
	jmStateMu.Unlock()
	return value
}

var jmScramblePattern = regexp.MustCompile(`scramble_id["'\s:=]+(\d+)`)

type jmScrambleEntry struct {
	value int
	at    time.Time
}

var jmScrambleCache = map[string]jmScrambleEntry{}

// ============================================================
// 混淆还原
// ============================================================

// jmComputeSegments 复刻官方算法：段数由 (scramble_id, 章节 id, 文件名) 共同决定。
func jmSegments(scrambleID int, chapterID, fileName string) int {
	base := strings.TrimSuffix(fileName, jmFileSuffix(fileName))
	id, err := strconv.Atoi(strings.TrimSpace(chapterID))
	if err != nil {
		return 0
	}
	if scrambleID <= 0 || id < scrambleID {
		return 0
	}
	const (
		jmScramble268850 = 268850
		jmScramble421926 = 421926
	)
	if id < jmScramble268850 {
		return 10
	}
	width := 10
	if id >= jmScramble421926 {
		width = 8
	}
	digest := jmMD5(strconv.Itoa(id) + base)
	last := digest[len(digest)-1]
	return int(last)%width*2 + 2
}

func jmFileSuffix(name string) string {
	if dot := strings.LastIndex(name, "."); dot >= 0 {
		return name[dot:]
	}
	return ""
}

// jmDescramble 把纵向切成 num 段且整体倒序的图还原。
func jmDescramble(src image.Image, num int) (image.Image, error) {
	bounds := src.Bounds()
	width := bounds.Dx()
	height := bounds.Dy()
	if width <= 0 || height <= 0 {
		return nil, errors.New("图片尺寸异常")
	}
	if num <= 1 {
		return src, nil
	}
	dst := image.NewRGBA(image.Rect(0, 0, width, height))
	over := height % num
	base := height / num
	for i := 0; i < num; i++ {
		move := base
		ySrc := height - base*(i+1) - over
		yDst := base * i
		if i == 0 {
			move += over
		} else {
			yDst += over
		}
		if move <= 0 {
			continue
		}
		if ySrc < 0 {
			move += ySrc
			ySrc = 0
		}
		if ySrc+move > height {
			move = height - ySrc
		}
		if yDst+move > height {
			move = height - yDst
		}
		if move <= 0 {
			continue
		}
		for y := 0; y < move; y++ {
			copyRow(dst, yDst+y, src, bounds.Min.X, bounds.Min.Y+ySrc+y, width)
		}
	}
	return dst, nil
}

// copyRow 把 src 从 (srcX, srcY) 开始的一行像素复制到 dst 的 (0, dstY)。
func copyRow(dst *image.RGBA, dstY int, src image.Image, srcX, srcY, width int) {
	offset := dst.PixOffset(0, dstY)
	for x := 0; x < width; x++ {
		r, g, b, a := src.At(srcX+x, srcY).RGBA()
		dst.Pix[offset+0] = uint8(r >> 8)
		dst.Pix[offset+1] = uint8(g >> 8)
		dst.Pix[offset+2] = uint8(b >> 8)
		dst.Pix[offset+3] = uint8(a >> 8)
		offset += 4
	}
}

// jmDecodeImage 支持 jpeg / png / gif / webp（禁漫页图常见 webp）。
func jmDecodeImage(data []byte) (image.Image, string, error) {
	if img, err := jpeg.Decode(bytes.NewReader(data)); err == nil {
		return img, "jpeg", nil
	}
	if img, err := webp.Decode(bytes.NewReader(data)); err == nil {
		return img, "webp", nil
	}
	img, format, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, "", err
	}
	return img, format, nil
}

// jmImageNeedsDescramble 只有 webp/jpeg/png 这类位图需要处理，gif 动图直接放过。
func jmImageNeedsDescramble(data []byte) bool {
	if len(data) < 12 {
		return false
	}
	if string(data[:3]) == "GIF" {
		return false
	}
	return true
}

// ============================================================
// 路径与引用
// ============================================================

const jmRefPrefix = "jm:"

// resolveJMImageTarget 同时兼容 Manifest 的不透明页引用（jm:<base64(url)>）
// 与封面/调试直接传入的原始 URL；下载器传的是 ManifestItem.Ref。
func resolveJMImageTarget(raw string) (string, error) {
	target := strings.TrimSpace(raw)
	if strings.HasPrefix(target, jmRefPrefix) {
		decoded, err := decodeJMPageRef(target)
		if err != nil {
			return "", err
		}
		return strings.TrimSpace(decoded), nil
	}
	return target, nil
}

func encodeJMPageRef(imageURL string) string {
	return jmRefPrefix + base64.RawURLEncoding.EncodeToString([]byte(imageURL))
}

func decodeJMPageRef(ref string) (string, error) {
	encoded := strings.TrimPrefix(strings.TrimSpace(ref), jmRefPrefix)
	if encoded == "" {
		return "", errors.New("jm: 页引用为空")
	}
	raw, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return "", fmt.Errorf("jm: 页引用解码失败: %w", err)
	}
	text := strings.TrimSpace(string(raw))
	if text == "" {
		return "", errors.New("jm: 页引用为空")
	}
	return text, nil
}

// jmParsePagePath 从 /media/photos/{chapterID}/{name} 里取出章节与文件名。
func jmParsePagePath(path string) (chapterID, fileName string, ok bool) {
	segments := strings.Split(strings.Trim(path, "/"), "/")
	for i := 0; i+2 < len(segments)+1 && i < len(segments); i++ {
		if segments[i] != "photos" {
			continue
		}
		if i+2 >= len(segments) {
			return "", "", false
		}
		return segments[i+1], segments[i+2], true
	}
	return "", "", false
}

func jmPageURL(chapterID, fileName string) string {
	base := jmPreferredImageBase()
	base = strings.TrimRight(base, "/")
	base = strings.TrimPrefix(strings.TrimPrefix(base, "http://"), "https://")
	return "https://" + base + "/media/photos/" + chapterID + "/" + fileName
}

func jmCoverURL(albumID string) string {
	id := jmNormalizeID(albumID)
	if id == "" {
		return ""
	}
	base := jmPreferredImageBase()
	base = strings.TrimRight(base, "/")
	base = strings.TrimPrefix(strings.TrimPrefix(base, "http://"), "https://")
	return "https://" + base + "/media/albums/" + id + ".jpg"
}

// jmNormalizeID 把 "123"、"JM123"、"https://18comic.vip/album/123/" 统一成纯数字。
func jmNormalizeID(text string) string {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return ""
	}
	candidate := strings.TrimLeft(trimmed, "#＃")
	if jmDigits(candidate) {
		return candidate
	}
	lower := strings.ToLower(candidate)
	if strings.HasPrefix(lower, "jm") {
		rest := strings.TrimLeft(strings.TrimSpace(candidate[2:]), "-_:# ")
		if jmDigits(rest) {
			return rest
		}
	}
	if match := jmIDPattern.FindStringSubmatch(trimmed); match != nil {
		return match[1]
	}
	if parsed, err := url.Parse(trimmed); err == nil {
		if id := parsed.Query().Get("id"); jmDigits(id) {
			return id
		}
	}
	return ""
}

var jmIDPattern = regexp.MustCompile(`(?i)(?:album|photo)/(\d+)`)

func jmDigits(text string) bool {
	if text == "" {
		return false
	}
	for _, r := range text {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}
