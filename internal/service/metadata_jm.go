package service

import (
	"log"
	"net/url"
	"os"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"golang.org/x/net/html"
)

// jmMetadataProvider reads public album listing metadata from a 禁漫-style
// site. Like Bika, it is off until the administrator enables adult sources.
// Endpoints are overridable because these sites change domains frequently.
type jmMetadataProvider struct{}

func (jmMetadataProvider) ID() string          { return "jm" }
func (jmMetadataProvider) DisplayName() string { return "禁漫（JM）" }
func (jmMetadataProvider) ContentType() string { return "comic" }
func (jmMetadataProvider) Enabled() bool       { return config.IsAdultSourcesEnabled() }
func (jmMetadataProvider) Search(query, lang string) []ComicMetadata {
	return SearchJM(query, lang)
}

func jmBaseURL() string {
	if value := strings.TrimSpace(os.Getenv("NOWEN_JM_BASE")); value != "" {
		return strings.TrimRight(value, "/")
	}
	return "https://www.jmcomic.com"
}

func htmlAttr(node *html.Node, key string) string {
	for _, attr := range node.Attr {
		if strings.EqualFold(attr.Key, key) {
			return attr.Val
		}
	}
	return ""
}

func htmlWalk(node *html.Node, visit func(*html.Node)) {
	visit(node)
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		htmlWalk(child, visit)
	}
}

func htmlText(node *html.Node) string {
	var builder strings.Builder
	htmlWalk(node, func(n *html.Node) {
		if n.Type == html.TextNode {
			builder.WriteString(n.Data)
		}
	})
	return strings.Join(strings.Fields(builder.String()), " ")
}

func parseJMSearchPage(base string, body *html.Node) []ComicMetadata {
	seen := map[string]bool{}
	var results []ComicMetadata
	htmlWalk(body, func(node *html.Node) {
		if node.Type != html.ElementNode || !strings.EqualFold(node.Data, "a") {
			return
		}
		href := htmlAttr(node, "href")
		if !strings.Contains(href, "/album/") {
			return
		}
		title, cover := "", ""
		htmlWalk(node, func(child *html.Node) {
			if child.Type != html.ElementNode {
				return
			}
			if strings.EqualFold(child.Data, "img") && cover == "" {
				cover = htmlAttr(child, "data-src")
				if cover == "" {
					cover = htmlAttr(child, "src")
				}
				if title == "" {
					title = htmlAttr(child, "alt")
				}
			}
		})
		if title == "" {
			title = htmlText(node)
		}
		title = strings.TrimSpace(title)
		if title == "" || seen[title] {
			return
		}
		seen[title] = true
		if cover != "" {
			if parsed, err := url.Parse(cover); err == nil && !parsed.IsAbs() {
				cover = strings.TrimRight(base, "/") + "/" + strings.TrimLeft(cover, "/")
			}
		}
		albumURL := href
		if parsed, err := url.Parse(href); err == nil && !parsed.IsAbs() {
			albumURL = strings.TrimRight(base, "/") + "/" + strings.TrimLeft(href, "/")
		}
		results = append(results, ComicMetadata{
			Title:     title,
			CoverURL:  cover,
			SourceURL: albumURL,
			Source:    "jm",
			NSFW:      true,
		})
	})
	return results
}

// enrichJMDetail fills author/description/tags for the top search hits.
// Failures are ignored so a single album page cannot break the whole search.
func enrichJMDetail(meta *ComicMetadata) {
	if meta.SourceURL == "" {
		return
	}
	resp, err := httpGet(meta.SourceURL, map[string]string{"User-Agent": "NowenReader/1.0"}, 10*time.Second)
	if err != nil {
		return
	}
	defer resp.Body.Close()
	doc, err := html.Parse(resp.Body)
	if err != nil {
		return
	}
	var tags []string
	htmlWalk(doc, func(node *html.Node) {
		if node.Type != html.ElementNode {
			return
		}
		// Read author from a direct text node so neighbouring tag text cannot
		// be swallowed into the author name.
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			if child.Type != html.TextNode || meta.Author != "" {
				continue
			}
			text := strings.TrimSpace(child.Data)
			for _, prefix := range []string{"作者：", "作者:"} {
				if strings.HasPrefix(text, prefix) {
					rest := strings.TrimSpace(strings.TrimPrefix(text, prefix))
					parts := strings.FieldsFunc(rest, func(r rune) bool {
						return r == ',' || r == '，' || r == ' ' || r == '/'
					})
					if len(parts) > 0 {
						meta.Author = parts[0]
					}
					break
				}
			}
		}
		if strings.EqualFold(node.Data, "meta") && strings.EqualFold(htmlAttr(node, "name"), "description") {
			if description := strings.TrimSpace(htmlAttr(node, "content")); description != "" {
				meta.Description = description
			}
		}
		if strings.EqualFold(node.Data, "a") && strings.Contains(htmlAttr(node, "href"), "/tag/") {
			if tag := strings.TrimSpace(htmlText(node)); tag != "" {
				tags = append(tags, tag)
			}
		}
	})
	if len(tags) > 0 {
		meta.Genre = strings.Join(tags, ", ")
	}
}

func SearchJM(query, lang string) []ComicMetadata {
	u := jmBaseURL() + "/search?keyword=" + url.QueryEscape(query)
	resp, err := httpGet(u, map[string]string{"User-Agent": "NowenReader/1.0"}, 15*time.Second)
	if err != nil {
		log.Printf("[metadata] JM search failed: %v", err)
		return nil
	}
	defer resp.Body.Close()
	doc, err := html.Parse(resp.Body)
	if err != nil {
		log.Printf("[metadata] JM parse failed: %v", err)
		return nil
	}
	results := parseJMSearchPage(jmBaseURL(), doc)
	for index := range results {
		if index >= 6 {
			break
		}
		enrichJMDetail(&results[index])
	}
	return results
}

func init() {
	RegisterMetadataProvider(jmMetadataProvider{})
}
