package source

// Legado rule engine. It parses the rule syntax used by 开源阅读 3.0 and
// evaluates it against an HTML or JSON response.
//
// Supported forms:
//   - JSOUP default: class.foo.0@tag.a@href, id.x@text, tag.div, children
//   - Index/range:   class.foo.0, tag.li[-1], tag.li[!0], tag.li[1:3]
//   - CSS:           @css:.name>a@text   (via cascadia)
//   - XPath:         @XPath://div/text() or //div/a/@href
//   - JSONPath:      @json:$.data[*] or $.title
//   - JavaScript:    @js:code, rule@js:code, <js>code</js>  (see jsrule.go)
//   - Templates:     {{key}}, {{page}}, {{baseUrl}}, {{java.encodeURI(key)}}
//   - Regex all:     :pattern (capture groups become $1,$2 on list items)
//   - Regex filter:  ##pattern##replacement (purify/only-one)
//   - Connectors:    && (concat), || (first non-empty), %% (interleave)

import (
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"

	"github.com/andybalholm/cascadia"
	"github.com/antchfx/htmlquery"
	"github.com/tidwall/gjson"
	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

// ruleResult is the normalized output of a rule evaluation. A single rule can
// produce several values (e.g. a book list); callers pick what they need.
type ruleResult []string

func (r ruleResult) first() string {
	if len(r) > 0 {
		return r[0]
	}
	return ""
}

func (r ruleResult) joined(sep string) string {
	return strings.Join([]string(r), sep)
}

// nonEmpty drops the empty values a rule may produce, keeping order.
func (r ruleResult) nonEmpty() ruleResult {
	out := make(ruleResult, 0, len(r))
	for _, value := range r {
		if strings.TrimSpace(value) != "" {
			out = append(out, value)
		}
	}
	return out
}

// parseRegexSuffix splits "base##pattern##replacement" into its parts. The
// replacement may be omitted (second ##); a trailing ### marks "only one".
func parseRegexSuffix(raw string) (base, pattern, replacement string, onlyOne bool) {
	idx := strings.Index(raw, "##")
	if idx < 0 {
		return raw, "", "", false
	}
	base = raw[:idx]
	rest := raw[idx+2:]
	onlyOne = strings.HasSuffix(rest, "###")
	if onlyOne {
		rest = strings.TrimSuffix(rest, "###")
	}
	parts := strings.SplitN(rest, "##", 2)
	pattern = parts[0]
	if len(parts) == 2 {
		replacement = parts[1]
	}
	return base, pattern, replacement, onlyOne
}

func applyRegexFilter(values ruleResult, pattern, replacement string, onlyOne bool) ruleResult {
	if pattern == "" {
		return values
	}
	re, err := regexp.Compile(pattern)
	if err != nil {
		return values
	}
	result := make(ruleResult, 0, len(values))
	for _, value := range values {
		if onlyOne {
			match := re.FindStringSubmatch(value)
			if match == nil {
				continue
			}
			expanded := expandGroups(replacement, match)
			result = append(result, expanded)
			continue
		}
		result = append(result, re.ReplaceAllString(value, replacement))
	}
	return result
}

// expandGroups expands $1..$n from a regex match, with literal $ otherwise.
func expandGroups(replacement string, match []string) string {
	var b strings.Builder
	for i := 0; i < len(replacement); i++ {
		if replacement[i] != '$' || i+1 >= len(replacement) {
			b.WriteByte(replacement[i])
			continue
		}
		i++
		if replacement[i] >= '0' && replacement[i] <= '9' {
			index := int(replacement[i] - '0')
			if index < len(match) {
				b.WriteString(match[index])
			}
			continue
		}
		b.WriteByte('$')
		b.WriteByte(replacement[i])
	}
	return b.String()
}

// splitConnector splits a rule on the first connector outside of ()/[] and
// returns the connector and its parts. An empty connector means no split.
func splitConnector(raw string) (connector string, parts []string) {
	depth := 0
	for i := 0; i < len(raw); i++ {
		switch raw[i] {
		case '(', '[':
			depth++
		case ')', ']':
			if depth > 0 {
				depth--
			}
		case '&':
			if depth == 0 && i+1 < len(raw) && raw[i+1] == '&' {
				return "&&", splitAll(raw, "&&")
			}
		case '|':
			if depth == 0 && i+1 < len(raw) && raw[i+1] == '|' {
				return "||", splitAll(raw, "||")
			}
		case '%':
			if depth == 0 && i+1 < len(raw) && raw[i+1] == '%' {
				return "%%", splitAll(raw, "%%")
			}
		}
	}
	return "", []string{raw}
}

func splitAll(raw, connector string) []string {
	parts := strings.Split(raw, connector)
	result := make([]string, 0, len(parts))
	for _, part := range parts {
		if trimmed := strings.TrimSpace(part); trimmed != "" {
			result = append(result, trimmed)
		}
	}
	return result
}

// evalContext holds the response being queried. Exactly one of doc/jsonSource
// is normally populated; htmlRoot is the parsed node for CSS/XPath/JSOUP.
type evalContext struct {
	raw        string
	htmlRoot   *html.Node
	jsonSource string
	baseURL    string
	// host carries the source and book a JavaScript rule may need. It is nil
	// for plain parsing, in which case only script-free rules work.
	host *jsEnv
}

func newEvalContext(contentType, raw, baseURL string) *evalContext {
	ctx := &evalContext{raw: raw, baseURL: baseURL}
	// Some sites prefix their pages with a UTF-8 BOM. It is not whitespace, so
	// a plain TrimSpace leaves it in front of "<!DOCTYPE"; the document then
	// fails the "looks like HTML" check below and *every* rule returns empty.
	trimmed := strings.TrimSpace(TrimTitleNoise(raw))
	lowerType := strings.ToLower(contentType)
	if strings.Contains(lowerType, "json") || (trimmed != "" && (trimmed[0] == '{' || trimmed[0] == '[')) {
		ctx.jsonSource = raw
		return ctx
	}
	if trimmed != "" && (strings.HasPrefix(strings.ToLower(trimmed), "<!doctype") || strings.HasPrefix(trimmed, "<")) {
		if doc, err := parseRuleHTML(raw); err == nil {
			ctx.htmlRoot = doc
		}
	}
	return ctx
}

// parseRuleHTML parses a full page, or an HTML *fragment* produced by a
// bookList rule. html.Parse on a fragment such as "<tr><td>…</td></tr>" drops
// the table cells because <tr> is not valid at document level; every per-item
// rule then returned nothing and the discover category looked empty. Fragments
// are parsed with a matching context element so Jsoup-style chains still see
// the real markup.
func parseRuleHTML(raw string) (*html.Node, error) {
	lower := strings.ToLower(strings.TrimSpace(raw))
	if strings.HasPrefix(lower, "<!doctype") || strings.HasPrefix(lower, "<html") {
		return html.Parse(strings.NewReader(raw))
	}
	contextTag := "div"
	switch {
	case strings.HasPrefix(lower, "<tr"):
		contextTag = "tbody"
	case strings.HasPrefix(lower, "<td"), strings.HasPrefix(lower, "<th"):
		contextTag = "tr"
	case strings.HasPrefix(lower, "<tbody"), strings.HasPrefix(lower, "<thead"), strings.HasPrefix(lower, "<tfoot"):
		contextTag = "table"
	case strings.HasPrefix(lower, "<li"):
		contextTag = "ul"
	case strings.HasPrefix(lower, "<option"):
		contextTag = "select"
	}
	contextNode := &html.Node{
		Type:     html.ElementNode,
		Data:     contextTag,
		DataAtom: atom.Lookup([]byte(contextTag)),
	}
	nodes, err := html.ParseFragment(strings.NewReader(raw), contextNode)
	if err != nil {
		return html.Parse(strings.NewReader(raw))
	}
	root := &html.Node{Type: html.ElementNode, Data: "div", DataAtom: atom.Div}
	for _, node := range nodes {
		root.AppendChild(node)
	}
	return root, nil
}

// queryRule evaluates a full Legado rule (including connectors and regex
// filters) against the response context.
func queryRule(raw string, ctx *evalContext) ruleResult {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	// JavaScript segments first: their code may itself contain {{…}}, which is
	// only expanded once the code has been isolated from the enclosing rule.
	if rule, ok := splitJSRule(raw); ok {
		return runJSRuleStep(ctx, rule)
	}
	// A rule made of {{…}} expressions (optionally mixed with literal text) is a
	// template, not a selector — Legado sources use it for composed fields.
	if strings.Contains(raw, "{{") {
		expanded := strings.TrimSpace(expandTemplatesInJS(raw, ctx))
		if expanded == "" {
			return nil
		}
		return ruleResult{expanded}
	}
	base, pattern, replacement, onlyOne := parseRegexSuffix(raw)
	connector, parts := splitConnector(base)
	var result ruleResult
	switch connector {
	case "&&":
		for _, part := range parts {
			result = append(result, queryRule(part, ctx)...)
		}
	case "||":
		for _, part := range parts {
			if candidate := queryRule(part, ctx); len(candidate) > 0 {
				return applyRegexFilter(candidate, pattern, replacement, onlyOne)
			}
		}
		return nil
	case "%%":
		lists := make([]ruleResult, 0, len(parts))
		for _, part := range parts {
			lists = append(lists, queryRule(part, ctx))
		}
		maxLen := 0
		for _, list := range lists {
			if len(list) > maxLen {
				maxLen = len(list)
			}
		}
		for i := 0; i < maxLen; i++ {
			for _, list := range lists {
				if i < len(list) {
					result = append(result, list[i])
				}
			}
		}
	default:
		result = querySingle(base, ctx)
	}
	return applyRegexFilter(result, pattern, replacement, onlyOne)
}

func querySingle(rule string, ctx *evalContext) ruleResult {
	rule = strings.TrimSpace(rule)
	if rule == "" {
		return nil
	}
	lower := strings.ToLower(rule)
	switch {
	case strings.HasPrefix(lower, "@css:"):
		return queryCSS(strings.TrimSpace(rule[len("@css:"):]), ctx)
	case strings.HasPrefix(lower, "@xpath:"):
		return queryXPath(strings.TrimSpace(rule[len("@xpath:"):]), ctx)
	case strings.HasPrefix(rule, "//") || strings.HasPrefix(rule, ".//"):
		return queryXPath(rule, ctx)
	case strings.HasPrefix(lower, "@json:"):
		return queryJSONPath(strings.TrimSpace(rule[len("@json:"):]), ctx)
	case strings.HasPrefix(rule, "$.") || strings.HasPrefix(rule, "$[") || strings.HasPrefix(rule, "$.."):
		return queryJSONPath(rule, ctx)
	case strings.HasPrefix(rule, ":"):
		return queryRegexAll(rule[1:], ctx)
	default:
		return queryDefault(rule, ctx)
	}
}

func queryCSS(rule string, ctx *evalContext) ruleResult {
	// A CSS rule can end with @text/@html/@href/... to pick content.
	selector, getter := splitAttributeStep(rule)
	if ctx.htmlRoot == nil {
		return nil
	}
	// Jsoup accepts unquoted attribute values such as [property=og:image];
	// cascadia rejects any value containing ':' or '|', so those rules used to
	// return nothing at all.
	compiled, err := cascadia.Compile(quoteAttributeValues(selector))
	if err != nil || compiled == nil {
		return nil
	}
	nodes := cascadia.QueryAll(ctx.htmlRoot, compiled)
	result := make(ruleResult, 0, len(nodes))
	for _, node := range nodes {
		result = append(result, nodeContent(node, getter))
	}
	return pruneEmptyAttributeValues(result, getter)
}

// pruneEmptyAttributeValues drops the empty slots an attribute getter leaves
// behind. A step such as "tag.a@text.下一页@href" matches both the wrapping
// <span> and the <a> inside it; the span has no href, and keeping its empty
// value made "the first value" empty, hiding the real link — which is how a
// paginated chapter looked truncated.
func pruneEmptyAttributeValues(values ruleResult, getter string) ruleResult {
	switch strings.ToLower(getter) {
	case "text", "owntext", "textnodes", "html", "all":
		return values
	default:
		// Any attribute getter: an element without that attribute yields an
		// empty slot, and ruleResult.first() would otherwise stop at it.
	}
	pruned := make(ruleResult, 0, len(values))
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			pruned = append(pruned, value)
		}
	}
	return pruned
}

// splitAttributeStep separates "selector@getter" from a CSS/XPath rule.
func splitAttributeStep(rule string) (selector, getter string) {
	idx := strings.LastIndex(rule, "@")
	if idx <= 0 {
		return rule, "html"
	}
	candidate := rule[idx+1:]
	// Same getter set as the JSOUP engine: a CSS rule may end in any attribute
	// (@css:a[title]@title, @css:img@data-original), not just href/src.
	if isContentGetter(candidate) {
		return rule[:idx], strings.ToLower(candidate)
	}
	return rule, "html"
}

func queryXPath(rule string, ctx *evalContext) ruleResult {
	if ctx.htmlRoot == nil {
		return nil
	}
	// htmlquery accepts XPath 1.0 against an html.Node tree.
	nodes, err := htmlquery.QueryAll(ctx.htmlRoot, rule)
	if err != nil {
		return nil
	}
	// An attribute selection (//a/@href) is returned as synthetic nodes whose
	// Data is the attribute name and whose first child holds the value.
	attributePath := regexp.MustCompile(`/@[A-Za-z_:][\w:.-]*$`).MatchString(rule)
	result := make(ruleResult, 0, len(nodes))
	for _, node := range nodes {
		if attributePath {
			value := ""
			if child := node.FirstChild; child != nil {
				value = child.Data
			}
			result = append(result, value)
			continue
		}
		result = append(result, nodeContent(node, "html"))
	}
	if attributePath {
		return pruneEmptyAttributeValues(result, "href")
	}
	return result
}

func queryJSONPath(rule string, ctx *evalContext) ruleResult {
	if ctx.jsonSource == "" {
		return nil
	}
	path := strings.TrimPrefix(rule, "@json:")
	// Recursive descent ($..books[*]) is common in JSON-based discover lists:
	// the array lives under an unpredictable wrapper such as "result" or
	// "data". gjson has no ".." operator, so walk the tree instead.
	if strings.HasPrefix(path, "$..") {
		tail := strings.TrimPrefix(path, "$..")
		wildcard := strings.Contains(tail, "[*]") || strings.HasSuffix(tail, ".*")
		key := tail
		if idx := strings.IndexAny(tail, "["); idx >= 0 {
			key = tail[:idx]
		}
		key = strings.TrimSuffix(strings.TrimSuffix(key, ".*"), ".")
		if key != "" {
			return recursiveJSONKey(ctx.jsonSource, key, wildcard)
		}
	}
	// Legado uses goessner JSONPath ($.a[*].b); gjson uses (#) for wildcard
	// and does not accept a leading "$.". Normalize both forms.
	path = strings.ReplaceAll(path, "[*]", ".#")
	path = strings.ReplaceAll(path, ".*", ".#")
	path = strings.TrimPrefix(path, "$.")
	path = strings.TrimPrefix(path, "$")
	path = strings.TrimPrefix(path, ".")
	parsed := gjson.Parse(ctx.jsonSource)
	value := parsed.Get(path)
	if !value.Exists() {
		return nil
	}
	result := ruleResult{}
	if value.IsArray() {
		for _, item := range value.Array() {
			result = append(result, jsonValueString(item))
		}
		return result
	}
	result = append(result, jsonValueString(value))
	return result
}

// recursiveJSONKey finds every occurrence of key anywhere in the JSON tree.
// With wildcard=true the value is expected to be an array and each element is
// returned separately, which is what a bookList rule needs.
func recursiveJSONKey(raw, key string, wildcard bool) ruleResult {
	root := gjson.Parse(raw)
	result := ruleResult{}
	var walk func(gjson.Result)
	walk = func(node gjson.Result) {
		node.ForEach(func(field, value gjson.Result) bool {
			if field.String() == key {
				if wildcard && value.IsArray() {
					for _, item := range value.Array() {
						result = append(result, jsonValueString(item))
					}
				} else {
					result = append(result, jsonValueString(value))
				}
			}
			if value.IsObject() || value.IsArray() {
				walk(value)
			}
			return true
		})
	}
	walk(root)
	return result
}

func jsonValueString(value gjson.Result) string {
	switch {
	case value.IsObject(), value.IsArray():
		return value.Raw
	case value.Type == gjson.True || value.Type == gjson.False:
		return value.Raw
	default:
		return value.String()
	}
}

func queryRegexAll(pattern string, ctx *evalContext) ruleResult {
	re, err := regexp.Compile(pattern)
	if err != nil {
		return nil
	}
	matches := re.FindAllStringSubmatch(ctx.raw, -1)
	result := make(ruleResult, 0, len(matches))
	for _, match := range matches {
		if len(match) > 1 {
			// Sub-rules like $1/$2 resolve against the capture groups.
			result = append(result, strings.Join(match[1:], ""))
		} else if len(match) == 1 {
			result = append(result, match[0])
		}
	}
	return result
}

// queryDefault implements the JSOUP "default" rule syntax, e.g.
// class.odd.0@tag.a@href or id.content@html.
func queryDefault(rule string, ctx *evalContext) ruleResult {
	steps := strings.Split(rule, "@")
	// The final step may be a content getter (text/html/href/src/...).
	getter := "html"
	if len(steps) > 1 && isContentGetter(steps[len(steps)-1]) {
		getter = strings.ToLower(steps[len(steps)-1])
		steps = steps[:len(steps)-1]
	}
	if len(steps) == 0 {
		return nil
	}
	// Start with the document root; walk each selector step.
	nodes := []*html.Node{}
	if ctx.htmlRoot != nil {
		nodes = append(nodes, ctx.htmlRoot)
	}
	for _, step := range steps {
		step = strings.TrimSpace(step)
		if step == "" {
			continue
		}
		// "text.下一页" selects the element carrying that label. It has to match
		// the current node itself, not only its descendants: a step chain like
		// "class.prenext@tag.a@text.下一页@href" starts from the <a> elements,
		// and the label lives in their own text.
		if needle, ok := textStepNeedle(step); ok {
			nodes = collectTextMatches(nodes, needle)
			if len(nodes) == 0 {
				return nil
			}
			continue
		}
		// "children" means the direct child elements of the current nodes, which a
		// CSS selector cannot express for an arbitrary node.
		if strings.EqualFold(step, "children") {
			next := make([]*html.Node, 0, len(nodes))
			for _, node := range nodes {
				for child := node.FirstChild; child != nil; child = child.NextSibling {
					if child.Type == html.ElementNode {
						next = append(next, child)
					}
				}
			}
			nodes = next
			if len(nodes) == 0 {
				return nil
			}
			continue
		}
		// An index picks an element out of the *matched list* (Legado: "第N个
		// 元素"), not the Nth sibling. Compiling it to :nth-of-type matched every
		// second <span> on the page instead of the second span of this block,
		// which quietly returned the wrong author or summary for 295 rules in
		// the shipped sources.
		base, spec, hasIndex := splitIndexStep(step)
		if hasIndex && strings.TrimSpace(base) == "" {
			nodes = selectIndexedNodes(nodes, spec)
			if len(nodes) == 0 {
				return nil
			}
			continue
		}
		selector, err := defaultStepSelector(base)
		if err != nil {
			return nil
		}
		next := []*html.Node{}
		for _, node := range nodes {
			next = append(next, cascadia.QueryAll(node, selector)...)
		}
		if hasIndex {
			next = selectIndexedNodes(next, spec)
		}
		nodes = next
		if len(nodes) == 0 {
			return nil
		}
	}
	result := make(ruleResult, 0, len(nodes))
	for _, node := range nodes {
		result = append(result, nodeContent(node, getter))
	}
	return pruneEmptyAttributeValues(result, getter)
}

// textStepNeedle reports whether a JSOUP step is the "text.SUBSTRING" form and
// returns the substring to look for.
func textStepNeedle(step string) (string, bool) {
	if len(step) <= len("text.") || !strings.EqualFold(step[:len("text.")], "text.") {
		return "", false
	}
	needle := strings.TrimSpace(step[len("text."):])
	if needle == "" {
		return "", false
	}
	return needle, true
}

// collectTextMatches returns every element in the given subtrees (including the
// node itself) whose text contains needle, in document order.
func collectTextMatches(nodes []*html.Node, needle string) []*html.Node {
	var matched []*html.Node
	var walk func(*html.Node)
	walk = func(node *html.Node) {
		if node.Type == html.ElementNode && strings.Contains(textContent(node), needle) {
			matched = append(matched, node)
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			if child.Type == html.ElementNode {
				walk(child)
			}
		}
	}
	for _, node := range nodes {
		walk(node)
	}
	return matched
}

// attributeGetterPattern matches a bare attribute name after "@". Legado's
// rule syntax allows any Jsoup attribute here, not just href/src.
var attributeGetterPattern = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9_:\-]*$`)

// htmlElementSteps are pure-word element selectors that may legitimately be
// the last step of a JSOUP chain (e.g. "div.item@span"). They must not be
// mistaken for attribute getters. Words that are also commonly read as
// attributes (title, content, class, …) are intentionally kept as getters.
var htmlElementSteps = map[string]bool{
	"a": true, "abbr": true, "article": true, "aside": true, "b": true,
	"body": true, "br": true, "button": true, "div": true, "dl": true,
	"dt": true, "dd": true, "em": true, "form": true, "h1": true,
	"h2": true, "h3": true, "h4": true, "h5": true, "h6": true,
	"head": true, "header": true, "i": true, "iframe": true, "img": true,
	"input": true, "label": true, "li": true, "link": true, "main": true,
	"meta": true, "nav": true, "ol": true, "p": true, "pre": true,
	"script": true, "section": true, "select": true, "small": true,
	"span": true, "strong": true, "table": true, "tbody": true,
	"td": true, "th": true, "tr": true, "textarea": true, "time": true,
	"u": true, "ul": true, "video": true,
}

func isContentGetter(step string) bool {
	s := strings.ToLower(strings.TrimSpace(step))
	switch s {
	case "text", "textnodes", "owntext", "html", "all", "href", "src", "content", "value":
		return true
	case "children": // traversal step, not a getter
		return false
	}
	if !attributeGetterPattern.MatchString(s) {
		return false
	}
	// A bare element name at the end of a chain is still a selector step.
	if htmlElementSteps[s] {
		return false
	}
	return true
}

// defaultStepSelector converts a JSOUP default step (already stripped of any
// trailing index) into a CSS selector. Supported: class.NAME, id.NAME,
// tag.NAME, text.SUBSTRING, and plain CSS.
func defaultStepSelector(step string) (cascadia.Selector, error) {
	step = strings.TrimSpace(step)
	if step == "" {
		return nil, fmt.Errorf("empty default rule step")
	}
	parts := strings.Split(step, ".")
	kind := parts[0]
	name := ""
	if len(parts) > 1 {
		name = parts[1]
	}
	var selector string
	switch strings.ToLower(kind) {
	case "class":
		// Legado delegates to Jsoup's getElementsByClass, where "des bb" means
		// "has both classes" (e.g. class.des bb@tag.p@text). Emitting ".des bb"
		// instead would silently match a descendant element and return nothing.
		names := strings.Fields(name)
		if len(names) == 0 {
			return nil, fmt.Errorf("invalid default rule step %q", step)
		}
		classParts := make([]string, 0, len(names))
		for _, className := range names {
			classParts = append(classParts, "."+className)
		}
		selector = strings.Join(classParts, "")
	case "id":
		selector = "#" + name
	case "tag":
		selector = name
	case "text":
		// Match nodes containing the substring via :contains (cascadia supports it).
		selector = fmt.Sprintf("*:contains(%s)", name)
	default:
		// Bare selector: treat the whole step as CSS.
		selector = quoteAttributeValues(step)
	}
	compiled, err := cascadia.Compile(selector)
	if err != nil || compiled == nil {
		return nil, fmt.Errorf("invalid default rule step %q", step)
	}
	return compiled, nil
}

// indexSpec is the element selector Legado allows at the end of a default rule
// step: ".2", "[2]", "[-1]" (last), "[!2]" (all but 2), "[0,2]" (list) and
// "[1:5]" / "[1:9:2]" (slice, negative bounds allowed).
type indexSpec struct {
	indexes []int // absolute or negative positions, one of them selected
	negate  bool  // [!n]: keep everything except indexes
	isRange bool
	from    int
	to      int // exclusive
	stride  int
	hasFrom bool
	hasTo   bool
}

var trailingIndexBracket = regexp.MustCompile(`\[([^\[\]]*)\]$`)

// trailingExcludeIndex matches "li!0" / "dd!-1": drop that position from the
// matched list. Sources use it to skip a table header row.
var trailingExcludeIndex = regexp.MustCompile(`!(-?\d+)$`)

// splitIndexStep separates a default step into its selector and index part.
func splitIndexStep(step string) (string, indexSpec, bool) {
	step = strings.TrimSpace(step)
	if match := trailingIndexBracket.FindStringSubmatch(step); match != nil {
		if spec, ok := parseIndexSpec(match[1]); ok {
			return strings.TrimSpace(step[:len(step)-len(match[0])]), spec, true
		}
		return step, indexSpec{}, false
	}
	if match := trailingExcludeIndex.FindStringSubmatch(step); match != nil {
		if position, err := strconv.Atoi(match[1]); err == nil {
			return strings.TrimSpace(step[:len(step)-len(match[0])]),
				indexSpec{indexes: []int{position}, negate: true}, true
		}
	}
	if dot := strings.LastIndex(step, "."); dot > 0 {
		if position, err := strconv.Atoi(step[dot+1:]); err == nil {
			return step[:dot], indexSpec{indexes: []int{position}}, true
		}
	}
	// A whole step that is just a number ("class.list@0") selects from the
	// current node list.
	if position, err := strconv.Atoi(step); err == nil {
		return "", indexSpec{indexes: []int{position}}, true
	}
	return step, indexSpec{}, false
}

func parseIndexSpec(raw string) (indexSpec, bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return indexSpec{}, false
	}
	spec := indexSpec{}
	if strings.HasPrefix(raw, "!") {
		spec.negate = true
		raw = strings.TrimSpace(raw[1:])
	}
	if strings.Contains(raw, ":") {
		fields := strings.Split(raw, ":")
		if len(fields) != 2 && len(fields) != 3 {
			return indexSpec{}, false
		}
		spec.isRange = true
		spec.stride = 1
		for i, field := range fields {
			field = strings.TrimSpace(field)
			if field == "" {
				// An omitted bound is "from the start" / "to the end" (or the
				// mirrors of those for a negative stride); resolve it later,
				// once the list length is known.
				continue
			}
			number, err := strconv.Atoi(field)
			if err != nil {
				return indexSpec{}, false
			}
			switch i {
			case 0:
				spec.from, spec.hasFrom = number, true
			case 1:
				spec.to, spec.hasTo = number, true
			case 2:
				spec.stride = number
			}
		}
		if spec.stride == 0 {
			return indexSpec{}, false
		}
		return spec, true
	}
	for _, field := range strings.Split(raw, ",") {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		position, err := strconv.Atoi(field)
		if err != nil {
			return indexSpec{}, false
		}
		spec.indexes = append(spec.indexes, position)
	}
	if len(spec.indexes) == 0 {
		return indexSpec{}, false
	}
	return spec, true
}

// selectIndexedNodes applies the index spec to a matched node list.
func selectIndexedNodes(nodes []*html.Node, spec indexSpec) []*html.Node {
	positions := spec.selectPositions(len(nodes))
	selected := make([]*html.Node, 0, len(positions))
	for _, position := range positions {
		selected = append(selected, nodes[position])
	}
	return selected
}

// selectPositions resolves the spec against a list of the given length.
func (s indexSpec) selectPositions(length int) []int {
	normalize := func(value int) (int, bool) {
		if value < 0 {
			value += length
		}
		if value < 0 || value >= length {
			return 0, false
		}
		return value, true
	}
	var positions []int
	if s.isRange {
		from := s.from
		switch {
		case !s.hasFrom && s.stride < 0:
			from = length - 1
		case !s.hasFrom:
			from = 0
		case from < 0:
			from += length
		}
		to := s.to
		switch {
		case !s.hasTo && s.stride < 0:
			to = -1
		case !s.hasTo:
			to = length
		case to < 0:
			to += length
		}
		if s.stride > 0 {
			if from < 0 {
				from = 0
			}
			if from > length {
				from = length
			}
			if to < 0 {
				to = 0
			}
			if to > length {
				to = length
			}
			for i := from; i < to; i += s.stride {
				positions = append(positions, i)
			}
		} else {
			if from > length-1 {
				from = length - 1
			}
			if to < -1 {
				to = -1
			}
			for i := from; i > to && i >= 0; i += s.stride {
				positions = append(positions, i)
			}
		}
	} else {
		for _, value := range s.indexes {
			if position, ok := normalize(value); ok {
				positions = append(positions, position)
			}
		}
	}
	if !s.negate {
		return positions
	}
	excluded := make(map[int]struct{}, len(positions))
	for _, position := range positions {
		excluded[position] = struct{}{}
	}
	kept := make([]int, 0, length-len(positions))
	for i := 0; i < length; i++ {
		if _, found := excluded[i]; !found {
			kept = append(kept, i)
		}
	}
	return kept
}

func nodeContent(node *html.Node, getter string) string {
	switch strings.ToLower(getter) {
	case "text":
		return strings.TrimSpace(textContent(node))
	case "owntext":
		var b strings.Builder
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			if child.Type == html.TextNode {
				b.WriteString(child.Data)
			}
		}
		return strings.TrimSpace(b.String())
	case "textnodes":
		var parts []string
		var walk func(*html.Node)
		walk = func(n *html.Node) {
			if n.Type == html.TextNode {
				if trimmed := strings.TrimSpace(n.Data); trimmed != "" {
					parts = append(parts, trimmed)
				}
			}
			for child := n.FirstChild; child != nil; child = child.NextSibling {
				walk(child)
			}
		}
		walk(node)
		return strings.Join(parts, "\n")
	case "html", "all":
		return renderNode(node)
	case "href", "src", "content", "value":
		attr := strings.ToLower(getter)
		for _, a := range node.Attr {
			if strings.EqualFold(a.Key, attr) {
				return strings.TrimSpace(a.Val)
			}
		}
		return ""
	default:
		// Legado lets a rule end in *any* attribute name (@title,
		// @data-original, @alt, @poster…). Unknown getters used to fall back to
		// the element's text, so a book list whose titles came from a[title]
		// produced zero books and the discover page looked broken.
		for _, a := range node.Attr {
			if strings.EqualFold(a.Key, getter) {
				return strings.TrimSpace(a.Val)
			}
		}
		return strings.TrimSpace(textContent(node))
	}
}

func textContent(node *html.Node) string {
	if node == nil {
		return ""
	}
	if node.Type == html.TextNode {
		return node.Data
	}
	var b strings.Builder
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		b.WriteString(textContent(child))
	}
	return b.String()
}

func renderNode(node *html.Node) string {
	if node == nil {
		return ""
	}
	var b strings.Builder
	if err := html.Render(&b, node); err != nil {
		return ""
	}
	return b.String()
}

// resolveURL makes a relative reference absolute against the source base.
func resolveURL(base, ref string) string {
	ref = strings.TrimSpace(ref)
	if ref == "" {
		return ""
	}
	if strings.HasPrefix(ref, "http://") || strings.HasPrefix(ref, "https://") {
		return ref
	}
	baseURL, err := url.Parse(base)
	if err != nil {
		return ref
	}
	refURL, err := url.Parse(ref)
	if err != nil {
		return ref
	}
	return baseURL.ResolveReference(refURL).String()
}

// templateExpression matches a {{...}} placeholder inside a URL or body.
var templateExpression = regexp.MustCompile(`\{\{([^{}]*)\}\}`)

// pageArithmetic matches {{page-1}} / {{page+2}} / {{java.page-1}}. Sources use
// it to build zero-based paging URLs, e.g. "result/index.php?page={{page-1}}".
var pageArithmetic = regexp.MustCompile(`(?i)^(?:java\.)?page\s*([+-])\s*(\d+)$`)

// fillTemplate expands the placeholders Legado allows in URLs and request
// bodies. Besides {{key}}/{{page}} sources routinely write the Java wrappers
// ({{java.encodeURI(key)}}) and {{baseUrl}}; leaving those literal produced a
// request URL that no site could answer, which read as "this source is broken".
func fillTemplate(raw, query string, page int) string {
	return fillTemplateWithBase(raw, query, page, "")
}

// pageAlternativeExpression matches Legado's "<firstPage,otherPages>" URL
// segment, e.g. "/nav/xuanhuan<,_{{page}}>.html": page 1 is
// "/nav/xuanhuan.html", page 2 is "/nav/xuanhuan_2.html". Leaving the angle
// brackets in the URL made those discover categories answer 404 on every page.
var pageAlternativeExpression = regexp.MustCompile(`<([^<>,]*),([^<>,]*)>`)

// expandPageAlternatives picks the first-page or later-page branch before the
// remaining {{page}} placeholders are filled. Only segments that actually
// contain a template are touched, so JS comparisons and <js> blocks survive.
func expandPageAlternatives(raw string, page int) string {
	if !strings.Contains(raw, "<") || !strings.Contains(raw, "{{") {
		return raw
	}
	return pageAlternativeExpression.ReplaceAllStringFunc(raw, func(match string) string {
		parts := pageAlternativeExpression.FindStringSubmatch(match)
		if len(parts) != 3 || !strings.Contains(parts[1]+parts[2], "{{") {
			return match
		}
		if len(match) > 80 || strings.ContainsAny(match, " \t\n") {
			return match
		}
		if page <= 1 {
			return parts[1]
		}
		return parts[2]
	})
}

// fillTemplateWithBase is fillTemplate plus the source's own base URL.
func fillTemplateWithBase(raw, query string, page int, baseURL string) string {
	if raw == "" || !strings.Contains(raw, "{{") {
		return raw
	}
	raw = expandPageAlternatives(raw, page)
	return templateExpression.ReplaceAllStringFunc(raw, func(expression string) string {
		inner := strings.TrimSpace(expression[2 : len(expression)-2])
		switch {
		case inner == "key":
			return url.QueryEscape(query)
		case inner == "page":
			return strconv.Itoa(page)
		case inner == "baseUrl":
			return strings.TrimRight(baseURL, "/")
		case strings.EqualFold(inner, "java.encodeURI(key)"):
			return url.QueryEscape(query)
		case strings.EqualFold(inner, "java.encodeURIComponent(key)"):
			return strings.ReplaceAll(url.QueryEscape(query), "+", "%20")
		case strings.EqualFold(inner, "page+1"), strings.EqualFold(inner, "java.page+1"):
			return strconv.Itoa(page + 1)
		default:
			if match := pageArithmetic.FindStringSubmatch(inner); match != nil {
				offset, err := strconv.Atoi(match[2])
				if err == nil {
					if match[1] == "-" {
						offset = -offset
					}
					return strconv.Itoa(page + offset)
				}
			}
			// Unknown expression (usually a JS call we cannot run): keep it
			// untouched so the caller still sees the original rule text.
			return expression
		}
	})
}
