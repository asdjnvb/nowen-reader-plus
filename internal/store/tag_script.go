package store

import (
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/textconv"
)

// TagScriptResult 描述一次「既有标签繁简转换」的结果。
type TagScriptResult struct {
	Mode    string   `json:"mode"`
	Total   int      `json:"total"`
	Renamed int      `json:"renamed"`
	Merged  int      `json:"merged"`
	Failed  int      `json:"failed"`
	Samples []string `json:"samples,omitempty"`
}

// normalizeTagName 按站点配置的「标签繁简」处理入库的标签名。
//
// 只影响写入数据库的字符串：配置为 off 时原样返回；否则繁体（或简体）标签
// 在入库前就被转换，避免同一份书库里「歷史」和「历史」分成两个标签。
func normalizeTagName(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		return ""
	}
	mode := textconv.ParseMode(config.GetTagScript())
	if mode == textconv.ModeOff {
		return name
	}
	converted := textconv.Convert(name, mode)
	if converted == "" {
		return name
	}
	return converted
}

// normalizeTagNames 批量归一化并去重（保持原顺序）。
func normalizeTagNames(names []string) []string {
	if len(names) == 0 {
		return names
	}
	out := make([]string, 0, len(names))
	seen := make(map[string]bool, len(names))
	for _, raw := range names {
		name := normalizeTagName(raw)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		out = append(out, name)
	}
	return out
}

// ConvertTagScript 把库里已有的标签按指定方向批量转换（不改书，只改标签名）。
//
// 目标名已存在时由 RenameTag 自动合并关联，所以「歷史」会并进「历史」，
// 不会留下两个同名标签。
func ConvertTagScript(mode string) (TagScriptResult, error) {
	m := textconv.ParseMode(mode)
	res := TagScriptResult{Mode: string(m)}
	if m == textconv.ModeOff {
		return res, nil
	}
	if db == nil {
		return res, errStoreClosed
	}

	tags, err := GetAllTags()
	if err != nil {
		return res, err
	}
	res.Total = len(tags)

	existing := make(map[string]bool, len(tags))
	for _, t := range tags {
		existing[t.Name] = true
	}

	for _, t := range tags {
		converted := textconv.Convert(t.Name, m)
		if converted == "" || converted == t.Name {
			continue
		}
		if err := RenameTag(t.Name, converted); err != nil {
			res.Failed++
			continue
		}
		res.Renamed++
		if existing[converted] {
			res.Merged++
		}
		if len(res.Samples) < 12 {
			res.Samples = append(res.Samples, t.Name+"→"+converted)
		}
		delete(existing, t.Name)
		existing[converted] = true
	}
	return res, nil
}
