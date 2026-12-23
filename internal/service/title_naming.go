package service

import (
	"log"
	"path"
	"regexp"
	"strings"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/textconv"
)

// CleanTitleByNamingRule 按书库级命名规则清洗书名（纯字符串处理，离线、无副作用）。
//
// 处理步骤（本子名字命名规则 ①②③）：
//   1. 取文件名主干（去目录、去扩展名）
//   2. 用 stripPrefixRegex 删除作者/社团等前缀（如 "[にゅう工房 (アサオミ志群)]"）
//   3. 用 stripSuffixRegex 删除翻译/修正等后缀（如 "[中國翻譯] [無修正]"）
//   4. 折叠空白，剩下的中间部分即书名（②）
//
// 规则未启用、正则非法或清洗结果为空时返回空串，调用方据此跳过改名。
func CleanTitleByNamingRule(filename string, rule *model.LibraryNamingRule) string {
	if rule == nil || !rule.Enabled {
		return ""
	}
	base := path.Base(strings.ReplaceAll(strings.TrimSpace(filename), "\\", "/"))
	if base == "" || base == "." || base == "/" {
		return ""
	}
	if ext := path.Ext(base); ext != "" {
		base = strings.TrimSuffix(base, ext)
	}
	return cleanTitleTextByNamingRule(base, rule)
}

// CleanTitleTextByNamingRule 对已经是书名的纯文本运行命名规则（不去目录、不去扩展名）。
// 有元数据的漫画以元数据标题作为规则输入，避免把标题里的小数点/卷号误当扩展名截掉。
func CleanTitleTextByNamingRule(title string, rule *model.LibraryNamingRule) string {
	if rule == nil || !rule.Enabled {
		return ""
	}
	return cleanTitleTextByNamingRule(strings.TrimSpace(title), rule)
}

func cleanTitleTextByNamingRule(base string, rule *model.LibraryNamingRule) string {
	// apply 返回 (结果, 是否成功)。正则非法时 ok=false，调用方直接放弃这本，
	// 绝不能用「没清洗过的原串」继续改名——那会把整库书名写成文件名。
	apply := func(pattern, s string) (string, bool) {
		pattern = strings.TrimSpace(pattern)
		if pattern == "" {
			return s, true
		}
		re, err := regexp.Compile(pattern)
		if err != nil {
			log.Printf("[title-naming] invalid regex %q: %v", pattern, err)
			return "", false
		}
		return re.ReplaceAllString(s, ""), true
	}

	var ok bool
	if base, ok = apply(rule.StripPrefixRegex, base); !ok {
		return ""
	}
	if base, ok = apply(rule.StripSuffixRegex, base); !ok {
		return ""
	}

	// 折叠多余空白（含全角空格）
	base = strings.TrimSpace(strings.Join(strings.Fields(strings.ReplaceAll(base, "\u3000", " ")), " "))
	if base == "" {
		return ""
	}
	return base
}

// ApplyTitleScriptToImports 对新入库的书名统一应用「书名繁简」配置（任务1）。
// 由扫描器在标题最终确定后、落库前调用；与扫描规则总开关无关，是入库基础能力。
func ApplyTitleScriptToImports(items []newComicRow) {
	mode := textconv.ParseMode(config.GetTitleScript())
	if mode == textconv.ModeOff || len(items) == 0 {
		return
	}
	for i := range items {
		t := strings.TrimSpace(items[i].Title)
		if t == "" {
			continue
		}
		if converted := textconv.Convert(t, mode); converted != "" {
			items[i].Title = converted
		}
	}
}

// ConvertTitleScript 按站点「书名繁简」配置转换标题字形。
// 与标签繁简（TagScript）完全独立：这里读 TitleScript，默认 off 不转换。
func ConvertTitleScript(title string) string {
	trimmed := strings.TrimSpace(title)
	if trimmed == "" {
		return title
	}
	mode := textconv.ParseMode(config.GetTitleScript())
	if mode == textconv.ModeOff {
		return trimmed
	}
	if converted := textconv.Convert(trimmed, mode); converted != "" {
		return converted
	}
	return trimmed
}

// TranslateTitleToChinese 用现有在线翻译引擎把书名译成中文（任务2④）。
// 已经是中文/无需翻译时原样返回；翻译失败（无可用引擎/网络错误）时返回原名并记日志，
// 绝不因翻译失败而破坏或清空书名。
func TranslateTitleToChinese(title string) string {
	trimmed := strings.TrimSpace(title)
	if trimmed == "" {
		return title
	}
	if !NeedsTranslation(trimmed, "zh-CN") {
		return trimmed
	}
	result, err := TranslateText(trimmed, "zh-CN", EngineLocal)
	if err != nil || result == nil {
		log.Printf("[title-naming] translate title %q failed: %v", trimmed, err)
		return trimmed
	}
	if translated := strings.TrimSpace(result.Text); translated != "" {
		return translated
	}
	return trimmed
}
