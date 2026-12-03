package source

import (
	"net/url"
	"strings"
	"sync"
	"time"
	"unicode"
)

// Book sites answer detail requests in ways that make a *site name* look like a
// book title:
//
//   - ruleBookInfo has no name rule at all, so the parser falls back to
//     bookSourceName (e.g. "红袖添香");
//   - <title> of the page is just the site name;
//   - the source name carries zero-width characters ("️海棠书屋"), so a plain
//     string comparison against the scraped title ("海棠书屋") misses.
//
// These helpers recognise such values no matter which of those spellings the
// page produced, so no path can ever store a site name as a book title.

// isTitleNoise reports runes that carry no meaning in either a book title or a
// site name: zero-width spaces/joiners, byte-order marks and the emoji
// variation selectors sites like to prefix their name with.
func isTitleNoise(r rune) bool {
	if r >= '\ufe00' && r <= '\ufe0f' {
		return true
	}
	return unicode.Is(unicode.Cf, r)
}

// TrimTitleNoise removes leading/trailing invisible characters and spaces from
// a scraped title. Interior characters are left alone so authors and titles
// that legitimately contain a joiner keep their exact spelling.
func TrimTitleNoise(s string) string {
	return strings.TrimFunc(s, func(r rune) bool {
		return isTitleNoise(r) || unicode.IsSpace(r)
	})
}

// titleCompareKey lowercases a value and drops every character that a site may
// add or omit freely (noise, spaces, punctuation, symbols), so
// "《斗破苍穹》" / "斗破苍穹" / "斗 破 苍 穹" compare equal.
func titleCompareKey(s string) string {
	var builder strings.Builder
	builder.Grow(len(s))
	for _, r := range s {
		if isTitleNoise(r) || unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) {
			continue
		}
		builder.WriteRune(unicode.ToLower(r))
	}
	return builder.String()
}

// siteGenericAffixes are the words book sites append to (or prepend to) their
// own name. "红袖添香小说网" and "红袖添香" are the same site.
var siteGenericAffixes = []string{
	"小说阅读网", "免费小说网", "小说网", "阅读网", "文学网", "中文网",
	"书城", "书屋", "书院", "书库", "书吧", "书网", "网站", "官网", "首页",
	"小说", "阅读", "文学", "网", "站",
}

// stripSiteAffixes peels the generic site words off a comparison key so the
// distinctive part ("红袖添香") is what gets compared.
func stripSiteAffixes(key string) string {
	for i := 0; i < 4; i++ {
		next := key
		for _, affix := range siteGenericAffixes {
			next = strings.TrimSuffix(next, affix)
			next = strings.TrimPrefix(next, affix)
		}
		if next == key || next == "" {
			break
		}
		key = next
	}
	return key
}

// siteNameMatches reports whether a candidate key is one particular site name.
func siteNameMatches(candidateKey, siteName string) bool {
	nameKey := titleCompareKey(siteName)
	if candidateKey == "" || nameKey == "" {
		return false
	}
	if candidateKey == nameKey {
		return true
	}
	strippedTitle := stripSiteAffixes(candidateKey)
	strippedName := stripSiteAffixes(nameKey)
	if strippedTitle == "" || strippedName == "" {
		return false
	}
	if strippedTitle != strippedName {
		return false
	}
	// Only the distinctive part is left on both sides; require it to be long
	// enough that "网" or a single character cannot match by accident.
	return len([]rune(strippedTitle)) >= 2
}

// siteNameCache keeps every configured source name plus its host, so a title
// can be checked against all of them without hitting the instance file for each
// book on a search page.
var siteNameCache struct {
	names []string
	at    time.Time
}

var siteNameCacheMu sync.RWMutex

const siteNameCacheTTL = 60 * time.Second

// knownSiteNames returns every name a configured source may present itself
// under: its display name, its host and the host's bare second-level label.
func knownSiteNames() []string {
	now := time.Now()
	siteNameCacheMu.RLock()
	if siteNameCache.names != nil && now.Sub(siteNameCache.at) < siteNameCacheTTL {
		names := siteNameCache.names
		siteNameCacheMu.RUnlock()
		return names
	}
	siteNameCacheMu.RUnlock()

	instances, err := ListInstances()
	if err != nil {
		return nil
	}
	names := make([]string, 0, len(instances)*3)
	for _, instance := range instances {
		if name := TrimTitleNoise(instance.Name); name != "" {
			names = append(names, name)
		}
		host := sourceHost(instance.BaseURL)
		if host == "" {
			continue
		}
		names = append(names, host)
		// www.hongxiu.com -> hongxiu (the part a page title usually shows)
		host = strings.TrimPrefix(host, "www.")
		host = strings.TrimPrefix(host, "m.")
		host = strings.TrimPrefix(host, "wap.")
		if label := host; label != "" {
			if dot := strings.Index(label, "."); dot > 0 {
				label = label[:dot]
			}
			if len([]rune(label)) >= 3 {
				names = append(names, label)
			}
		}
	}

	siteNameCacheMu.Lock()
	siteNameCache.names = names
	siteNameCache.at = now
	siteNameCacheMu.Unlock()
	return names
}

// InvalidateSiteNameCache forces the next site-name check to reload the source
// list. Call it whenever instances are created, renamed or removed.
func InvalidateSiteNameCache() {
	siteNameCacheMu.Lock()
	siteNameCache.names = nil
	siteNameCache.at = time.Time{}
	siteNameCacheMu.Unlock()
}

func sourceHost(raw string) string {
	parsed, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || parsed == nil {
		return ""
	}
	return strings.ToLower(parsed.Hostname())
}

// LooksLikeSiteName reports whether a candidate title is really the name of the
// source that produced it. The extra names let a caller pass values it knows
// about (bookSourceName, the cached instance name) that are not in the source
// list (deleted or renamed instances).
func LooksLikeSiteName(title string, names ...string) bool {
	candidateKey := titleCompareKey(title)
	if candidateKey == "" {
		return false
	}
	for _, name := range names {
		if siteNameMatches(candidateKey, name) {
			return true
		}
	}
	for _, name := range knownSiteNames() {
		if siteNameMatches(candidateKey, name) {
			return true
		}
	}
	return false
}

// knownTLDs is only used to recognise a bare hostname masquerading as a title
// ("234.234516.xyz"). It is not a validator and does not need to be complete.
var knownTLDs = map[string]bool{
	"com": true, "net": true, "org": true, "cn": true, "cc": true, "xyz": true,
	"info": true, "top": true, "vip": true, "me": true, "la": true, "tv": true,
	"co": true, "io": true, "app": true, "site": true, "online": true,
	"club": true, "biz": true, "us": true, "uk": true, "jp": true, "tw": true,
	"hk": true, "mobi": true, "pro": true, "pw": true, "win": true, "link": true,
}

// LooksLikeWebAddress reports whether a candidate title is really a URL, a bare
// domain or a hostname. Sources fall back to the book URL when their name rule
// misses, and "https://x.com/book/1" is not a book title.
func LooksLikeWebAddress(title string) bool {
	value := TrimTitleNoise(title)
	if value == "" {
		return false
	}
	lowered := strings.ToLower(value)
	if strings.Contains(lowered, "://") || strings.HasPrefix(lowered, "www.") {
		return true
	}
	if hasCJK(value) {
		return false
	}
	// Any path/query separator without a single CJK character means this is a
	// link, not a name.
	if strings.ContainsAny(value, "/?#&=") {
		return true
	}
	if strings.ContainsAny(value, " \t") {
		return false
	}
	dot := strings.LastIndex(lowered, ".")
	if dot <= 0 || dot == len(lowered)-1 {
		return false
	}
	tld := lowered[dot+1:]
	if knownTLDs[tld] {
		return true
	}
	// 123.45.67.89 — an IP address reads as digits and dots only.
	return isDigitsAndDots(lowered)
}

func hasCJK(s string) bool {
	for _, r := range s {
		if unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r) || unicode.Is(unicode.Hangul, r) {
			return true
		}
	}
	return false
}

func isDigitsAndDots(s string) bool {
	seenDot := false
	for _, r := range s {
		switch {
		case r == '.':
			seenDot = true
		case r >= '0' && r <= '9':
		default:
			return false
		}
	}
	return seenDot
}
