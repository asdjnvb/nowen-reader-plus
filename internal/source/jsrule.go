package source

import (
	"context"
	"strings"
	"sync"
)

// jsRule is one JavaScript segment extracted from a Legado rule. Legado allows
// three shapes, all of which appear in real sources:
//
//	@js:<code>                 purely scripted field
//	<css rule>@js:<code>       the script transforms the rule's value
//	<js><code></js><rule>      the script produces the content the rule reads
type jsRule struct {
	prefix string // rule evaluated before the script, its value becomes `result`
	code   string // the script itself
	suffix string // rule or template applied to the script's output
}

// splitJSRule finds a JavaScript segment in a rule string. The earliest marker
// wins so "@js:" inside a trailing template stays part of the code.
func splitJSRule(raw string) (jsRule, bool) {
	lower := strings.ToLower(raw)
	atIndex := strings.Index(lower, "@js:")
	blockIndex := strings.Index(lower, "<js")

	switch {
	case atIndex >= 0 && (blockIndex < 0 || atIndex < blockIndex):
		return jsRule{
			prefix: strings.TrimSpace(raw[:atIndex]),
			code:   raw[atIndex+len("@js:"):],
		}, true
	case blockIndex >= 0:
		open := strings.Index(lower[blockIndex:], ">")
		if open < 0 {
			return jsRule{}, false
		}
		start := blockIndex + open + 1
		end := strings.Index(strings.ToLower(raw[start:]), "</js>")
		if end < 0 {
			return jsRule{
				prefix: strings.TrimSpace(raw[:blockIndex]),
				code:   raw[start:],
			}, true
		}
		return jsRule{
			prefix: strings.TrimSpace(raw[:blockIndex]),
			code:   raw[start : start+end],
			suffix: strings.TrimSpace(raw[start+end+len("</js>"):]),
		}, true
	default:
		return jsRule{}, false
	}
}

// runJSRuleStep evaluates one JavaScript segment. A rule with no prefix sees the
// whole page as `result`, which is what Legado does and what sources such as
// 书耽 rely on ("<js> decode(result) </js> $.data…").
func runJSRuleStep(ctx *evalContext, rule jsRule) ruleResult {
	var prior ruleResult
	prefix := strings.TrimSpace(rule.prefix)
	if prefix != "" {
		prior = queryRule(prefix, ctx)
	} else if ctx != nil && ctx.raw != "" {
		prior = ruleResult{ctx.raw}
	}

	host := ctxHost(ctx)
	code := expandTemplatesInJS(rule.code, ctx)
	values, err := host.evaluate(ctx, code, prior)
	if err != nil {
		return nil
	}
	if suffix := strings.TrimSpace(rule.suffix); suffix != "" {
		return applyJSSuffix(ctx, values, suffix)
	}
	return values
}

// applyJSSuffix handles what follows a </js> block: either another rule applied
// to the script's output, or a template that interpolates it.
func applyJSSuffix(ctx *evalContext, values ruleResult, suffix string) ruleResult {
	if strings.Contains(suffix, "{{") {
		rendered := expandTemplatesWithResult(suffix, ctx, values)
		if strings.TrimSpace(rendered) == "" {
			return nil
		}
		return ruleResult{rendered}
	}
	first := values.first()
	if strings.TrimSpace(first) == "" {
		return nil
	}
	child := newEvalContext(guessContentType(ctx, first), first, baseURLOf(ctx))
	if ctx != nil {
		child.host = ctx.host
	}
	return queryRule(suffix, child)
}

// ctxHost returns the JavaScript host bound to a context, creating a bare one
// for rule evaluation that happens outside a provider (unit tests, URL rules).
func ctxHost(ctx *evalContext) *jsEnv {
	if ctx != nil && ctx.host != nil {
		return ctx.host
	}
	return &jsEnv{request: context.Background()}
}

func baseURLOf(ctx *evalContext) string {
	if ctx == nil {
		return ""
	}
	return ctx.baseURL
}

// expandTemplatesInJS replaces {{rule}} inside a script with the value of that
// rule before the script runs. Sources write the values straight into quoted
// strings, e.g. "{{$.isvip}}":"0".
func expandTemplatesInJS(code string, ctx *evalContext) string {
	return expandTemplateText(code, ctx, nil)
}

func expandTemplatesWithResult(text string, ctx *evalContext, values ruleResult) string {
	return expandTemplateText(text, ctx, values)
}

func expandTemplateText(text string, ctx *evalContext, values ruleResult) string {
	if !strings.Contains(text, "{{") {
		return text
	}
	var builder strings.Builder
	remaining := text
	for {
		start := strings.Index(remaining, "{{")
		if start < 0 {
			builder.WriteString(remaining)
			break
		}
		end := strings.Index(remaining[start+2:], "}}")
		if end < 0 {
			builder.WriteString(remaining)
			break
		}
		builder.WriteString(remaining[:start])
		inner := strings.TrimSpace(remaining[start+2 : start+2+end])
		builder.WriteString(templateValue(inner, ctx, values))
		remaining = remaining[start+2+end+2:]
	}
	return builder.String()
}

// templateValue evaluates one {{…}} expression. Legado accepts both a rule and a
// JavaScript expression there, so a rule-shaped expression is tried first and
// the script is used as the fallback (and vice versa).
func templateValue(inner string, ctx *evalContext, values ruleResult) string {
	switch {
	case inner == "":
		return ""
	case inner == "result":
		return values.first()
	case looksLikeRuleExpression(inner):
		if value := queryRule(inner, ctx).first(); strings.TrimSpace(value) != "" {
			return value
		}
		if evaluated, err := ctxHost(ctx).evaluate(ctx, inner, values); err == nil && len(evaluated) > 0 {
			return evaluated[0]
		}
		return ""
	default:
		if evaluated, err := ctxHost(ctx).evaluate(ctx, inner, values); err == nil && len(evaluated) > 0 {
			return evaluated[0]
		}
		return queryRule(inner, ctx).first()
	}
}

func looksLikeRuleExpression(raw string) bool {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return false
	}
	for _, prefix := range []string{"$", "@", "//", ":##"} {
		if strings.HasPrefix(raw, prefix) {
			return true
		}
	}
	return strings.Contains(raw, "@@") || strings.Contains(raw, "@css:") || strings.Contains(raw, "@xpath:")
}

// expandURLRule turns a URL field (searchUrl, exploreUrl, tocUrl…) into a
// request address. Such fields may be a plain template, a JavaScript rule, or a
// mixture of both — all three appear in real sources.
func (p *LegadoProvider) expandURLRule(raw, key string, page int, ctx context.Context, book map[string]string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	raw = fillTemplateWithBase(raw, key, page, p.source.BookSourceURL)
	if !strings.Contains(raw, "@js:") && !strings.Contains(strings.ToLower(raw), "<js") && !strings.Contains(raw, "{{") {
		return raw
	}
	evalCtx := &evalContext{baseURL: p.source.BookSourceURL, raw: ""}
	evalCtx.host = &jsEnv{
		provider: p,
		request:  ctx,
		book:     book,
		page:     page,
		key:      key,
		kind:     "url",
	}
	if value := queryRule(raw, evalCtx).first(); strings.TrimSpace(value) != "" {
		return strings.TrimSpace(value)
	}
	return ""
}

func (p *LegadoProvider) jsVariable(name string) string {
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	if p.vars == nil {
		return ""
	}
	return p.vars[name]
}

func (p *LegadoProvider) setJSVariable(name, value string) {
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	if p.vars == nil {
		p.vars = map[string]string{}
	}
	p.vars[name] = value
}

func (p *LegadoProvider) jsCookie(rawURL string) string {
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	host := cookieHost(rawURL)
	if host == "" || p.cookies == nil {
		return ""
	}
	jar := p.cookies[host]
	if len(jar) == 0 {
		return ""
	}
	parts := make([]string, 0, len(jar))
	for name, value := range jar {
		parts = append(parts, name+"="+value)
	}
	return strings.Join(parts, "; ")
}

func (p *LegadoProvider) setJSCookie(rawURL, value string) {
	host := cookieHost(rawURL)
	if host == "" {
		return
	}
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	if p.cookies == nil {
		p.cookies = map[string]map[string]string{}
	}
	jar := p.cookies[host]
	if jar == nil {
		jar = map[string]string{}
		p.cookies[host] = jar
	}
	if strings.TrimSpace(value) == "" {
		delete(p.cookies, host)
		return
	}
	for _, pair := range strings.Split(value, ";") {
		pair = strings.TrimSpace(pair)
		if pair == "" {
			continue
		}
		name, rest, found := strings.Cut(pair, "=")
		if !found {
			continue
		}
		jar[strings.TrimSpace(name)] = strings.TrimSpace(rest)
	}
}

func cookieHost(rawURL string) string {
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return ""
	}
	if idx := strings.Index(rawURL, "://"); idx >= 0 {
		rawURL = rawURL[idx+3:]
	}
	if idx := strings.IndexAny(rawURL, "/?#"); idx >= 0 {
		rawURL = rawURL[:idx]
	}
	return strings.ToLower(rawURL)
}

// jsStateHolder keeps the provider's JS variables and cookie jar, which live as
// long as the provider (i.e. as long as the source is loaded).
type jsStateHolder struct {
	stateMu  sync.Mutex
	vars     map[string]string
	cookies  map[string]map[string]string
	libNames map[string]bool
}
