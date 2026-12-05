// Package textconv 提供离线的中文繁简转换。
//
// 词典来自 OpenCC（Apache-2.0）：dict/TSCharacters.txt（繁→简单字）、
// dict/TSPhrases.txt（繁→简词组）、dict/STCharacters.txt（简→繁单字）。
// 全部通过 go:embed 打进二进制，运行期不联网、不依赖外部服务。
package textconv

import (
	"embed"
	"strings"
	"sync"
)

//go:embed dict/TSCharacters.txt dict/TSPhrases.txt dict/STCharacters.txt
var dictFS embed.FS

// Mode 繁简转换方向。
type Mode string

const (
	// ModeOff 不转换（原样返回）。
	ModeOff Mode = "off"
	// ModeT2S 繁体转简体。
	ModeT2S Mode = "t2s"
	// ModeS2T 简体转繁体。
	ModeS2T Mode = "s2t"
)

// ParseMode 把配置里的字符串解析为 Mode，未知值一律视为不转换。
func ParseMode(raw string) Mode {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "t2s":
		return ModeT2S
	case "s2t":
		return ModeS2T
	default:
		return ModeOff
	}
}

// table 是一份转换表：单字表 + 词组表（词组优先，最长匹配）。
type table struct {
	chars   map[rune]rune
	phrases map[string]string
	maxLen  int // 词组键的最大字符数（rune）
}

var (
	t2sOnce sync.Once
	t2sTbl  *table

	s2tOnce sync.Once
	s2tTbl  *table
)

func tableFor(mode Mode) *table {
	switch mode {
	case ModeT2S:
		t2sOnce.Do(func() { t2sTbl = loadTables("dict/TSCharacters.txt", "dict/TSPhrases.txt") })
		return t2sTbl
	case ModeS2T:
		s2tOnce.Do(func() { s2tTbl = loadTables("dict/STCharacters.txt") })
		return s2tTbl
	default:
		return nil
	}
}

func loadTables(files ...string) *table {
	t := &table{
		chars:   make(map[rune]rune, 4096),
		phrases: make(map[string]string, 1024),
	}
	for _, file := range files {
		raw, err := dictFS.ReadFile(file)
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(raw), "\n") {
			line = strings.TrimRight(line, "\r")
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			parts := strings.SplitN(line, "\t", 2)
			if len(parts) != 2 {
				continue
			}
			key := strings.TrimSpace(parts[0])
			// 值可能有多个候选项（空格分隔），取第一个（OpenCC 里按常用度排序）。
			values := strings.Fields(parts[1])
			if key == "" || len(values) == 0 {
				continue
			}
			value := values[0]
			keyRunes := []rune(key)
			if len(keyRunes) == 1 {
				valueRunes := []rune(value)
				if len(valueRunes) == 1 {
					t.chars[keyRunes[0]] = valueRunes[0]
				}
				continue
			}
			t.phrases[key] = value
			if n := len(keyRunes); n > t.maxLen {
				t.maxLen = n
			}
		}
	}
	if t.maxLen == 0 {
		t.maxLen = 1
	}
	return t
}

// Convert 按 mode 转换文本；mode 为 off 或空时原样返回。
func Convert(text string, mode Mode) string {
	tbl := tableFor(mode)
	if tbl == nil || text == "" {
		return text
	}
	runes := []rune(text)
	var b strings.Builder
	b.Grow(len(text))
	for i := 0; i < len(runes); {
		// 词组优先：从最长候选长度开始尝试匹配。
		limit := tbl.maxLen
		if remain := len(runes) - i; limit > remain {
			limit = remain
		}
		matched := false
		for l := limit; l >= 2; l-- {
			if v, ok := tbl.phrases[string(runes[i:i+l])]; ok {
				b.WriteString(v)
				i += l
				matched = true
				break
			}
		}
		if matched {
			continue
		}
		if v, ok := tbl.chars[runes[i]]; ok {
			b.WriteRune(v)
		} else {
			b.WriteRune(runes[i])
		}
		i++
	}
	return b.String()
}

// Normalize 是 Convert 的便捷封装：把配置值直接当作 mode 字符串传入。
func Normalize(text, mode string) string {
	return Convert(text, ParseMode(mode))
}
