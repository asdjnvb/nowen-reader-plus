package source

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
	"time"
)

// FlexInt64 accepts both JSON numbers and numeric/date strings. Legado exports
// in the wild store lastUpdateTime (and occasionally other counters) as a
// string, so strict int64 decoding would reject otherwise valid sources.
type FlexInt64 int64

func (n *FlexInt64) UnmarshalJSON(data []byte) error {
	trimmed := strings.TrimSpace(string(data))
	if trimmed == "" || trimmed == "null" {
		*n = 0
		return nil
	}

	var i int64
	if err := json.Unmarshal(data, &i); err == nil {
		*n = FlexInt64(i)
		return nil
	}
	var f float64
	if err := json.Unmarshal(data, &f); err == nil {
		*n = FlexInt64(int64(f))
		return nil
	}

	var s string
	if err := json.Unmarshal(data, &s); err != nil {
		return fmt.Errorf("invalid flex int64: %s", trimmed)
	}
	s = strings.TrimSpace(s)
	if s == "" {
		*n = 0
		return nil
	}
	if v, err := strconv.ParseInt(s, 10, 64); err == nil {
		*n = FlexInt64(v)
		return nil
	}
	if v, err := strconv.ParseFloat(s, 64); err == nil {
		*n = FlexInt64(int64(v))
		return nil
	}
	for _, layout := range []string{time.RFC3339, "2006-01-02 15:04:05", "2006-01-02"} {
		if t, err := time.ParseInLocation(layout, s, time.Local); err == nil {
			*n = FlexInt64(t.UnixMilli())
			return nil
		}
	}
	return fmt.Errorf("invalid flex int64: %s", trimmed)
}

func (n FlexInt64) MarshalJSON() ([]byte, error) {
	return []byte(strconv.FormatInt(int64(n), 10)), nil
}

// LegadoSource mirrors the book-source JSON format used by 开源阅读 3.0
// (Legado). Unknown fields are preserved so a source can be round-tripped
// without losing settings we do not implement yet (login, webJs, etc.).
type LegadoSource struct {
	BookSourceName    string                 `json:"bookSourceName"`
	BookSourceURL     string                 `json:"bookSourceUrl"`
	BookSourceGroup   string                 `json:"bookSourceGroup,omitempty"`
	BookSourceType    FlexInt64              `json:"bookSourceType"` // 0=novel, 1=comic
	BookSourceComment string                 `json:"bookSourceComment,omitempty"`
	BookURLPattern    string                 `json:"bookUrlPattern,omitempty"`
	CustomOrder       FlexInt64              `json:"customOrder,omitempty"`
	Enabled           bool                   `json:"enabled"`
	EnabledExplore    bool                   `json:"enabledExplore,omitempty"`
	LastUpdateTime    FlexInt64              `json:"lastUpdateTime,omitempty"`
	LoginURL          string                 `json:"loginUrl,omitempty"`
	Weight            FlexInt64              `json:"weight,omitempty"`
	SearchURL         string                 `json:"searchUrl,omitempty"`
	ExploreURL        string                 `json:"exploreUrl,omitempty"`
	Header            string                 `json:"header,omitempty"`
	RuleSearch        LegadoRuleSearch       `json:"ruleSearch,omitempty"`
	RuleBookInfo      LegadoRuleBookInfo     `json:"ruleBookInfo,omitempty"`
	RuleExplore       LegadoRuleSearch       `json:"ruleExplore,omitempty"`
	RuleToc           LegadoRuleToc          `json:"ruleToc,omitempty"`
	RuleContent       LegadoRuleContent      `json:"ruleContent,omitempty"`
	JsLib             string                 `json:"jsLib,omitempty"`
	Extra             map[string]interface{} `json:"-"`
}

// UnmarshalJSON keeps unrecognized top-level fields in Extra.
func (s *LegadoSource) UnmarshalJSON(data []byte) error {
	type alias LegadoSource
	var a alias
	if err := json.Unmarshal(data, &a); err != nil {
		return err
	}
	*s = LegadoSource(a)
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	known := map[string]bool{
		"bookSourceName": true, "bookSourceUrl": true, "bookSourceGroup": true,
		"bookSourceType": true, "bookSourceComment": true, "bookUrlPattern": true,
		"customOrder": true, "enabled": true, "enabledExplore": true,
		"lastUpdateTime": true, "loginUrl": true, "weight": true,
		"searchUrl": true, "exploreUrl": true, "header": true,
		"ruleSearch": true, "ruleBookInfo": true, "ruleExplore": true,
		"ruleToc": true, "ruleContent": true, "jsLib": true,
	}
	s.Extra = map[string]interface{}{}
	for key, value := range raw {
		if known[key] {
			continue
		}
		var parsed interface{}
		if json.Unmarshal(value, &parsed) == nil {
			s.Extra[key] = parsed
		}
	}
	return nil
}

// MarshalJSON re-emits the Extra fields alongside the known ones.
func (s LegadoSource) MarshalJSON() ([]byte, error) {
	type alias LegadoSource
	base, err := json.Marshal(alias(s))
	if err != nil {
		return nil, err
	}
	if len(s.Extra) == 0 {
		return base, nil
	}
	var combined map[string]json.RawMessage
	if err := json.Unmarshal(base, &combined); err != nil {
		return nil, err
	}
	for key, value := range s.Extra {
		if _, exists := combined[key]; exists {
			continue
		}
		if encoded, err := json.Marshal(value); err == nil {
			combined[key] = encoded
		}
	}
	return json.Marshal(combined)
}

type LegadoRuleSearch struct {
	URL         string `json:"url,omitempty"`
	BookList    string `json:"bookList,omitempty"`
	Name        string `json:"name,omitempty"`
	Author      string `json:"author,omitempty"`
	Kind        string `json:"kind,omitempty"`
	WordCount   string `json:"wordCount,omitempty"`
	LastChapter string `json:"lastChapter,omitempty"`
	Intro       string `json:"intro,omitempty"`
	CoverURL    string `json:"coverUrl,omitempty"`
	BookURL     string `json:"bookUrl,omitempty"`
}

type LegadoRuleBookInfo struct {
	BookInfoInit string `json:"bookInfoInit,omitempty"`
	Name         string `json:"name,omitempty"`
	Author       string `json:"author,omitempty"`
	Kind         string `json:"kind,omitempty"`
	WordCount    string `json:"wordCount,omitempty"`
	LastChapter  string `json:"lastChapter,omitempty"`
	Intro        string `json:"intro,omitempty"`
	CoverURL     string `json:"coverUrl,omitempty"`
	ToCURL       string `json:"tocUrl,omitempty"`
}

type LegadoRuleToc struct {
	ChapterList string `json:"chapterList,omitempty"`
	ChapterName string `json:"chapterName,omitempty"`
	ChapterURL  string `json:"chapterUrl,omitempty"`
	NextTocURL  string `json:"nextTocUrl,omitempty"`
	UpdateTime  string `json:"updateTime,omitempty"`
	IsVip       string `json:"isVip,omitempty"`
}

type LegadoRuleContent struct {
	Content        string `json:"content,omitempty"`
	NextContentURL string `json:"nextContentUrl,omitempty"`
	WebJS          string `json:"webJs,omitempty"`
}

// ExploreCategory is one entry of the exploreUrl JSON array (Legado "发现").
type ExploreCategory struct {
	Title string                 `json:"title"`
	URL   string                 `json:"url"`
	Style map[string]interface{} `json:"style,omitempty"`
}

// ParseExploreURL parses exploreUrl. Legado accepts three shapes:
//   - a JSON array of {title,url} objects;
//   - newline-separated "title::url" lines (the classic text form), where an
//     entry may be "title::urlWithPage::urlWithoutPage";
//   - newline-separated "title,url" lines.
//
// The "::" form used to fall through to the comma splitter, so the whole
// "最近更新::/zuixin/{{page}}.html" string became the URL and every request
// failed with "first path segment in URL cannot contain colon".
func ParseExploreURL(raw string) ([]ExploreCategory, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, nil
	}
	if strings.HasPrefix(raw, "[") {
		var categories []ExploreCategory
		if err := json.Unmarshal([]byte(raw), &categories); err != nil {
			return nil, fmt.Errorf("parse exploreUrl: %w", err)
		}
		result := make([]ExploreCategory, 0, len(categories))
		for _, category := range categories {
			if strings.TrimSpace(category.URL) != "" {
				result = append(result, category)
			}
		}
		return result, nil
	}
	var result []ExploreCategory
	for _, line := range strings.Split(raw, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if strings.Contains(line, "::") {
			parts := strings.Split(line, "::")
			category := ExploreCategory{Title: strings.TrimSpace(parts[0])}
			// Prefer the paginated variant; Legado lists it first.
			for _, candidate := range parts[1:] {
				candidate = strings.TrimSpace(candidate)
				if candidate == "" {
					continue
				}
				if category.URL == "" {
					category.URL = candidate
				}
				if strings.Contains(candidate, "{{page}}") {
					category.URL = candidate
					break
				}
			}
			if category.Title == "" {
				category.Title = category.URL
			}
			if category.URL != "" {
				result = append(result, category)
			}
			continue
		}
		parts := strings.SplitN(line, ",", 2)
		category := ExploreCategory{Title: strings.TrimSpace(parts[0])}
		if len(parts) == 2 {
			category.URL = strings.TrimSpace(parts[1])
		} else {
			category.URL = category.Title
		}
		if category.URL != "" {
			result = append(result, category)
		}
	}
	return result, nil
}
