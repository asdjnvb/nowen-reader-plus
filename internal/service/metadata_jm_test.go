package service

import (
	"crypto/aes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

// jmEncryptForTest 按接口的加密方式反向生成密文，供 fixture 服务端使用。
func jmEncryptForTest(ts, plaintext, secret string) string {
	block, err := aes.NewCipher([]byte(jmMD5(ts + secret)))
	if err != nil {
		panic(err)
	}
	blockSize := block.BlockSize()
	pad := blockSize - len(plaintext)%blockSize
	padded := []byte(plaintext + strings.Repeat("\x00", pad))
	// PKCS7：填充字节的值等于填充长度。
	for i := len(plaintext); i < len(padded); i++ {
		padded[i] = byte(pad)
	}
	out := make([]byte, len(padded))
	for offset := 0; offset < len(padded); offset += blockSize {
		block.Encrypt(out[offset:offset+blockSize], padded[offset:offset+blockSize])
	}
	return base64.StdEncoding.EncodeToString(out)
}

// jmFixtureServer 起一个假的禁漫移动端接口：校验 token / tokenparam / cookie，
// 并用请求里的时间戳加密响应。
func jmFixtureServer(t *testing.T, handler func(path string) string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tokenparam := r.Header.Get("tokenparam")
		if tokenparam == "" {
			t.Errorf("missing tokenparam header")
		}
		ts := strings.Split(tokenparam, ",")[0]
		if _, err := strconv.ParseInt(ts, 10, 64); err != nil {
			t.Errorf("tokenparam must start with a timestamp, got %q", tokenparam)
		}
		if want := jmMD5(ts + jmTokenSecret); r.Header.Get("token") != want {
			t.Errorf("unexpected token %q, want %q", r.Header.Get("token"), want)
		}
		if !strings.Contains(r.Header.Get("User-Agent"), "Android") {
			t.Errorf("unexpected user-agent %q", r.Header.Get("User-Agent"))
		}

		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/setting":
			// 移动端要求必须带 cookie，这里下发一个。
			http.SetCookie(w, &http.Cookie{Name: "AVS", Value: "fixture-cookie", Path: "/"})
			payload := jmEncryptForTest(ts, `{"img_host":"cdn-fixture.example","jm3_version":"2.1.14"}`, jmDataSecret)
			fmt.Fprintf(w, `{"code":200,"data":%q}`, payload)
		default:
			if r.URL.Path != "/search" && r.URL.Path != "/album" {
				if cookie := r.Header.Get("Cookie"); !strings.Contains(cookie, "AVS=fixture-cookie") {
					t.Errorf("%s: cookie must be carried, got %q", r.URL.Path, cookie)
				}
			}
			payload := jmEncryptForTest(ts, handler(r.URL.Path), jmDataSecret)
			fmt.Fprintf(w, `{"code":200,"data":%q}`, payload)
		}
	}))
}

func TestSearchJMWithFixture(t *testing.T) {
	const searchPayload = `{"search_query":"测试","total":"2","content":[
		{"id":"441923","author":"MANA","description":"","name":"[MANA] 神里绫华","image":"","category":{"id":"1","title":"同人"},"category_sub":{"id":"1","title":"同人"}},
		{"id":"441924","author":"","description":"简介","name":"第二本","image":"","category":{"id":"2","title":"单本"},"category_sub":{"id":"2","title":"单本"}}
	]}`
	const albumPayload = `{"id":"441923","name":"[MANA] 神里绫华","author":["MANA","協力"],"description":"详细简介","tags":["全彩","中文"],"works":[],"actors":[],"series_id":"0"}`

	server := jmFixtureServer(t, func(path string) string {
		if path == "/album" {
			return albumPayload
		}
		return searchPayload
	})
	defer server.Close()

	t.Setenv("NOWEN_JM_API", server.URL)
	ResetJMState()
	t.Cleanup(ResetJMState)

	results := SearchJM("测试", "zh-CN")
	if len(results) != 2 {
		t.Fatalf("expected 2 results, got %d", len(results))
	}

	first := results[0]
	if first.Title != "[MANA] 神里绫华" {
		t.Fatalf("unexpected title: %q", first.Title)
	}
	if first.Author != "MANA, 協力" {
		t.Fatalf("author must come from album detail, got %q", first.Author)
	}
	if first.Description != "详细简介" {
		t.Fatalf("description must come from album detail, got %q", first.Description)
	}
	if first.Genre != "全彩, 中文" {
		t.Fatalf("unexpected genre: %q", first.Genre)
	}
	if first.Source != "jm" || !first.NSFW {
		t.Fatalf("unexpected source/nsfw: %+v", first)
	}
	if !strings.HasPrefix(first.CoverURL, JMImageProxyPath+"?") {
		t.Fatalf("cover must go through the proxy, got %s", first.CoverURL)
	}
	if !strings.Contains(first.CoverURL, "id=441923") {
		t.Fatalf("cover proxy must carry the album id, got %s", first.CoverURL)
	}
	if first.SourceURL != "https://18comic.vip/album/441923/" {
		t.Fatalf("unexpected source url: %s", first.SourceURL)
	}
}

func TestSearchJMRedirectsCarNumber(t *testing.T) {
	const searchPayload = `{"search_query":"441923","total":"1","redirect_aid":"441923","content":[]}`
	const albumPayload = `{"id":"441923","name":"车号本子","author":["作者A"],"description":"简介","tags":["奇幻"]}`

	server := jmFixtureServer(t, func(path string) string {
		if path == "/album" {
			return albumPayload
		}
		return searchPayload
	})
	defer server.Close()

	t.Setenv("NOWEN_JM_API", server.URL)
	ResetJMState()
	t.Cleanup(ResetJMState)

	results := SearchJM("441923", "zh-CN")
	if len(results) != 1 {
		t.Fatalf("expected 1 result, got %d", len(results))
	}
	if results[0].Title != "车号本子" || results[0].Genre != "奇幻" {
		t.Fatalf("redirect must fall back to album detail: %+v", results[0])
	}
}

func TestJMTokenAndDecrypt(t *testing.T) {
	ts := "1700566805"
	token, tokenparam := jmTokenAndParam(ts, jmTokenSecret)
	if token != jmMD5(ts+jmTokenSecret) {
		t.Fatalf("token must be md5(ts+secret), got %s", token)
	}
	if !strings.HasPrefix(tokenparam, ts+",") {
		t.Fatalf("tokenparam must be ts,version, got %s", tokenparam)
	}

	plaintext := `{"name":"測試","tags":["全彩"]}`
	encoded := jmEncryptForTest(ts, plaintext, jmDataSecret)
	decoded, err := jmDecrypt(ts, encoded, jmDataSecret)
	if err != nil {
		t.Fatalf("decrypt failed: %v", err)
	}
	if string(decoded) != plaintext {
		t.Fatalf("round trip mismatch: %s", decoded)
	}

	// 时间戳不同则密钥不同，必须解不出来。
	if _, err := jmDecrypt("1700566806", encoded, jmDataSecret); err == nil {
		t.Fatal("decrypt with a wrong timestamp must fail")
	}
}

func TestJMParseID(t *testing.T) {
	cases := map[string]string{
		"123":                               "123",
		"JM123":                             "123",
		"jm123":                             "123",
		"https://18comic.vip/album/441923/": "441923",
		"https://18comic.vip/photo/123":     "123",
		"https://x/album/?id=998":           "998",
		"":                                  "",
		"abc":                               "",
	}
	for input, want := range cases {
		if got := jmParseID(input); got != want {
			t.Errorf("jmParseID(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestJMCoverURLs(t *testing.T) {
	proxy := JMCoverProxyURL("JM441923")
	if proxy != JMImageProxyPath+"?id=441923" {
		t.Fatalf("unexpected proxy url: %s", proxy)
	}
	if JMCoverProxyURL("not-an-id") != "" {
		t.Fatal("invalid id must not produce a proxy url")
	}
	direct := JMDirectImageURL("https://cdn.example", "441923")
	if direct != "https://cdn.example/media/albums/441923.jpg" {
		t.Fatalf("unexpected direct url: %s", direct)
	}
}

func TestJMFetchImage(t *testing.T) {
	var referer string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/media/albums/441923.jpg" {
			http.NotFound(w, r)
			return
		}
		referer = r.Header.Get("Referer")
		if r.Header.Get("X-Requested-With") != "com.JMComic3.app" {
			t.Errorf("missing app header")
		}
		w.Header().Set("Content-Type", "image/jpeg")
		w.Write([]byte{0xFF, 0xD8, 0xFF, 0xE0})
	}))
	defer server.Close()

	t.Setenv("NOWEN_JM_IMAGE", server.URL)
	ResetJMState()
	t.Cleanup(ResetJMState)

	data, contentType, err := JMFetchImage("441923")
	if err != nil {
		t.Fatalf("fetch image failed: %v", err)
	}
	if len(data) != 4 || contentType != "image/jpeg" {
		t.Fatalf("unexpected image result: %d bytes, %s", len(data), contentType)
	}
	if referer == "" {
		t.Fatal("image request must carry a referer")
	}

	if _, _, err := JMFetchImage("bad"); err == nil {
		t.Fatal("invalid id must fail")
	}
}

func TestJMFallsBackToNextDomain(t *testing.T) {
	const searchPayload = `{"total":"1","content":[{"id":"1","name":"本子","author":"作者","category":{"title":"同人"}}]}`

	good := jmFixtureServer(t, func(string) string { return searchPayload })
	defer good.Close()
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	defer bad.Close()

	ResetJMState()
	t.Cleanup(ResetJMState)
	// 第一个域名固定失败，验证会换到下一个域名。
	jmStateMu.Lock()
	jmAPIDomains = []string{bad.URL, good.URL}
	jmStateMu.Unlock()

	results := SearchJM("本子", "zh-CN")
	if len(results) != 1 {
		t.Fatalf("expected fallback to succeed, got %d results", len(results))
	}
	if results[0].Title != "本子" {
		t.Fatalf("unexpected result: %+v", results[0])
	}
}

func TestJMReportsRestrictedAccess(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
		fmt.Fprint(w, "Restricted Access!")
	}))
	defer server.Close()

	t.Setenv("NOWEN_JM_API", server.URL)
	ResetJMState()
	t.Cleanup(ResetJMState)

	if results := SearchJM("测试", "zh-CN"); len(results) != 0 {
		t.Fatalf("restricted access must yield no results, got %d", len(results))
	}
}

func TestJMDecodeDataAcceptsPlainObject(t *testing.T) {
	raw := json.RawMessage(`{"total":"1"}`)
	decoded, err := jmDecodeData("1700000000", raw)
	if err != nil {
		t.Fatalf("plain object must pass through: %v", err)
	}
	if string(decoded) != `{"total":"1"}` {
		t.Fatalf("unexpected decoded data: %s", decoded)
	}
}
