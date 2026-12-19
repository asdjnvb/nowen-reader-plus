package source

import (
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dop251/goja"
	"golang.org/x/net/html"
)

const (
	// jsEvalTimeout bounds a single rule evaluation. Sources that loop over
	// hundreds of chapters inside one snippet still finish well inside this;
	// the limit exists so a runaway loop cannot pin a request goroutine.
	jsEvalTimeout = 8 * time.Second
	// jsMaxDepth stops a rule whose JavaScript calls java.getString() on a rule
	// that itself runs JavaScript from recursing without end.
	jsMaxDepth = 6
)

var jsProgramCache sync.Map // string -> jsProgram

// jsProgram memoizes compilation, including failures: a source whose jsLib has a
// syntax error must not be re-compiled for every rule and every chapter.
type jsProgram struct {
	program *goja.Program
	err     error
}

func compileJSScript(code string) (*goja.Program, error) {
	if cached, ok := jsProgramCache.Load(code); ok {
		entry := cached.(jsProgram)
		return entry.program, entry.err
	}
	program, err := goja.Compile("", code, false)
	jsProgramCache.Store(code, jsProgram{program: program, err: err})
	return program, err
}

// jsEnv is everything a JavaScript rule may inspect for one evaluation: the
// source it belongs to, the current book, the request context (java.ajax must
// not outlive the request) and the value the preceding rule steps produced.
type jsEnv struct {
	provider *LegadoProvider
	request  context.Context
	book     map[string]string
	bookVars map[string]string
	kind     string
	page     int
	key      string
	depth    int
}

func (e *jsEnv) context() context.Context {
	if e != nil && e.request != nil {
		return e.request
	}
	return context.Background()
}

func (e *jsEnv) library() string {
	if e == nil || e.provider == nil {
		return ""
	}
	return strings.TrimSpace(e.provider.source.JsLib)
}

func (e *jsEnv) bookVar(name string) string {
	if e == nil || e.bookVars == nil {
		return ""
	}
	return e.bookVars[name]
}

func (e *jsEnv) setBookVar(name, value string) {
	if e == nil {
		return
	}
	if e.bookVars == nil {
		e.bookVars = map[string]string{}
	}
	e.bookVars[name] = value
}

func (e *jsEnv) bookField(name string) string {
	if e == nil || e.book == nil {
		return ""
	}
	return e.book[name]
}

// evaluate runs one snippet and returns the strings it produced. `result` is
// the value produced by the rule steps before the JavaScript, exposed to the
// script as the global of the same name — that is the contract every Legado
// source relies on.
func (e *jsEnv) evaluate(ctx *evalContext, code string, result []string) (values []string, err error) {
	if e == nil {
		return nil, fmt.Errorf("javascript host is missing")
	}
	if e.depth >= jsMaxDepth {
		return nil, fmt.Errorf("javascript rule nested too deeply")
	}
	inner := *e
	inner.depth = e.depth + 1

	scope := newJSScope(&inner, ctx)
	defer func() {
		// A panic inside a binding must not take the request down; the rule
		// simply yields nothing and the caller falls back as usual.
		if r := recover(); r != nil {
			values = nil
			err = fmt.Errorf("javascript panic: %v", r)
		}
	}()
	return scope.run(code, result)
}

// jsScope binds one goja runtime to one rule evaluation. A runtime is created
// per evaluation because rules may mutate global state (setContent, variables)
// and goja runtimes are not safe for concurrent use.
type jsScope struct {
	env  *jsEnv
	vm   *goja.Runtime
	ctx  *evalContext
	prov *LegadoProvider
}

func newJSScope(env *jsEnv, ctx *evalContext) *jsScope {
	scope := &jsScope{env: env, vm: goja.New(), ctx: ctx}
	if env != nil {
		scope.prov = env.provider
	}
	scope.install()
	return scope
}

// jsPrelude adds the collection helpers Legado scripts expect but plain
// JavaScript does not have. Sources call list.toArray() and list.size() on the
// arrays java.getElements returns.
const jsPrelude = `
if (typeof Array.prototype.toArray !== 'function') {
	Array.prototype.toArray = function () { return this; };
}
if (typeof Array.prototype.size !== 'function') {
	Array.prototype.size = function () { return this.length; };
}
if (typeof Array.prototype.add !== 'function') {
	Array.prototype.add = function (item) { this.push(item); return this; };
}
if (typeof String.prototype.trimEnd !== 'function') {
	String.prototype.trimEnd = function () { return this.replace(/\s+$/, ''); };
}
`

func (s *jsScope) install() {
	vm := s.vm
	_ = vm.Set("java", s.javaObject())
	_ = vm.Set("source", s.sourceObject())
	_ = vm.Set("book", s.bookObject())
	_ = vm.Set("cookie", s.cookieObject())
	_ = vm.Set("org", jsoupObject(vm))
	_ = vm.Set("baseUrl", s.baseURL())
	_ = vm.Set("src", s.sourceText())
	_ = vm.Set("key", s.env.key)
	_ = vm.Set("page", s.env.page)
	_ = vm.Set("title", s.env.bookField("name"))
	_ = vm.Set("bookName", s.env.bookField("name"))
	_ = vm.Set("author", s.env.bookField("author"))
	if prelude, err := compileJSScript(jsPrelude); err == nil {
		_, _ = vm.RunProgram(prelude)
	}
}

func (s *jsScope) run(code string, result []string) ([]string, error) {
	vm := s.vm
	_ = vm.Set("result", jsResultValue(vm, result))

	if library := s.env.library(); library != "" && codeUsesLibrary(code, s.prov.providerLibraryNames()) {
		if program, err := compileJSScript(library); err == nil {
			// A broken jsLib must not take every rule of the source with it.
			_, _ = vm.RunProgram(program)
		}
	}

	program, err := compileJSScript(code)
	if err != nil {
		return nil, fmt.Errorf("invalid javascript rule: %w", err)
	}
	timer := time.AfterFunc(jsEvalTimeout, func() {
		vm.Interrupt("javascript rule timed out")
	})
	defer timer.Stop()

	value, err := vm.RunProgram(program)
	if err != nil {
		var interrupted *goja.InterruptedError
		if errors.As(err, &interrupted) {
			return nil, fmt.Errorf("javascript rule timed out")
		}
		return nil, err
	}
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		// A script that only assigns `result` has no completion value. An empty
		// array or empty string is a real answer and must not fall back, or a
		// rule that legitimately matches nothing would echo the whole page.
		return jsValueToStrings(vm, vm.Get("result")), nil
	}
	return jsValueToStrings(vm, value), nil
}

// jsValueToStrings converts a script result without flattening it through
// Export(): element wrappers and other objects we hand to scripts must stringify
// through their own toString, exactly like they would in Legado.
func jsValueToStrings(vm *goja.Runtime, value goja.Value) []string {
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		return nil
	}
	if object, ok := value.(*goja.Object); ok {
		if length := arrayLength(object); length >= 0 {
			out := make([]string, 0, length)
			for i := 0; i < length; i++ {
				out = append(out, jsValueToStrings(vm, object.Get(strconv.Itoa(i)))...)
			}
			return out
		}
		if hasOwnMethod(object, "toString") {
			if callable, ok := goja.AssertFunction(object.Get("toString")); ok {
				if result, err := callable(object); err == nil {
					return jsValueToStrings(vm, result)
				}
			}
		}
	}
	return jsValueStrings(value.Export())
}

// arrayLength reports the length of a real JS array, or -1 for anything else.
func arrayLength(object *goja.Object) int {
	if object.ClassName() != "Array" {
		return -1
	}
	length := object.Get("length")
	if length == nil || goja.IsUndefined(length) {
		return -1
	}
	return int(length.ToInteger())
}

// hasOwnMethod reports whether key is an own property of object, which tells a
// wrapper's toString apart from Object.prototype's default one.
func hasOwnMethod(object *goja.Object, key string) bool {
	for _, name := range object.Keys() {
		if name == key {
			return true
		}
	}
	return false
}

func jsExport(value goja.Value) any {
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		return nil
	}
	return value.Export()
}

// jsBytes converts a JavaScript byte array (produced by base64DecodeToByteArray
// or strToBytes as []int, or a plain string) into []byte for the crypto helpers.
func jsBytes(value goja.Value) []byte {
	if value == nil || goja.IsUndefined(value) || goja.IsNull(value) {
		return nil
	}
	if s, ok := value.Export().(string); ok {
		return []byte(s)
	}
	exported := value.Export()
	switch arr := exported.(type) {
	case []int:
		out := make([]byte, len(arr))
		for i, v := range arr {
			out[i] = byte(v)
		}
		return out
	case []interface{}:
		out := make([]byte, 0, len(arr))
		for _, v := range arr {
			switch n := v.(type) {
			case int64:
				out = append(out, byte(n))
			case int:
				out = append(out, byte(n))
			case float64:
				out = append(out, byte(int(n)))
			default:
				out = append(out, 0)
			}
		}
		return out
	}
	return nil
}

// jsResultValue turns the values produced by earlier rule steps into what the
// script sees as `result`: a string for a single value, an array for several.
func jsResultValue(vm *goja.Runtime, result []string) goja.Value {
	switch len(result) {
	case 0:
		return vm.ToValue("")
	case 1:
		return vm.ToValue(result[0])
	default:
		items := make([]any, 0, len(result))
		for _, item := range result {
			items = append(items, item)
		}
		return vm.NewArray(items...)
	}
}

func jsValueStrings(exported any) []string {
	switch value := exported.(type) {
	case nil:
		return nil
	case string:
		return []string{value}
	case []byte:
		return []string{string(value)}
	case bool:
		return []string{strconv.FormatBool(value)}
	case int:
		return []string{strconv.Itoa(value)}
	case int64:
		return []string{strconv.FormatInt(value, 10)}
	case float64:
		return []string{formatJSNumber(value)}
	case []string:
		return value
	case []any:
		// Scalars stay separate values; anything structured is handed back as a
		// single JSON value, which is what rules like "$.data[*]" then parse.
		out := make([]string, 0, len(value))
		for _, item := range value {
			switch item.(type) {
			case map[string]any, []any, []string:
				if data, err := json.Marshal(value); err == nil {
					return []string{string(data)}
				}
				return nil
			}
		}
		for _, item := range value {
			out = append(out, jsValueStrings(item)...)
		}
		return out
	case map[string]any:
		if data, err := json.Marshal(value); err == nil {
			return []string{string(data)}
		}
		return nil
	default:
		return []string{fmt.Sprint(value)}
	}
}

func formatJSNumber(value float64) string {
	if value == float64(int64(value)) {
		return strconv.FormatInt(int64(value), 10)
	}
	return strconv.FormatFloat(value, 'f', -1, 64)
}

func (s *jsScope) baseURL() string {
	if s.ctx != nil && strings.TrimSpace(s.ctx.baseURL) != "" {
		return s.ctx.baseURL
	}
	if s.prov != nil {
		return s.prov.source.BookSourceURL
	}
	return ""
}

func (s *jsScope) sourceText() string {
	if s.ctx == nil {
		return ""
	}
	return s.ctx.raw
}

func (s *jsScope) resolveURL(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if s.prov != nil {
		return s.prov.resolveRelative(raw, s.baseURL())
	}
	base, err := url.Parse(s.baseURL())
	if err != nil {
		return raw
	}
	ref, err := url.Parse(raw)
	if err != nil {
		return raw
	}
	return base.ResolveReference(ref).String()
}

// javaObject implements the subset of Legado's `java` namespace that real book
// sources use: fetching, encoding, hashing, page querying and variable storage.
func (s *jsScope) javaObject() *goja.Object {
	vm := s.vm
	obj := vm.NewObject()
	set := func(name string, value any) { _ = obj.Set(name, value) }

	ajax := func(call goja.FunctionCall) goja.Value {
		target := strings.TrimSpace(call.Argument(0).String())
		if target == "" {
			return vm.ToValue("")
		}
		return vm.ToValue(s.fetchString(target))
	}
	set("ajax", ajax)
	set("connect", ajax)
	set("ajaxAll", func(call goja.FunctionCall) goja.Value {
		raw := jsExport(call.Argument(0))
		items, _ := raw.([]any)
		out := make([]any, 0, len(items))
		for _, item := range items {
			out = append(out, s.fetchString(fmt.Sprint(item)))
		}
		return vm.NewArray(out...)
	})
	// java.get is overloaded in Legado: with a URL it performs a request, with
	// a plain name it reads a variable. Sources use both spellings.
	set("get", func(call goja.FunctionCall) goja.Value {
		if len(call.Arguments) > 1 || looksLikeHTTPURL(call.Argument(0).String()) {
			return s.httpResponse(call, "GET")
		}
		return vm.ToValue(s.getVariable(call.Argument(0).String()))
	})
	set("post", func(call goja.FunctionCall) goja.Value {
		return s.httpResponse(call, "POST")
	})
	set("getString", func(call goja.FunctionCall) goja.Value {
		rule := strings.TrimSpace(call.Argument(0).String())
		if rule == "" {
			return vm.ToValue("")
		}
		return vm.ToValue(s.queryFirst(rule))
	})
	set("getElement", func(call goja.FunctionCall) goja.Value {
		rule := strings.TrimSpace(call.Argument(0).String())
		values := s.queryAll(rule)
		if len(values) == 0 {
			return goja.Null()
		}
		return s.elementObject(values[0])
	})
	set("getElements", func(call goja.FunctionCall) goja.Value {
		rule := strings.TrimSpace(call.Argument(0).String())
		values := s.queryAll(rule)
		items := make([]any, 0, len(values))
		for _, value := range values {
			items = append(items, s.elementObject(value))
		}
		return vm.NewArray(items...)
	})
	set("setContent", func(call goja.FunctionCall) goja.Value {
		raw := call.Argument(0).String()
		s.ctx = newEvalContext("text/html", raw, s.baseURL())
		if s.ctx != nil {
			s.ctx.host = s.env
		}
		return goja.Undefined()
	})
	set("log", func(call goja.FunctionCall) goja.Value { return goja.Undefined() })
	// toast/longToast only show a message in the reader UI. Sources call them
	// inside content and explore rules, where an undefined method throws and
	// takes the whole rule down with it, so they must exist as no-ops.
	set("toast", func(call goja.FunctionCall) goja.Value { return goja.Undefined() })
	set("longToast", func(call goja.FunctionCall) goja.Value { return goja.Undefined() })
	set("base64Encode", func(raw string) string {
		return base64.StdEncoding.EncodeToString([]byte(raw))
	})
	set("base64Decode", func(raw string) string {
		data, err := decodeBase64Loose(raw)
		if err != nil {
			return ""
		}
		return string(data)
	})
	set("base64DecodeToString", func(raw string) string {
		data, err := decodeBase64Loose(raw)
		if err != nil {
			return ""
		}
		return string(data)
	})
	set("base64DecodeToByteArray", func(raw string) []int {
		data, err := decodeBase64Loose(raw)
		if err != nil {
			return nil
		}
		out := make([]int, len(data))
		for i, b := range data {
			out[i] = int(b)
		}
		return out
	})
	set("strToBytes", func(raw string) []int {
		out := make([]int, len(raw))
		for i := 0; i < len(raw); i++ {
			out[i] = int(raw[i])
		}
		return out
	})
	set("bytesToStr", func(call goja.FunctionCall) goja.Value {
		items, _ := jsExport(call.Argument(0)).([]any)
		buf := make([]byte, 0, len(items))
		for _, item := range items {
			buf = append(buf, byte(jsToInt(item)))
		}
		return vm.ToValue(string(buf))
	})
	set("md5Encode", func(raw string) string {
		sum := md5.Sum([]byte(raw))
		return hex.EncodeToString(sum[:])
	})
	set("md5Encode16", func(raw string) string {
		sum := md5.Sum([]byte(raw))
		return hex.EncodeToString(sum[:])[8:24]
	})
	set("encodeURI", func(raw string) string {
		return strings.ReplaceAll(url.QueryEscape(raw), "+", "%20")
	})
	set("encodeURIComponent", func(raw string) string {
		return strings.ReplaceAll(url.QueryEscape(raw), "+", "%20")
	})
	set("URLEncoder", func(raw string) string { return url.QueryEscape(raw) })
	set("timeFormat", func(call goja.FunctionCall) goja.Value {
		return vm.ToValue(formatJSTime(jsExport(call.Argument(0))))
	})
	set("dateFormat", func(call goja.FunctionCall) goja.Value {
		return vm.ToValue(formatJSTime(jsExport(call.Argument(0))))
	})
	set("put", func(name string, value goja.Value) {
		s.putVariable(name, value.String())
	})
	// Chinese conversion is not implemented; returning the input keeps the
	// chapter readable instead of blanking it.
	set("t2s", func(raw string) string { return raw })
	set("s2t", func(raw string) string { return raw })
	set("createSymmetricCrypto", func(call goja.FunctionCall) goja.Value {
		transformation := call.Argument(0).String()
		key := jsBytes(call.Argument(1))
		iv := jsBytes(call.Argument(2))
		c := newSymmetricCrypto(transformation, key, iv)
		crypto := vm.NewObject()
		// Legado's SymmetricCrypto surface. Bind concrete methods so a source
		// can call decryptStr/decryptBase64/encryptBase64 directly.
		_ = crypto.Set("encrypt", func(word string) string { return c.encrypt(word) })
		_ = crypto.Set("encryptHex", func(word string) string { return c.encryptHex(word) })
		_ = crypto.Set("encryptBase64", func(word string) string { return c.encryptBase64(word) })
		_ = crypto.Set("encryptBase64UrlSafe", func(word string) string { return c.encryptBase64UrlSafe(word) })
		_ = crypto.Set("decrypt", func(word string) string { return c.decrypt(word) })
		_ = crypto.Set("decryptStr", func(word string) string { return c.decryptStr(word) })
		_ = crypto.Set("decryptHex", func(word string) string { return c.decryptHex(word) })
		_ = crypto.Set("decryptBase64", func(word string) string { return c.decryptBase64(word) })
		return crypto
	})
	return obj
}

func looksLikeHTTPURL(raw string) bool {
	lowered := strings.ToLower(strings.TrimSpace(raw))
	return strings.HasPrefix(lowered, "http://") || strings.HasPrefix(lowered, "https://") || strings.HasPrefix(lowered, "data:")
}

var (
	jsDeclarationPattern = regexp.MustCompile(`(?:function\s+|(?:var|let|const)\s+)([A-Za-z_$][\w$]*)`)
	jsIdentifierPattern  = regexp.MustCompile(`[A-Za-z_$][\w$]*`)
)

// providerLibraryNames lists the top-level functions and variables a source's
// jsLib defines. Evaluating a 78 KB library for every chapter of a book is
// wasted work when the rule itself calls none of it, which is the common case.
func (p *LegadoProvider) providerLibraryNames() map[string]bool {
	if p == nil {
		return nil
	}
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	if p.libNames != nil {
		return p.libNames
	}
	names := map[string]bool{}
	for _, match := range jsDeclarationPattern.FindAllStringSubmatch(p.source.JsLib, -1) {
		names[match[1]] = true
	}
	p.libNames = names
	return names
}

func codeUsesLibrary(code string, names map[string]bool) bool {
	if len(names) == 0 {
		return false
	}
	for _, identifier := range jsIdentifierPattern.FindAllString(code, -1) {
		if names[identifier] {
			return true
		}
	}
	return false
}

// javaObjectGet exposes an already-installed java method so aliases such as
// java.connect can forward their arguments to it.
func (s *jsScope) javaObjectGet(name string) goja.Callable {
	value := s.vm.Get("java")
	if value == nil {
		return nil
	}
	obj, ok := value.(*goja.Object)
	if !ok {
		return nil
	}
	fn, ok := goja.AssertFunction(obj.Get(name))
	if !ok {
		return nil
	}
	return fn
}

func (s *jsScope) httpResponse(call goja.FunctionCall, method string) goja.Value {
	vm := s.vm
	target := strings.TrimSpace(call.Argument(0).String())
	if target == "" {
		return goja.Null()
	}
	headers := map[string]string{}
	if exported := jsExport(call.Argument(1)); exported != nil {
		if table, ok := exported.(map[string]any); ok {
			for name, value := range table {
				headers[name] = fmt.Sprint(value)
			}
		}
	}
	opts := RequestOptions{Method: method, Headers: headers}
	if method == "POST" {
		// java.post(url, body, headers)
		opts.Body = call.Argument(1).String()
		if table, ok := jsExport(call.Argument(2)).(map[string]any); ok {
			for name, value := range table {
				opts.Headers[name] = fmt.Sprint(value)
			}
		}
	}
	result, err := s.fetchResult(target, opts)
	if err != nil {
		return goja.Null()
	}
	obj := vm.NewObject()
	body := string(result.Body)
	_ = obj.Set("body", func() string { return body })
	_ = obj.Set("string", func() string { return body })
	_ = obj.Set("header", func(name string) string {
		if result.Header == nil {
			return ""
		}
		return result.Header.Get(name)
	})
	_ = obj.Set("code", func() int { return result.Status })
	_ = obj.Set("toString", func() string { return body })
	return obj
}

func (s *jsScope) fetchString(target string) string {
	data, _, err := s.fetch(target, nil, RequestOptions{})
	if err != nil {
		return ""
	}
	return string(data)
}

func (s *jsScope) fetch(target string, headers map[string]string, opts RequestOptions) ([]byte, string, error) {
	result, err := s.fetchResult(target, withHeaders(opts, headers))
	if err != nil {
		return nil, "", err
	}
	return result.Body, result.ContentType, nil
}

func (s *jsScope) fetchResult(target string, opts RequestOptions) (*FetchResult, error) {
	base, extra := splitURLAndOptions(target)
	if base == "" {
		return nil, fmt.Errorf("empty request URL")
	}
	if opts.Method == "" {
		opts.Method = extra.Method
	}
	if opts.Body == "" {
		opts.Body = extra.Body
	}
	if opts.Headers == nil {
		opts.Headers = extra.Headers
	} else {
		for name, value := range extra.Headers {
			if _, exists := opts.Headers[name]; !exists {
				opts.Headers[name] = value
			}
		}
	}
	resolved := s.resolveURL(base)
	var sourceHeaders map[string]string
	fetchCtx := s.env.context()
	if s.prov != nil {
		sourceHeaders = s.prov.headers
		fetchCtx = s.prov.requestContext(fetchCtx)
	}
	return FetchDetailed(fetchCtx, resolved, s.baseURL(), DefaultMaxPageBytes, sourceHeaders, opts)
}

func withHeaders(opts RequestOptions, headers map[string]string) RequestOptions {
	if len(headers) == 0 {
		return opts
	}
	if opts.Headers == nil {
		opts.Headers = map[string]string{}
	}
	for name, value := range headers {
		opts.Headers[name] = value
	}
	return opts
}

// sourceObject exposes the source itself, which scripts use to read and write
// the per-source variable (the "变量" field in Legado).
func (s *jsScope) sourceObject() *goja.Object {
	vm := s.vm
	obj := vm.NewObject()
	urlValue := ""
	name := ""
	if s.prov != nil {
		urlValue = s.prov.source.BookSourceURL
		name = s.prov.source.BookSourceName
	}
	if urlValue == "" {
		urlValue = s.baseURL()
	}
	_ = obj.Set("getKey", func() string { return urlValue + "#" + name })
	_ = obj.Set("getUrl", func() string { return urlValue })
	_ = obj.Set("getName", func() string { return name })
	_ = obj.Set("getVariable", func() string { return s.getVariable("__variable") })
	_ = obj.Set("setVariable", func(value string) { s.putVariable("__variable", value) })
	_ = obj.Set("getType", func() int { return 0 })
	return obj
}

func (s *jsScope) bookObject() *goja.Object {
	vm := s.vm
	obj := vm.NewObject()
	_ = obj.Set("getName", func() string { return s.env.bookField("name") })
	_ = obj.Set("getAuthor", func() string { return s.env.bookField("author") })
	_ = obj.Set("getUrl", func() string { return s.env.bookField("url") })
	_ = obj.Set("getKind", func() string { return s.env.bookField("kind") })
	_ = obj.Set("getIntro", func() string { return s.env.bookField("intro") })
	_ = obj.Set("getCoverUrl", func() string { return s.env.bookField("coverUrl") })
	_ = obj.Set("getLastChapter", func() string { return s.env.bookField("lastChapter") })
	_ = obj.Set("getVariable", func(name string) string { return s.env.bookVar(name) })
	_ = obj.Set("setVariable", func(name string, value goja.Value) {
		s.env.setBookVar(name, value.String())
	})
	return obj
}

// cookieObject is an in-memory jar. Sources that need a real login cannot work
// anyway (we do not run their login scripts), but the common "store the cookie
// the search page just handed out" pattern works.
func (s *jsScope) cookieObject() *goja.Object {
	vm := s.vm
	obj := vm.NewObject()
	_ = obj.Set("getCookie", func(rawURL string) string { return s.getCookie(rawURL) })
	_ = obj.Set("getKey", func(rawURL string) string { return s.getCookie(rawURL) })
	_ = obj.Set("setCookie", func(rawURL, value string) { s.setCookie(rawURL, value) })
	_ = obj.Set("removeCookie", func(rawURL string) { s.setCookie(rawURL, "") })
	_ = obj.Set("replaceCookie", func(rawURL, value string) { s.setCookie(rawURL, value) })
	return obj
}

func (s *jsScope) queryAll(rule string) []string {
	if s.ctx == nil {
		return nil
	}
	child := *s.ctx
	child.host = s.env
	return queryRule(rule, &child).nonEmpty()
}

func (s *jsScope) queryFirst(rule string) string {
	return queryRule(rule, s.contextWithHost()).first()
}

func (s *jsScope) contextWithHost() *evalContext {
	if s.ctx == nil {
		return nil
	}
	child := *s.ctx
	child.host = s.env
	return &child
}

// elementObject wraps one matched node so scripts can call text()/html()/attr()
// on it, and stringify it back to its outer HTML.
func (s *jsScope) elementObject(raw string) *goja.Object {
	vm := s.vm
	obj := vm.NewObject()
	node := parseHTMLNode(raw)
	outer := raw
	if node != nil {
		outer = renderNode(node)
	}
	_ = obj.Set("text", func() string {
		if node == nil {
			return ""
		}
		return strings.TrimSpace(textContent(node))
	})
	_ = obj.Set("ownText", func() string {
		if node == nil {
			return ""
		}
		return strings.TrimSpace(ownTextContent(node))
	})
	_ = obj.Set("html", func() string {
		if node == nil {
			return ""
		}
		return renderChildren(node)
	})
	_ = obj.Set("outerHtml", func() string { return outer })
	_ = obj.Set("attr", func(name string) string {
		if node == nil {
			return ""
		}
		return attributeValue(node, name)
	})
	_ = obj.Set("toString", func() string { return outer })
	return obj
}

func ownTextContent(node *html.Node) string {
	var builder strings.Builder
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		if child.Type == html.TextNode {
			builder.WriteString(child.Data)
		}
	}
	return builder.String()
}

func renderChildren(node *html.Node) string {
	var builder strings.Builder
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		builder.WriteString(renderNode(child))
	}
	return builder.String()
}

func attributeValue(node *html.Node, name string) string {
	for _, attr := range node.Attr {
		if strings.EqualFold(attr.Key, name) {
			return attr.Val
		}
	}
	return ""
}

// parseHTMLNode recovers a node from the outer HTML a rule produced, so the
// element wrappers keep working even though the rule engine returns strings.
func parseHTMLNode(raw string) *html.Node {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	doc, err := html.Parse(strings.NewReader(raw))
	if err != nil {
		return nil
	}
	var body *html.Node
	var walk func(*html.Node)
	walk = func(node *html.Node) {
		if body != nil {
			return
		}
		if node.Type == html.ElementNode && node.Data == "body" {
			body = node
			return
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
	}
	walk(doc)
	if body == nil {
		return doc
	}
	for child := body.FirstChild; child != nil; child = child.NextSibling {
		if child.Type == html.ElementNode {
			return child
		}
	}
	return nil
}

func (s *jsScope) getVariable(name string) string {
	if s.prov == nil {
		return ""
	}
	return s.prov.jsVariable(name)
}

func (s *jsScope) putVariable(name, value string) {
	if s.prov == nil {
		return
	}
	s.prov.setJSVariable(name, value)
}

func (s *jsScope) getCookie(rawURL string) string {
	if s.prov == nil {
		return ""
	}
	return s.prov.jsCookie(rawURL)
}

func (s *jsScope) setCookie(rawURL, value string) {
	if s.prov == nil {
		return
	}
	s.prov.setJSCookie(rawURL, value)
}

func formatJSTime(exported any) string {
	switch value := exported.(type) {
	case nil:
		return ""
	case string:
		if strings.TrimSpace(value) == "" {
			return ""
		}
		for _, layout := range []string{"2006-01-02 15:04:05", "2006-01-02 15:04", "2006-01-02", time.RFC3339} {
			if parsed, err := time.ParseInLocation(layout, strings.TrimSpace(value), time.Local); err == nil {
				return parsed.Format("2006-01-02 15:04:05")
			}
		}
		return value
	case float64:
		return timeFromUnix(value).Format("2006-01-02 15:04:05")
	case int64:
		return timeFromUnix(float64(value)).Format("2006-01-02 15:04:05")
	case int:
		return timeFromUnix(float64(value)).Format("2006-01-02 15:04:05")
	default:
		return ""
	}
}

func timeFromUnix(value float64) time.Time {
	// Legado accepts both seconds and milliseconds.
	if value > 1e12 {
		return time.UnixMilli(int64(value))
	}
	return time.Unix(int64(value), 0)
}

func decodeBase64Loose(raw string) ([]byte, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, fmt.Errorf("empty base64 payload")
	}
	raw = strings.ReplaceAll(raw, "\n", "")
	raw = strings.ReplaceAll(raw, "\r", "")
	if data, err := base64.StdEncoding.DecodeString(raw); err == nil {
		return data, nil
	}
	if data, err := base64.RawStdEncoding.DecodeString(raw); err == nil {
		return data, nil
	}
	return base64.URLEncoding.DecodeString(raw)
}

func jsToInt(value any) int {
	switch typed := value.(type) {
	case int:
		return typed
	case int64:
		return int(typed)
	case float64:
		return int(typed)
	case string:
		parsed, _ := strconv.Atoi(strings.TrimSpace(typed))
		return parsed
	default:
		return 0
	}
}
