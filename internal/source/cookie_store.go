package source

// Persistent, per-source cookie jars for the "403 + Set-Cookie" challenge some
// sites use for light rate limiting. The first request answers 403 and sets a
// session cookie; presenting that cookie on the retry restores access.
//
// The jar is keyed by source instance id and cookie host, so one source can
// never borrow another source's session. It is written to a JSON file under
// the data dir (alongside sources.json) so a server restart does not discard
// the challenge cookie and force every book to fail once again.

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// cookieJarEntry is one persisted cookie. Expires is Unix seconds; zero means
// a session cookie that lives until the source is deleted or the cookie is
// replaced by a newer Set-Cookie from the same site.
type cookieJarEntry struct {
	Name    string `json:"name"`
	Value   string `json:"value"`
	Expires int64  `json:"expires,omitempty"`
}

// cookieJarFile maps instanceID -> host -> cookie name -> entry.
type cookieJarFile map[string]map[string]map[string]cookieJarEntry

var (
	cookieJarMu    sync.Mutex
	cookieJarData  cookieJarFile
	cookieJarDirty bool
)

func sourceCookiesPath() string {
	return filepath.Join(config.DataDir(), "source-cookies.json")
}

func loadCookieJarLocked() {
	if cookieJarData != nil {
		return
	}
	cookieJarData = cookieJarFile{}
	data, err := os.ReadFile(sourceCookiesPath())
	if err != nil {
		return // missing or unreadable jar simply starts empty
	}
	if err := json.Unmarshal(data, &cookieJarData); err != nil || cookieJarData == nil {
		cookieJarData = cookieJarFile{}
	}
}

func persistCookieJarLocked() {
	if !cookieJarDirty {
		return
	}
	path := sourceCookiesPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return
	}
	data, err := json.MarshalIndent(cookieJarData, "", "  ")
	if err != nil {
		return
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return
	}
	if err := os.Rename(tmp, path); err != nil {
		return
	}
	cookieJarDirty = false
}

// cookieHeaderFor builds the Cookie header value for one source and host,
// dropping cookies that have expired. An empty string means "no cookie".
func cookieHeaderFor(sourceID, host string) string {
	if sourceID == "" || host == "" {
		return ""
	}
	host = strings.ToLower(strings.TrimSpace(host))
	cookieJarMu.Lock()
	defer cookieJarMu.Unlock()
	loadCookieJarLocked()
	jar := cookieJarData[sourceID][host]
	if len(jar) == 0 {
		return ""
	}
	now := time.Now().Unix()
	parts := make([]string, 0, len(jar))
	for name, entry := range jar {
		if entry.Expires > 0 && entry.Expires <= now {
			delete(jar, name)
			cookieJarDirty = true
			continue
		}
		parts = append(parts, name+"="+entry.Value)
	}
	if len(parts) == 0 {
		return ""
	}
	// Sort for a stable header so retries and caches see the same bytes.
	sortStrings(parts)
	return strings.Join(parts, "; ")
}

// storeSetCookies merges Set-Cookie values from one response into the jar for
// a source and host. A cookie with MaxAge < 0 or an expiry in the past removes
// the stored entry (standard cookie deletion semantics).
func storeSetCookies(sourceID, host string, cookies []*http.Cookie) {
	if sourceID == "" || host == "" || len(cookies) == 0 {
		return
	}
	host = strings.ToLower(strings.TrimSpace(host))
	cookieJarMu.Lock()
	defer cookieJarMu.Unlock()
	loadCookieJarLocked()
	bySource := cookieJarData[sourceID]
	if bySource == nil {
		bySource = map[string]map[string]cookieJarEntry{}
		cookieJarData[sourceID] = bySource
	}
	jar := bySource[host]
	if jar == nil {
		jar = map[string]cookieJarEntry{}
		bySource[host] = jar
	}
	now := time.Now().Unix()
	for _, cookie := range cookies {
		if cookie == nil || cookie.Name == "" {
			continue
		}
		if cookie.MaxAge < 0 || (!cookie.Expires.IsZero() && cookie.Expires.Unix() <= now) {
			delete(jar, cookie.Name)
			cookieJarDirty = true
			continue
		}
		entry := cookieJarEntry{Name: cookie.Name, Value: cookie.Value}
		if !cookie.Expires.IsZero() {
			entry.Expires = cookie.Expires.Unix()
		}
		jar[cookie.Name] = entry
		cookieJarDirty = true
	}
	persistCookieJarLocked()
}

// clearSourceCookies drops every stored cookie for one source. Called when a
// source is deleted so a re-added source starts with a clean session.
func clearSourceCookies(sourceID string) {
	if sourceID == "" {
		return
	}
	cookieJarMu.Lock()
	defer cookieJarMu.Unlock()
	loadCookieJarLocked()
	if _, ok := cookieJarData[sourceID]; !ok {
		return
	}
	delete(cookieJarData, sourceID)
	cookieJarDirty = true
	persistCookieJarLocked()
}

// sortStrings is a tiny insertion sort: cookie counts are single digits, so no
// need to pull in sort just for a stable header.
func sortStrings(values []string) {
	for i := 1; i < len(values); i++ {
		for j := i; j > 0 && values[j] < values[j-1]; j-- {
			values[j], values[j-1] = values[j-1], values[j]
		}
	}
}
