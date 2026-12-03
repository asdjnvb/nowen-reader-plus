package source

// Legado lets a rule URL carry its own request description:
//
//	https://site/search.php,{"method":"POST","body":"searchkey={{key}}&page={{page}}"}
//
// Ignoring the suffix (the old behaviour) turned every POST search into a GET
// of a URL that still had ",{...}" glued to it, so those sources always
// answered with an error page or nothing at all.

import (
	"encoding/json"
	"strings"
)

// splitURLAndOptions separates a rule URL from its ",{...}" request options.
// Malformed options are ignored: a source that works with a plain GET must not
// break because of a suffix we cannot parse.
func splitURLAndOptions(raw string) (string, RequestOptions) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", RequestOptions{}
	}
	index := strings.Index(raw, ",{")
	if index <= 0 {
		return raw, RequestOptions{}
	}
	target := strings.TrimSpace(raw[:index])
	suffix := strings.TrimSpace(raw[index+1:])
	var payload struct {
		Method  string            `json:"method"`
		Body    string            `json:"body"`
		Headers map[string]string `json:"headers"`
	}
	if err := json.Unmarshal([]byte(suffix), &payload); err != nil {
		return target, RequestOptions{}
	}
	opts := RequestOptions{
		Method:  strings.ToUpper(strings.TrimSpace(payload.Method)),
		Body:    payload.Body,
		Headers: payload.Headers,
	}
	if opts.Method == "" {
		opts.Method = "GET"
	}
	if opts.Method != "POST" {
		// Legado only distinguishes GET/POST; anything else falls back to GET so
		// a strange value cannot produce an unsupported request.
		opts.Method = "GET"
	}
	return target, opts
}

// fillRequestTemplate expands the placeholders Legado allows in a request body.
func fillRequestTemplate(raw, query string, page int) string {
	if raw == "" {
		return ""
	}
	return fillTemplate(raw, query, page)
}
