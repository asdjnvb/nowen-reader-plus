package service

import (
	"context"
	"crypto/aes"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// ============================================================
// 禁漫（JM / 18comic）元数据源
// ============================================================
//
// 禁漫网页端有 Cloudflare 反爬且限制 IP 地区，移动端 API 对 IP 友好得多，
// 因此这里走移动端（APP）接口：
//
//  1. 请求头带 token = md5(ts + APP_TOKEN_SECRET)、tokenparam = "ts,APP版本"；
//  2. 响应体是 {"code":200,"data":"<base64>"}，data 需 base64 解码后用
//     AES-256-ECB 解密，密钥为 md5(ts + APP_DATA_SECRET) 的 32 位十六进制字符串；
//  3. 接口要求携带 cookie，cookie 从 /setting 响应里取（内容不校验，但不能不带）；
//  4. 域名变动频繁，因此内置多域名轮询 + 域名服务器兜底更新；
//  5. 封面图（/media/albums/{id}.jpg）本身不混淆，直接取回即可。
//
// 游客即可搜索与取图，不需要账号。

const (
	jmTokenSecret  = "185Hcomic3PAPP7R"
	jmDataSecret   = "185Hcomic3PAPP7R"
	jmDomainSecret = "diosfjckwpqpdfjkvnqQjsik"
	jmAppVersion   = "2.1.14"
	jmUserAgent    = "Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/91.0.4472.114 Safari/537.36"

	// JMImageProxyPath 是封面图片代理路径。禁漫图床常变动且校验来源，
	// 统一由后端代取，前端不直连。
	JMImageProxyPath = "/api/metadata/jm/image"

	jmTimeout       = 35 * time.Second // 禁漫搜索接口本身偏慢，超时给宽一些
	jmDialTimeout   = 12 * time.Second // 建连+TLS 握手上限：不可达域名要快速失败
	jmImageSize     = 12 << 20         // 12MB 上限，防止异常响应撑爆内存
	jmCookieTTL     = 6 * time.Hour
	jmDeadTTL       = 5 * time.Minute // 失败域名短期屏蔽，避免每次搜索都重试一遍
	jmEnrichLimit   = 6               // 只给前几条补详情，避免一次搜索打太多请求
	jmConcurrency   = 2               // 详情补全并发压低：并发握手多了反而容易超时
	jmEnrichTimeout = 15 * time.Second
	jmEnrichHosts   = 2 // 详情补全最多试几个域名
	jmSettingHosts  = 2 // 取 cookie 时最多尝试几个域名
	jmProbeBatch    = 4 // 每批并发探测几个域名：既压低最坏耗时，也不过度打扰对方
)

// 内置 API 域名（顺序即优先级，失败自动换下一个）。
// 禁漫换域名很勤，这里把历次版本里的域名都留着当后备；
// 全部失效时还会尝试从域名服务器拉最新列表。
var jmDefaultAPIDomains = []string{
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
var jmDefaultImageDomains = []string{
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

// 域名服务器：内置域名全部失效时，从这里拉取最新 API 域名。
var jmDomainServers = []string{
	"https://rup4a04-c01.tos-ap-southeast-1.bytepluses.com/newsvr-2025.txt",
	"https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/newsvr-2025.txt",
	"https://rup4a04-c03.tos-cn-beijing.bytepluses.com.cn/newsvr-2025.txt",
}

type jmMetadataProvider struct{}

func (jmMetadataProvider) ID() string          { return "jm" }
func (jmMetadataProvider) DisplayName() string { return "禁漫（JM）" }
func (jmMetadataProvider) ContentType() string { return "comic" }
func (jmMetadataProvider) Adult() bool         { return true }

// Enabled 只需要成人源开关：禁漫游客就能搜索与取图，不需要账号。
func (jmMetadataProvider) Enabled() bool { return config.IsAdultSourcesEnabled() }

func (jmMetadataProvider) Search(query, lang string) []ComicMetadata {
	return SearchJM(query, lang)
}

// ============================================================
// 运行期状态（域名、版本、cookie）
// ============================================================

var (
	jmStateMu        sync.Mutex
	jmAPIDomains     []string
	jmImageDomains   []string
	jmVersion        = jmAppVersion
	jmCookie         string
	jmCookieAt       time.Time
	jmDomainRefresh  bool
	jmCurrentAPIHost string
	jmDeadDomains    = map[string]time.Time{}
)

// jmAPIHosts 返回按优先级排列的 API 基址（含协议）。
func jmAPIHosts() []string {
	if override := config.GetJMAPIOverride(); override != "" {
		return []string{override}
	}
	jmStateMu.Lock()
	domains := append([]string{}, jmAPIDomains...)
	dead := make(map[string]time.Time, len(jmDeadDomains))
	for host, at := range jmDeadDomains {
		dead[host] = at
	}
	jmStateMu.Unlock()

	if len(domains) == 0 {
		domains = jmDefaultAPIDomains
	}

	// 最近失败过的域名先跳过；全部被屏蔽时返回空列表，让上层快速失败。
	now := time.Now()
	hosts := make([]string, 0, len(domains))
	for _, domain := range domains {
		host := jmNormalizeHost(domain)
		if at, ok := dead[host]; ok && now.Sub(at) < jmDeadTTL {
			continue
		}
		hosts = append(hosts, host)
	}
	return hosts
}

// jmMarkDead 记录一个失败域名，jmDeadTTL 内不再尝试。
func jmMarkDead(host string) {
	jmStateMu.Lock()
	jmDeadDomains[host] = time.Now()
	jmStateMu.Unlock()
}

// jmMarkAlive 记录一个可用域名，并把它提到列表最前。
func jmMarkAlive(host string) {
	jmStateMu.Lock()
	jmCurrentAPIHost = host
	delete(jmDeadDomains, host)
	jmAPIDomains = jmPrependDomain(jmAPIDomains, host)
	jmStateMu.Unlock()
}

// jmNormalizeHost 补全协议；已带协议的地址原样保留（自定义地址可能是 http）。
func jmNormalizeHost(domain string) string {
	trimmed := strings.TrimRight(strings.TrimSpace(domain), "/")
	if strings.HasPrefix(trimmed, "http://") || strings.HasPrefix(trimmed, "https://") {
		return trimmed
	}
	return "https://" + trimmed
}

// jmImageHosts 返回按优先级排列的图床基址（含协议）。
func jmImageHosts() []string {
	if override := config.GetJMImageOverride(); override != "" {
		return []string{override}
	}
	jmStateMu.Lock()
	domains := append([]string{}, jmImageDomains...)
	jmStateMu.Unlock()
	if len(domains) == 0 {
		domains = jmDefaultImageDomains
	}
	hosts := make([]string, 0, len(domains))
	for _, domain := range domains {
		hosts = append(hosts, jmNormalizeHost(domain))
	}
	return hosts
}

// jmReferer 取当前 API 域名作为图片 Referer（APP 端就是这么发的）。
func jmReferer() string {
	jmStateMu.Lock()
	host := jmCurrentAPIHost
	jmStateMu.Unlock()
	if host == "" {
		host = jmNormalizeHost(jmDefaultAPIDomains[0])
		if hosts := jmAPIHosts(); len(hosts) > 0 {
			host = hosts[0]
		}
	}
	return host + "/"
}

// ============================================================
// 加解密
// ============================================================

func jmMD5(text string) string {
	sum := md5.Sum([]byte(text))
	return hex.EncodeToString(sum[:])
}

// jmTokenAndParam 生成请求头里的 token 与 tokenparam。
func jmTokenAndParam(ts, secret string) (token, tokenparam string) {
	return jmMD5(ts + secret), ts + "," + jmAppVersionValue()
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
// 密钥是 md5(ts + secret) 的十六进制字符串本身（32 字节），不是其摘要字节。
func jmDecrypt(ts, encoded, secret string) ([]byte, error) {
	trimmed := strings.TrimSpace(encoded)
	if trimmed == "" {
		return nil, errors.New("jm: 响应数据为空")
	}
	raw, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil {
		// 个别节点会返回无 padding 的 base64。
		raw, err = base64.RawStdEncoding.DecodeString(trimmed)
		if err != nil {
			return nil, fmt.Errorf("jm: base64 解码失败: %w", err)
		}
	}

	block, err := aes.NewCipher([]byte(jmMD5(ts + secret)))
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

// ============================================================
// 请求
// ============================================================

// jmTransport 限制建连与 TLS 握手时间：域名不可达时要快速失败，
// 否则一次搜索会把所有域名的超时都等满。
// 代理沿用站点刮削代理配置（未配置时回退环境变量，行为与之前一致）。
func jmTransport() *http.Transport {
	return &http.Transport{
		Proxy: metadataProxyFunc(),
		DialContext: (&net.Dialer{
			Timeout:   jmDialTimeout,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		TLSHandshakeTimeout:   jmDialTimeout,
		ResponseHeaderTimeout: jmTimeout,
	}
}

// jmDo 发一次请求，返回状态码、响应体与响应 cookie（不做业务判断）。
func jmDo(ctx context.Context, host, path string, params url.Values, ts, cookie string) (int, []byte, []*http.Cookie, error) {
	target := strings.TrimRight(host, "/") + path
	if len(params) > 0 {
		target += "?" + params.Encode()
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return 0, nil, nil, err
	}
	token, tokenparam := jmTokenAndParam(ts, jmTokenSecret)
	req.Header.Set("User-Agent", jmUserAgent)
	req.Header.Set("token", token)
	req.Header.Set("tokenparam", tokenparam)
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	client := &http.Client{Timeout: jmTimeout, Transport: jmTransport()}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, nil, err
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return resp.StatusCode, nil, resp.Cookies(), err
	}
	return resp.StatusCode, data, resp.Cookies(), nil
}

// jmEnvelope 是禁漫接口的统一外层结构。
type jmEnvelope struct {
	Code int             `json:"code"`
	Msg  string          `json:"msg"`
	Data json.RawMessage `json:"data"`
}

// jmRequest 带多域名回退的接口调用，返回解密后的 data（JSON 原文）。
func jmRequest(path string, params url.Values) ([]byte, error) {
	for round := 0; round < 2; round++ {
		hosts := jmAPIHosts()
		if len(hosts) == 0 {
			// 所有域名都在屏蔽期内：只有还没拉过最新域名时才再试一次。
			if round == 0 && jmShouldRefreshDomains() && len(jmRefreshDomains()) > 0 {
				continue
			}
			return nil, errors.New("jm: 所有 API 域名暂不可用（已短期屏蔽，可稍后重试或在设置里指定地址）")
		}

		raw, err := jmCallHosts(hosts, path, params, jmEnsureCookies())
		if err == nil {
			return raw, nil
		}
		if round == 0 && jmShouldRefreshDomains() && len(jmRefreshDomains()) > 0 {
			continue
		}
		return nil, err
	}
	return nil, errors.New("jm: 请求失败")
}

// jmShouldRefreshDomains 判断是否值得去域名服务器拉新域名：
// 自定义了 API 地址时不拉（用户明确指定），本轮已拉过也不重复拉。
func jmShouldRefreshDomains() bool {
	if config.GetJMAPIOverride() != "" {
		return false
	}
	jmStateMu.Lock()
	refreshed := jmDomainRefresh
	jmStateMu.Unlock()
	return !refreshed
}

// jmPreferredHost 返回最近成功过的域名（若它仍在候选列表里）。
func jmPreferredHost(hosts []string) string {
	jmStateMu.Lock()
	current := jmCurrentAPIHost
	jmStateMu.Unlock()
	if current == "" {
		return ""
	}
	for _, host := range hosts {
		if host == current {
			return host
		}
	}
	return ""
}

// jmTryHost 在单个域名上完成一次完整调用（请求 + 解密），失败只返回错误。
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
		// cookie 失效时接口会跳转到「禁漫娘」页面，此时响应不是 JSON。
		jmDropCookies()
		return nil, fmt.Errorf("jm: 响应解析失败: %w", err)
	}
	if envelope.Code != 200 {
		return nil, fmt.Errorf("jm: 接口返回 code=%d %s", envelope.Code, envelope.Msg)
	}
	return jmDecodeData(ts, envelope.Data)
}

// jmCallHosts 分批并发尝试域名，首个成功立即返回。
// 串行回退在域名全部不可达时要等满所有超时，分批并发能把最坏耗时压到几倍批次内。
func jmCallHosts(hosts []string, path string, params url.Values, cookie string) ([]byte, error) {
	ts := strconv.FormatInt(time.Now().Unix(), 10)

	var lastErr error

	// 已经验证过可达的域名先单独试一次：命中时只需一个请求，
	// 既快又不给禁漫服务器添乱。
	if preferred := jmPreferredHost(hosts); preferred != "" {
		data, err := jmTryHost(context.Background(), preferred, path, params, ts, cookie)
		if err == nil {
			jmMarkAlive(preferred)
			log.Printf("[metadata] JM 请求成功：%s%s", preferred, path)
			return data, nil
		}
		jmMarkDead(preferred)
		lastErr = err
		log.Printf("[metadata] JM 域名不可用：%s%s（%v）", preferred, path, err)

		rest := make([]string, 0, len(hosts))
		for _, host := range hosts {
			if host != preferred {
				rest = append(rest, host)
			}
		}
		hosts = rest
	}
	for start := 0; start < len(hosts); start += jmProbeBatch {
		end := start + jmProbeBatch
		if end > len(hosts) {
			end = len(hosts)
		}
		batch := hosts[start:end]

		ctx, cancel := context.WithCancel(context.Background())
		type outcome struct {
			data []byte
			err  error
			host string
		}
		ch := make(chan outcome, len(batch))
		for _, host := range batch {
			go func(h string) {
				data, err := jmTryHost(ctx, h, path, params, ts, cookie)
				ch <- outcome{data: data, err: err, host: h}
			}(host)
		}

		for range batch {
			result := <-ch
			if result.err == nil {
				cancel()
				jmMarkAlive(result.host)
				log.Printf("[metadata] JM 请求成功：%s%s", result.host, path)
				return result.data, nil
			}
			jmMarkDead(result.host)
			lastErr = result.err
			log.Printf("[metadata] JM 域名不可用：%s%s（%v）", result.host, path, result.err)
		}
		cancel()
	}
	if lastErr == nil {
		lastErr = errors.New("jm: 请求失败")
	}
	return nil, lastErr
}

// jmDecodeData 解密 data 字段；个别接口返回的是明文对象，此时原样返回。
func jmDecodeData(ts string, data json.RawMessage) ([]byte, error) {
	if len(data) == 0 {
		return nil, errors.New("jm: 响应缺少 data")
	}
	var encoded string
	if err := json.Unmarshal(data, &encoded); err == nil {
		return jmDecrypt(ts, encoded, jmDataSecret)
	}
	return data, nil
}

// ============================================================
// cookie 与域名更新
// ============================================================

// jmEnsureCookies 返回可用 cookie；首次或过期时调用 /setting 获取。
// 获取失败不阻断：部分节点不带 cookie 也能正常返回数据。
func jmEnsureCookies() string {
	jmStateMu.Lock()
	cached := jmCookie
	fresh := time.Since(jmCookieAt) < jmCookieTTL
	jmStateMu.Unlock()
	if cached != "" && fresh {
		return cached
	}
	jmFetchSetting()
	jmStateMu.Lock()
	defer jmStateMu.Unlock()
	return jmCookie
}

func jmDropCookies() {
	jmStateMu.Lock()
	jmCookie = ""
	jmCookieAt = time.Time{}
	jmStateMu.Unlock()
}

// jmFetchSetting 请求 /setting：取 cookie、图床域名与 APP 版本号。
// 最多并发试 jmSettingHosts 个域名，首个成功即用。
func jmFetchSetting() {
	hosts := jmAPIHosts()
	if len(hosts) > jmSettingHosts {
		hosts = hosts[:jmSettingHosts]
	}
	if len(hosts) == 0 {
		return
	}
	ts := strconv.FormatInt(time.Now().Unix(), 10)

	type settingOutcome struct {
		host    string
		cookies []*http.Cookie
		data    []byte
		err     error
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	ch := make(chan settingOutcome, len(hosts))
	for _, host := range hosts {
		go func(h string) {
			status, body, cookies, err := jmDo(ctx, h, "/setting", nil, ts, "")
			if err != nil {
				ch <- settingOutcome{host: h, err: err}
				return
			}
			if status >= 400 {
				ch <- settingOutcome{host: h, err: fmt.Errorf("jm: setting HTTP %d", status)}
				return
			}
			var envelope jmEnvelope
			if err := json.Unmarshal(body, &envelope); err != nil || envelope.Code != 200 {
				ch <- settingOutcome{host: h, err: errors.New("jm: setting 响应异常")}
				return
			}
			decoded, err := jmDecodeData(ts, envelope.Data)
			ch <- settingOutcome{host: h, cookies: cookies, data: decoded, err: err}
		}(host)
	}

	for range hosts {
		result := <-ch
		if result.err != nil {
			jmMarkDead(result.host)
			log.Printf("[metadata] JM setting 失败：%s（%v）", result.host, result.err)
			continue
		}

		var setting struct {
			ImgHost string `json:"img_host"`
			JM3Ver  string `json:"jm3_version"`
		}
		_ = json.Unmarshal(result.data, &setting)

		cookie := jmCookieHeader(result.cookies)
		jmStateMu.Lock()
		if cookie != "" {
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
		jmMarkAlive(result.host)
		log.Printf("[metadata] JM setting 成功：%s（cookie=%t，img_host=%s）", result.host, cookie != "", setting.ImgHost)
		return
	}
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
	domain = strings.Trim(strings.TrimSpace(domain), "/")
	domain = strings.TrimPrefix(strings.TrimPrefix(domain, "https://"), "http://")
	if domain == "" {
		return list
	}
	out := []string{domain}
	for _, item := range list {
		if item != domain {
			out = append(out, item)
		}
	}
	return out
}

// jmRefreshDomains 从域名服务器拉取最新 API 域名并替换内置列表。
// 三个域名服务器并发尝试，首个成功即用。
func jmRefreshDomains() []string {
	jmStateMu.Lock()
	jmDomainRefresh = true
	jmStateMu.Unlock()

	type domainOutcome struct {
		servers []string
		err     error
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	ch := make(chan domainOutcome, len(jmDomainServers))
	for _, server := range jmDomainServers {
		go func(target string) {
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
			if err != nil {
				ch <- domainOutcome{err: err}
				return
			}
			client := &http.Client{Timeout: jmTimeout, Transport: jmTransport()}
			resp, err := client.Do(req)
			if err != nil {
				ch <- domainOutcome{err: err}
				return
			}
			body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
			resp.Body.Close()
			if err != nil || resp.StatusCode >= 400 {
				ch <- domainOutcome{err: errors.New("jm: 域名服务器响应异常")}
				return
			}
			// 响应开头可能带 BOM 或非 ASCII 噪声，先剥掉。
			text := string(body)
			for len(text) > 0 && text[0] > 127 {
				text = text[1:]
			}
			decoded, err := jmDecrypt("", text, jmDomainSecret)
			if err != nil {
				ch <- domainOutcome{err: err}
				return
			}
			var payload struct {
				Server []string `json:"Server"`
			}
			if err := json.Unmarshal(decoded, &payload); err != nil || len(payload.Server) == 0 {
				ch <- domainOutcome{err: errors.New("jm: 域名列表为空")}
				return
			}
			ch <- domainOutcome{servers: payload.Server}
		}(server)
	}

	for range jmDomainServers {
		result := <-ch
		if result.err != nil {
			continue
		}
		jmStateMu.Lock()
		jmAPIDomains = result.servers
		jmStateMu.Unlock()
		return result.servers
	}
	return nil
}

// ResetJMState 清空运行期缓存（域名、cookie、版本），供测试与排障使用。
func ResetJMState() {
	jmStateMu.Lock()
	jmAPIDomains = nil
	jmImageDomains = nil
	jmVersion = jmAppVersion
	jmCookie = ""
	jmCookieAt = time.Time{}
	jmDomainRefresh = false
	jmCurrentAPIHost = ""
	jmDeadDomains = map[string]time.Time{}
	jmStateMu.Unlock()
}

// ============================================================
// 搜索
// ============================================================

// jmText 把可能是字符串也可能是数字的 JSON 值统一成字符串。
func jmText(raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	var text string
	if err := json.Unmarshal(raw, &text); err == nil {
		return strings.TrimSpace(text)
	}
	var number json.Number
	if err := json.Unmarshal(raw, &number); err == nil {
		return number.String()
	}
	return ""
}

// jmTextList 把可能是数组也可能是空格/逗号分隔字符串的 JSON 值统一成列表。
func jmTextList(raw json.RawMessage) []string {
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
	if text := jmText(raw); text != "" {
		return strings.FieldsFunc(text, func(r rune) bool {
			return r == ' ' || r == ',' || r == '，' || r == '、'
		})
	}
	return nil
}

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

type jmAlbum struct {
	ID          json.RawMessage `json:"id"`
	Name        string          `json:"name"`
	Author      json.RawMessage `json:"author"`
	Description string          `json:"description"`
	Tags        json.RawMessage `json:"tags"`
	Works       json.RawMessage `json:"works"`
	Actors      json.RawMessage `json:"actors"`
	SeriesID    json.RawMessage `json:"series_id"`
}

// SearchJM 搜索禁漫并转换为统一的元数据结构。
func SearchJM(query, lang string) []ComicMetadata {
	keyword := strings.TrimSpace(query)
	if keyword == "" {
		return nil
	}

	params := url.Values{}
	params.Set("main_tag", "0")
	params.Set("search_query", keyword)
	params.Set("page", "1")
	params.Set("o", "mr") // 最新
	params.Set("t", "a")  // 全部时间

	raw, err := jmRequest("/search", params)
	if err != nil {
		log.Printf("[metadata] JM search failed: %v", err)
		return nil
	}

	var payload struct {
		// total 在不同版本里可能是数字也可能是字符串，这里不解析。
		RedirectAID json.RawMessage `json:"redirect_aid"`
		Content     []jmSearchItem  `json:"content"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		log.Printf("[metadata] JM decode failed: %v", err)
		return nil
	}

	// 直接搜车号时接口会返回重定向，改为直接取该本子详情。
	if aid := jmText(payload.RedirectAID); aid != "" && aid != "0" {
		if meta, ok := jmAlbumMetadata(aid); ok {
			return []ComicMetadata{meta}
		}
	}

	results := make([]ComicMetadata, 0, len(payload.Content))
	for _, item := range payload.Content {
		id := jmText(item.ID)
		title := strings.TrimSpace(item.Name)
		if id == "" || title == "" {
			continue
		}
		genres := make([]string, 0, 4)
		for _, name := range []string{item.Category.Title, item.CategorySub.Title} {
			if trimmed := strings.TrimSpace(name); trimmed != "" && !jmContains(genres, trimmed) {
				genres = append(genres, trimmed)
			}
		}
		results = append(results, ComicMetadata{
			Title:       title,
			Author:      jmText(item.Author),
			Description: strings.TrimSpace(item.Description),
			Genre:       strings.Join(genres, ", "),
			CoverURL:    JMCoverProxyURL(id),
			SourceURL:   jmAlbumPageURL(id),
			Source:      "jm",
			NSFW:        true,
		})
	}

	jmEnrichDetails(results)
	return results
}

func jmContains(list []string, target string) bool {
	for _, item := range list {
		if item == target {
			return true
		}
	}
	return false
}

// jmEnrichDetails 给前几条结果补详情（标签、作者、简介），并发受限。
func jmEnrichDetails(results []ComicMetadata) {
	limit := jmEnrichLimit
	if len(results) < limit {
		limit = len(results)
	}
	if limit == 0 {
		return
	}

	sem := make(chan struct{}, jmConcurrency)
	var wg sync.WaitGroup
	for index := 0; index < limit; index++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()

			id := jmParseID(results[i].SourceURL)
			if id == "" {
				return
			}
			album, ok := jmFetchAlbum(id)
			if !ok {
				return
			}
			if author := strings.Join(jmTextList(album.Author), ", "); author != "" {
				results[i].Author = author
			}
			if description := strings.TrimSpace(album.Description); description != "" {
				results[i].Description = description
			}
			if genre := jmAlbumGenre(album); genre != "" {
				results[i].Genre = genre
			}
		}(index)
	}
	wg.Wait()
	log.Printf("[metadata] JM 详情补全完成：%d/%d", jmEnrichedCount(results[:limit]), limit)
}

// jmEnrichedCount 统计前几条里成功补上标签的结果数（标签多于一个即视为补全成功）。
func jmEnrichedCount(results []ComicMetadata) int {
	count := 0
	for _, item := range results {
		if strings.Contains(item.Genre, ",") {
			count++
		}
	}
	return count
}

// jmAlbumGenre 汇总分类与标签，作为写回时的标签来源。
func jmAlbumGenre(album jmAlbum) string {
	genres := make([]string, 0, 8)
	for _, tag := range jmTextList(album.Tags) {
		if !jmContains(genres, tag) {
			genres = append(genres, tag)
		}
	}
	return strings.Join(genres, ", ")
}

// jmFetchAlbum 拉取本子详情。详情只是锦上添花（补标签与简介），
// 因此这里刻意轻量：最多试两个域名、失败不屏蔽域名——
// 偶发的握手超时不应把好域名误判成不可用。
func jmFetchAlbum(id string) (jmAlbum, bool) {
	params := url.Values{}
	params.Set("id", id)

	hosts := jmAPIHosts()
	if len(hosts) > jmEnrichHosts {
		hosts = hosts[:jmEnrichHosts]
	}
	if len(hosts) == 0 {
		return jmAlbum{}, false
	}

	cookie := jmEnsureCookies()
	ts := strconv.FormatInt(time.Now().Unix(), 10)
	for _, host := range hosts {
		ctx, cancel := context.WithTimeout(context.Background(), jmEnrichTimeout)
		raw, err := jmTryHost(ctx, host, "/album", params, ts, cookie)
		cancel()
		if err != nil {
			continue
		}
		var album jmAlbum
		if err := json.Unmarshal(raw, &album); err != nil {
			continue
		}
		if strings.TrimSpace(album.Name) == "" {
			continue
		}
		return album, true
	}
	return jmAlbum{}, false
}

// jmAlbumMetadata 直接用详情构造一条元数据（车号重定向场景）。
func jmAlbumMetadata(id string) (ComicMetadata, bool) {
	album, ok := jmFetchAlbum(id)
	if !ok {
		return ComicMetadata{}, false
	}
	return ComicMetadata{
		Title:       strings.TrimSpace(album.Name),
		Author:      strings.Join(jmTextList(album.Author), ", "),
		Description: strings.TrimSpace(album.Description),
		Genre:       jmAlbumGenre(album),
		CoverURL:    JMCoverProxyURL(id),
		SourceURL:   jmAlbumPageURL(id),
		Source:      "jm",
		NSFW:        true,
	}, true
}

// ============================================================
// ID 与链接
// ============================================================

var jmIDPattern = regexp.MustCompile(`(?i)(?:album|photo)/(\d+)`)

// jmParseID 把车号文本规范成纯数字 ID：
// "123"、"JM123"、"https://18comic.vip/album/123/" 都能解析。
func jmParseID(text string) string {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return ""
	}
	if isDigits(trimmed) {
		return trimmed
	}
	if len(trimmed) >= 2 && strings.EqualFold(trimmed[:2], "jm") && isDigits(trimmed[2:]) {
		return trimmed[2:]
	}
	if match := jmIDPattern.FindStringSubmatch(trimmed); match != nil {
		return match[1]
	}
	if parsed, err := url.Parse(trimmed); err == nil {
		if id := parsed.Query().Get("id"); isDigits(id) {
			return id
		}
	}
	return ""
}

func isDigits(text string) bool {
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

func jmAlbumPageURL(id string) string {
	return "https://18comic.vip/album/" + id + "/"
}

// JMCoverProxyURL 生成前端可直接使用的封面代理地址。
func JMCoverProxyURL(albumID string) string {
	id := jmParseID(albumID)
	if id == "" {
		return ""
	}
	query := url.Values{}
	query.Set("id", id)
	return JMImageProxyPath + "?" + query.Encode()
}

// ============================================================
// 图片
// ============================================================

// JMDirectImageURL 拼图床直链：https://{图床}/media/albums/{id}.jpg
func JMDirectImageURL(host, albumID string) string {
	id := jmParseID(albumID)
	host = strings.TrimRight(strings.TrimSpace(host), "/")
	if id == "" || host == "" {
		return ""
	}
	return host + "/media/albums/" + id + ".jpg"
}

// JMFetchImage 由后端代取封面字节，返回内容类型。
// 封面图本身不做分块混淆，直接返回即可。
// 图床有十几个且经常只有少数可用，因此分批并发探测，首个成功即返回。
func JMFetchImage(albumID string) ([]byte, string, error) {
	if jmParseID(albumID) == "" {
		return nil, "", errors.New("jm: 图片参数不完整")
	}
	hosts := jmImageHosts()
	if len(hosts) == 0 {
		return nil, "", errors.New("jm: 没有可用图床")
	}
	referer := jmReferer()

	type imageOutcome struct {
		host        string
		data        []byte
		contentType string
		err         error
	}

	var lastErr error
	for start := 0; start < len(hosts); start += jmProbeBatch {
		end := start + jmProbeBatch
		if end > len(hosts) {
			end = len(hosts)
		}
		batch := hosts[start:end]

		ctx, cancel := context.WithCancel(context.Background())
		ch := make(chan imageOutcome, len(batch))
		for _, host := range batch {
			go func(h string) {
				data, contentType, err := jmFetchImageFromHost(ctx, h, albumID, referer)
				ch <- imageOutcome{host: h, data: data, contentType: contentType, err: err}
			}(host)
		}

		for range batch {
			result := <-ch
			if result.err == nil {
				cancel()
				jmMarkImageAlive(result.host)
				return result.data, result.contentType, nil
			}
			lastErr = result.err
		}
		cancel()
	}
	if lastErr == nil {
		lastErr = errors.New("jm: 图片获取失败")
	}
	return nil, "", lastErr
}

// jmFetchImageFromHost 在单个图床上取一张封面。
func jmFetchImageFromHost(ctx context.Context, host, albumID, referer string) ([]byte, string, error) {
	target := JMDirectImageURL(host, albumID)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return nil, "", err
	}
	req.Header.Set("User-Agent", jmUserAgent)
	req.Header.Set("Accept", "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8")
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7")
	req.Header.Set("X-Requested-With", "com.JMComic3.app")
	req.Header.Set("Referer", referer)

	client := &http.Client{Timeout: jmTimeout, Transport: jmTransport()}
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("[metadata] JM 图床不可用：%s（%v）", target, err)
		return nil, "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 400 {
		log.Printf("[metadata] JM 图床拒绝：%s（HTTP %d）", target, resp.StatusCode)
		return nil, "", fmt.Errorf("jm: 图片 HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, jmImageSize+1))
	if err != nil {
		return nil, "", err
	}
	if len(data) == 0 {
		return nil, "", errors.New("jm: 图片响应为空")
	}
	if len(data) > jmImageSize {
		return nil, "", errors.New("jm: 图片过大")
	}
	contentType := resp.Header.Get("Content-Type")
	if contentType == "" {
		contentType = http.DetectContentType(data)
	}
	return data, contentType, nil
}

// jmMarkImageAlive 把成功取到图的图床提到列表最前。
func jmMarkImageAlive(host string) {
	jmStateMu.Lock()
	jmImageDomains = jmPrependDomain(jmImageDomains, host)
	jmStateMu.Unlock()
}

// JMImageFromProxyURL 解析本项目生成的封面代理地址并取回图片，
// 供刮削写回时缓存封面使用（通用下载器没有 APP 请求头，取不到禁漫图片）。
func JMImageFromProxyURL(rawURL string) ([]byte, string, error) {
	if !strings.HasPrefix(rawURL, JMImageProxyPath) {
		return nil, "", errors.New("not a jm proxy url")
	}
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return nil, "", err
	}
	return JMFetchImage(parsed.Query().Get("id"))
}

func init() {
	RegisterMetadataProvider(jmMetadataProvider{})
}
