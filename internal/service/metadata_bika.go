package service

import (
	"encoding/json"
	"log"
	"os"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// Bika is an adult-oriented comic metadata source. It is disabled unless the
// administrator explicitly enables adult sources in site settings (or sets
// NOWEN_ENABLE_ADULT_SOURCES=1). Only public search metadata is read; no
// account credentials are stored or bypassed.
type bikaMetadataProvider struct{}

func (bikaMetadataProvider) ID() string          { return "bika" }
func (bikaMetadataProvider) DisplayName() string { return "Bika（哔咔）" }
func (bikaMetadataProvider) ContentType() string { return "comic" }
func (bikaMetadataProvider) Enabled() bool       { return config.IsAdultSourcesEnabled() }
func (bikaMetadataProvider) Search(query, lang string) []ComicMetadata {
	return SearchBika(query, lang)
}

func bikaBaseURL() string {
	if value := strings.TrimSpace(os.Getenv("NOWEN_BIKA_API")); value != "" {
		return strings.TrimRight(value, "/")
	}
	return "https://api.bikacomic.com"
}

func SearchBika(query, lang string) []ComicMetadata {
	payload, _ := json.Marshal(map[string]interface{}{"keyword": query, "page": 1})
	headers := map[string]string{"User-Agent": "NowenReader/1.0"}
	if key := strings.TrimSpace(os.Getenv("NOWEN_BIKA_API_KEY")); key != "" {
		headers["api-key"] = key
	}
	resp, err := httpPostJSON(bikaBaseURL()+"/comics/search", payload, headers, 15*time.Second)
	if err != nil {
		log.Printf("[metadata] Bika search failed: %v", err)
		return nil
	}
	defer resp.Body.Close()

	var data struct {
		Comics []struct {
			ID          string   `json:"_id"`
			Title       string   `json:"title"`
			Author      string   `json:"author"`
			Description string   `json:"description"`
			Categories  []string `json:"categories"`
			Thumb       struct {
				FileServer string `json:"fileServer"`
				Path       string `json:"path"`
			} `json:"thumb"`
		} `json:"comics"`
		Total int `json:"total"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&data); err != nil {
		log.Printf("[metadata] Bika decode failed: %v", err)
		return nil
	}

	results := make([]ComicMetadata, 0, len(data.Comics))
	for _, comic := range data.Comics {
		if strings.TrimSpace(comic.Title) == "" {
			continue
		}
		cover := ""
		if comic.Thumb.FileServer != "" && comic.Thumb.Path != "" {
			path := "/" + strings.TrimLeft(comic.Thumb.Path, "/")
			if !strings.HasPrefix(path, "/static/") {
				path = "/static" + path
			}
			cover = strings.TrimRight(comic.Thumb.FileServer, "/") + path
		}
		genre := strings.Join(comic.Categories, ", ")
		results = append(results, ComicMetadata{
			Title:       strings.TrimSpace(comic.Title),
			Author:      strings.TrimSpace(comic.Author),
			Description: strings.TrimSpace(comic.Description),
			CoverURL:    cover,
			Genre:       genre,
			Source:      "bika",
			NSFW:        true,
		})
		_ = comic.ID // exposed by the API; kept out of metadata until sourcing is implemented
	}
	return results
}

func init() {
	RegisterMetadataProvider(bikaMetadataProvider{})
}
