package service

import (
	"crypto/sha256"
	"fmt"
	"strings"
	"sync"
	"time"
)

// ============================================================
// 听书文本准备（纯本地分句，不依赖任何 AI 服务）
// ============================================================

// AudiobookSegment 一段朗读文本
type AudiobookSegment struct {
	Type         string `json:"type"` // narration | dialogue | thought | system
	Speaker      string `json:"speaker"`
	Text         string `json:"text"`
	PauseAfterMs int    `json:"pauseAfterMs"`
}

// AudiobookPrepareResult 听书准备结果
type AudiobookPrepareResult struct {
	ChapterIndex int                `json:"chapterIndex"`
	Title        string             `json:"title"`
	Recap        string             `json:"recap"`
	Segments     []AudiobookSegment `json:"segments"`
	Source       string             `json:"source"` // local
	Model        string             `json:"model"`
	Cached       bool               `json:"cached"`
}

type audiobookCacheEntry struct {
	Result    AudiobookPrepareResult
	ExpiresAt time.Time
}

const (
	maxChapterLength = 50000 // 章节文本最大长度（字符）
	audiobookCacheTTL = 30 * time.Minute
	audiobookCacheMax = 200
)

var (
	audiobookCacheMu sync.RWMutex
	audiobookCache   = map[string]audiobookCacheEntry{}
)

// AudiobookCacheKey 生成缓存键
func AudiobookCacheKey(comicID string, chapterIndex int, model, contentHash string, includeRecap bool) string {
	recapFlag := "0"
	if includeRecap {
		recapFlag = "1"
	}
	return fmt.Sprintf("%s:%d:%s:%s:%s", comicID, chapterIndex, model, contentHash, recapFlag)
}

// ContentHash 计算内容哈希
func ContentHash(content string) string {
	h := sha256.Sum256([]byte(content))
	return fmt.Sprintf("%x", h[:8])
}

// PrepareAudiobook 把章节正文切分为适合 TTS 朗读的片段。
// 全程本地处理：不调用任何 AI 服务，也不做内容改写。
func PrepareAudiobook(comicID string, chapterIndex int, chapterTitle string, content string, includeRecap bool, forceRefresh bool) (*AudiobookPrepareResult, error) {
	if strings.TrimSpace(content) == "" {
		return nil, fmt.Errorf("章节内容为空")
	}
	if len(content) > maxChapterLength {
		content = content[:maxChapterLength]
	}

	model := "local"
	contentHash := ContentHash(content)
	cacheKey := AudiobookCacheKey(comicID, chapterIndex, model, contentHash, includeRecap)

	if !forceRefresh {
		audiobookCacheMu.RLock()
		if entry, ok := audiobookCache[cacheKey]; ok && time.Now().Before(entry.ExpiresAt) {
			audiobookCacheMu.RUnlock()
			result := entry.Result
			result.Cached = true
			return &result, nil
		}
		audiobookCacheMu.RUnlock()
	}

	result := &AudiobookPrepareResult{
		ChapterIndex: chapterIndex,
		Title:        chapterTitle,
		Segments:     SplitTextForSpeech(content),
		Source:       "local",
		Model:        model,
		Cached:       false,
	}

	audiobookCacheMu.Lock()
	if len(audiobookCache) >= audiobookCacheMax {
		for k, entry := range audiobookCache {
			if time.Now().After(entry.ExpiresAt) {
				delete(audiobookCache, k)
			}
		}
	}
	audiobookCache[cacheKey] = audiobookCacheEntry{Result: *result, ExpiresAt: time.Now().Add(audiobookCacheTTL)}
	audiobookCacheMu.Unlock()

	return result, nil
}

// SplitTextForSpeech 按段落与句末标点切分文本，单段控制在 20-120 字符，
// 便于 TTS 逐段朗读并保留自然停顿。
func SplitTextForSpeech(content string) []AudiobookSegment {
	const minChunk = 20
	const maxChunk = 120

	normalized := strings.ReplaceAll(content, "\r\n", "\n")
	paragraphs := strings.Split(normalized, "\n")

	segments := make([]AudiobookSegment, 0, len(paragraphs))
	var buffer strings.Builder

	flush := func(pause int) {
		text := strings.TrimSpace(buffer.String())
		buffer.Reset()
		if text == "" {
			return
		}
		segments = append(segments, AudiobookSegment{
			Type:         "narration",
			Speaker:      "",
			Text:         text,
			PauseAfterMs: pause,
		})
	}

	for _, paragraph := range paragraphs {
		line := strings.TrimSpace(paragraph)
		if line == "" {
			continue
		}

		// 按句末标点切句，保留标点
		var sentence strings.Builder
		for _, r := range line {
			sentence.WriteRune(r)
			if !isSentenceEnd(r) {
				continue
			}
			if buffer.Len()+sentence.Len() > maxChunk {
				flush(500)
			}
			buffer.WriteString(sentence.String())
			sentence.Reset()
			if buffer.Len() >= minChunk {
				flush(300)
			}
		}
		if sentence.Len() > 0 {
			if buffer.Len()+sentence.Len() > maxChunk {
				flush(500)
			}
			buffer.WriteString(sentence.String())
		}
		// 段落结束后落盘
		flush(500)
	}
	flush(500)

	if len(segments) == 0 {
		segments = append(segments, AudiobookSegment{
			Type:         "narration",
			Text:         strings.TrimSpace(content),
			PauseAfterMs: 500,
		})
	}
	return segments
}

func isSentenceEnd(r rune) bool {
	switch r {
	case '。', '！', '？', '；', '…', '.', '!', '?', ';':
		return true
	}
	return false
}

// ClearAudiobookCache 清空听书缓存
func ClearAudiobookCache() {
	audiobookCacheMu.Lock()
	audiobookCache = map[string]audiobookCacheEntry{}
	audiobookCacheMu.Unlock()
}
