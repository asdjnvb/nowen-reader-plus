package source

// Book sites put their own chapter heading at the top of the body text:
//
//	<div class="con"><p>第1章 林动</p><p>“唔。”</p>…
//
// A few glue the heading onto the first sentence instead ("第1章 楔子 繁华过眼
// 开一季咔嚓……砰——"). The reader already prints the chapter title above the
// text, so that copy shows up as a stray paragraph in front of every chapter.
//
// CleanChapterBody removes it, together with the script/style junk some sources
// inject into the body ("window.fkp = \"d2luZG93…\""), so the reader gets the
// same layout no matter which source answered.

import (
	"regexp"
	"strings"
	"unicode"

	"golang.org/x/net/html"
)

// junkChapterElements are never part of the prose; they only carry tracking or
// styling instructions the reader cannot use.
var junkChapterElements = map[string]bool{
	"script":   true,
	"style":    true,
	"noscript": true,
	"iframe":   true,
}

// junkScriptText matches JS that leaked into the body as plain text because the
// source page closed its <script> tag in a way the parser treated as text.
var junkScriptText = regexp.MustCompile(`(?is)^\s*(?:window|document|var|let|const)\s*[\w$.[\]]+\s*=\s*(?:"[^"]*"|'[^']*')\s*;?\s*$`)

// leadingHeadingPattern recognises a line that is nothing but a chapter label,
// which is the duplicate heading even when the table of contents spelled the
// number differently ("第一章" vs "第1章").
var leadingHeadingPattern = regexp.MustCompile(`^\s*(?:第\s*[0-9零〇一二三四五六七八九十百千两]+\s*[章节回卷篇]|(?i:chapter)\s*\d+|[楔序]子|序章|引子|尾声|后记)\s*`)

// cleanContinuationPage tidies page 2..n of a chapter that is split over
// several URLs. Those pages usually repeat neither the heading nor the junk,
// but the "next page" navigation link ends up as a leading line ("下一页"),
// and some sites do repeat the heading, which would then sit in the middle of
// the paragraph stream.
func cleanContinuationPage(body string) string {
	trimmed := strings.TrimSpace(body)
	if trimmed == "" {
		return ""
	}
	if !strings.Contains(trimmed, "<") {
		return dropLeadingNavigation(trimmed)
	}
	root, ok := parseChapterRoot(trimmed)
	if !ok {
		return trimmed
	}
	dropJunkChapterNodes(root)
	for attempt := 0; attempt < 2; attempt++ {
		target := firstTextCarrier(root)
		if target == nil {
			break
		}
		text := strings.TrimSpace(textContent(target))
		if text == "" {
			break
		}
		if !isChapterHeadingLine(text, "") && !isNavigationLine(text) {
			break
		}
		if target.Parent != nil {
			target.Parent.RemoveChild(target)
		}
	}
	var builder strings.Builder
	for child := root.FirstChild; child != nil; child = child.NextSibling {
		builder.WriteString(renderNode(child))
	}
	return strings.TrimSpace(builder.String())
}

// dropLeadingNavigation removes the "下一页"/"本章未完" line that opens a
// continuation page in plain-text chapters.
func dropLeadingNavigation(body string) string {
	lines := strings.Split(body, "\n")
	for i, line := range lines {
		value := strings.TrimSpace(line)
		if value == "" {
			continue
		}
		if !isNavigationLine(value) {
			return strings.TrimSpace(strings.Join(lines[i:], "\n"))
		}
	}
	return ""
}

// navigationText lists the page-turn labels sources leave inside the text.
var navigationText = map[string]bool{
	"下一页": true, "下页": true, "下一章": true, "上一章": true, "上一页": true,
	"返回目录": true, "目录": true, "加入书签": true, "投推荐票": true,
	"本章未完，请点击下一页继续阅读": true, "本章未完，请点击下一页继续阅读全文": true,
	"本章未完，点击下一页继续阅读": true, "点击下一页继续阅读": true,
}

func isNavigationLine(text string) bool {
	value := strings.TrimSpace(text)
	value = strings.Trim(value, "【】[]《》()（）-—_ ")
	return navigationText[value]
}

// CleanChapterBody drops the duplicated chapter heading and the markup junk that
// sources prepend to a chapter. It never returns an empty body: if stripping
// would leave nothing readable the original text is kept.
func CleanChapterBody(body, title string) string {
	trimmed := strings.TrimSpace(body)
	if trimmed == "" {
		return body
	}
	if !strings.Contains(trimmed, "<") {
		return cleanPlainChapterBody(trimmed, title)
	}
	root, ok := parseChapterRoot(trimmed)
	if !ok {
		return body
	}
	dropJunkChapterNodes(root)
	dropChapterHeading(root, title)
	var builder strings.Builder
	for child := root.FirstChild; child != nil; child = child.NextSibling {
		builder.WriteString(renderNode(child))
	}
	result := strings.TrimSpace(builder.String())
	if result == "" {
		return body
	}
	return result
}

// parseChapterRoot parses the fragment inside a known wrapper so the cleaned
// children can be rendered back in order.
func parseChapterRoot(body string) (*html.Node, bool) {
	const marker = "wb-chapter-root"
	doc, err := html.Parse(strings.NewReader(`<div id="` + marker + `">` + body + `</div>`))
	if err != nil || doc == nil {
		return nil, false
	}
	root := findNodeByID(doc, marker)
	if root == nil {
		return nil, false
	}
	return root, true
}

func findNodeByID(node *html.Node, id string) *html.Node {
	if node.Type == html.ElementNode {
		for _, attr := range node.Attr {
			if attr.Key == "id" && attr.Val == id {
				return node
			}
		}
	}
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		if found := findNodeByID(child, id); found != nil {
			return found
		}
	}
	return nil
}

// dropJunkChapterNodes removes non-prose elements and the JS text that some
// sources append to the last paragraph.
func dropJunkChapterNodes(node *html.Node) {
	for child := node.FirstChild; child != nil; {
		next := child.NextSibling
		switch child.Type {
		case html.ElementNode:
			if junkChapterElements[strings.ToLower(child.Data)] {
				node.RemoveChild(child)
			} else {
				dropJunkChapterNodes(child)
			}
		case html.CommentNode:
			node.RemoveChild(child)
		case html.TextNode:
			if junkScriptText.MatchString(child.Data) || looksLikeEncodedBlob(child.Data) {
				node.RemoveChild(child)
			}
		}
		child = next
	}
}

// looksLikeEncodedBlob reports a long run of base64 characters, which is how
// obfuscated scripts end up in the body text. Prose never looks like this.
func looksLikeEncodedBlob(text string) bool {
	value := strings.TrimSpace(text)
	if len(value) < 80 || len(value) > 4096 {
		return false
	}
	for _, r := range value {
		switch {
		case r >= 'A' && r <= 'Z', r >= 'a' && r <= 'z', r >= '0' && r <= '9':
		case r == '+', r == '/', r == '=':
		default:
			return false
		}
	}
	return true
}

// dropChapterHeading removes the leading heading paragraph, repeating a few
// times because some sources emit it twice.
func dropChapterHeading(root *html.Node, title string) {
	for attempt := 0; attempt < 3; attempt++ {
		target := firstTextCarrier(root)
		if target == nil {
			return
		}
		if target.Type == html.TextNode {
			text := strings.TrimSpace(target.Data)
			if text == "" {
				return
			}
			if isChapterHeadingLine(text, title) {
				if target.Parent != nil {
					target.Parent.RemoveChild(target)
				}
				continue
			}
			if remainder, ok := trimHeadingPrefix(text, title); ok {
				target.Data = remainder
			}
			return
		}
		text := strings.TrimSpace(textContent(target))
		if text == "" {
			return
		}
		if isChapterHeadingLine(text, title) {
			if target.Parent != nil {
				target.Parent.RemoveChild(target)
			}
			continue
		}
		// "第1章 楔子 繁华过眼开一季咔嚓……砰——": the heading is glued to the
		// first sentence, so only the heading part is cut away.
		if remainder, ok := trimHeadingPrefix(text, title); ok {
			replaceNodeText(target, remainder)
		}
		return
	}
}

// firstTextCarrier finds the node that renders the first visible characters,
// descending through wrappers such as <div class="con">.
func firstTextCarrier(node *html.Node) *html.Node {
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		switch child.Type {
		case html.TextNode:
			if strings.TrimSpace(child.Data) != "" {
				return child
			}
		case html.ElementNode:
			if strings.TrimSpace(textContent(child)) == "" {
				continue
			}
			if isBlockWrapper(child) {
				if inner := firstTextCarrier(child); inner != nil {
					return inner
				}
			}
			return child
		}
	}
	return nil
}

// isBlockWrapper reports containers that only group paragraphs and carry no
// text of their own worth keeping as the "first line".
func isBlockWrapper(node *html.Node) bool {
	switch strings.ToLower(node.Data) {
	case "div", "section", "article", "main", "body", "td", "li":
		return true
	}
	return false
}

// replaceNodeText keeps the element (so its inline styling survives) but swaps
// its content for the trimmed text.
func replaceNodeText(node *html.Node, text string) {
	for child := node.FirstChild; child != nil; {
		next := child.NextSibling
		node.RemoveChild(child)
		child = next
	}
	node.AppendChild(&html.Node{Type: html.TextNode, Data: text})
}

// isChapterHeadingLine reports a paragraph that is only the chapter label.
func isChapterHeadingLine(text, title string) bool {
	key := chapterHeadingKey(text)
	if key == "" {
		return false
	}
	if title != "" && key == chapterHeadingKey(title) {
		return true
	}
	// The table of contents may spell the heading differently ("第一章 转折" in
	// the body, "第10章 完全不同的标题" in the list). A short line that opens
	// with a chapter label and stops before any sentence is still the duplicate
	// heading, never prose.
	if len([]rune(text)) > 40 {
		return false
	}
	loc := leadingHeadingPattern.FindStringIndex(text)
	if loc == nil || loc[0] != 0 {
		return false
	}
	rest := strings.TrimSpace(text[loc[1]:])
	return len([]rune(rest)) <= 24 && !strings.ContainsAny(rest, "。！？…；;!?")
}

// trimHeadingPrefix cuts the chapter title off the front of a paragraph that
// continues into prose. It returns false when the text does not start with the
// title (or when the title is all there was, which the caller already handled).
func trimHeadingPrefix(text, title string) (string, bool) {
	key := []rune(chapterHeadingKey(title))
	if len(key) < 2 {
		return "", false
	}
	runes := []rune(text)
	index := 0
	cut := 0
	inNumeral := false
	for i, r := range runes {
		if isHeadingSkipRune(r) {
			continue
		}
		if index >= len(key) {
			break
		}
		if isNumeralRune(r) {
			// A numeral run matches the single '0' the key holds for it, so
			// "第1章" and "第一章" compare equal.
			if !inNumeral {
				if key[index] != '0' {
					return "", false
				}
				index++
				inNumeral = true
			}
			cut = i + 1
			continue
		}
		inNumeral = false
		if unicode.ToLower(r) != key[index] {
			return "", false
		}
		index++
		cut = i + 1
	}
	if index < len(key) || cut == 0 {
		return "", false
	}
	remainder := strings.TrimLeftFunc(string(runes[cut:]), isHeadingSkipRune)
	remainder = strings.TrimSpace(remainder)
	if remainder == "" {
		return "", false
	}
	return remainder, true
}

// chapterHeadingKey normalises a heading for comparison: case, spacing,
// punctuation and invisible characters are ignored, and every run of numerals
// collapses to a single '0' so "第10章" and "第十章" are the same heading.
func chapterHeadingKey(text string) string {
	var builder strings.Builder
	inNumeral := false
	for _, r := range text {
		if isHeadingSkipRune(r) {
			inNumeral = false
			continue
		}
		if isNumeralRune(r) {
			if !inNumeral {
				builder.WriteRune('0')
				inNumeral = true
			}
			continue
		}
		inNumeral = false
		builder.WriteRune(unicode.ToLower(r))
	}
	return builder.String()
}

// isHeadingSkipRune reports characters that never distinguish one heading from
// another.
func isHeadingSkipRune(r rune) bool {
	return isTitleNoise(r) || unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r)
}

// isNumeralRune covers ASCII digits and the Chinese numerals sites use in
// chapter numbers.
func isNumeralRune(r rune) bool {
	if r >= '0' && r <= '9' {
		return true
	}
	return strings.ContainsRune("零〇一二三四五六七八九十百千万两", r)
}

// cleanPlainChapterBody handles chapters the source returned as text/plain.
func cleanPlainChapterBody(body, title string) string {
	lines := strings.Split(body, "\n")
	kept := make([]string, 0, len(lines))
	for _, line := range lines {
		// Some sources ship their obfuscated script as plain text, one line per
		// statement, right after the last paragraph.
		if junkScriptText.MatchString(line) || looksLikeEncodedBlob(line) {
			continue
		}
		kept = append(kept, line)
	}
	for i, line := range kept {
		value := strings.TrimSpace(line)
		if value == "" {
			continue
		}
		if isChapterHeadingLine(value, title) {
			return strings.TrimSpace(strings.Join(kept[i+1:], "\n"))
		}
		if remainder, ok := trimHeadingPrefix(value, title); ok {
			kept[i] = remainder
			return strings.TrimSpace(strings.Join(kept[i:], "\n"))
		}
		break
	}
	return strings.TrimSpace(strings.Join(kept, "\n"))
}
