package source

import (
	"bytes"
	"strings"

	"golang.org/x/text/encoding"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
	"golang.org/x/text/transform"
)

// Many Chinese book sites still serve GBK/GB2312 pages. Treating those bytes as
// UTF-8 produces mojibake, which makes both discover lists and chapter text
// unusable. Bodies are decoded to UTF-8 before the rule engine sees them.

func isUTF8Name(name string) bool {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "", "utf-8", "utf8":
		return true
	}
	return false
}

func decoderFor(name string) *encoding.Decoder {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "gbk", "gb2312", "gb-2312", "x-gbk":
		return simplifiedchinese.GBK.NewDecoder()
	case "gb18030":
		return simplifiedchinese.GB18030.NewDecoder()
	case "big5", "big-5":
		return traditionalchinese.Big5.NewDecoder()
	}
	return nil
}

// detectCharset reads the charset from the Content-Type header, then falls back
// to the <meta> tag near the top of the document.
func detectCharset(contentType string, data []byte) string {
	lowered := strings.ToLower(contentType)
	if index := strings.Index(lowered, "charset="); index >= 0 {
		value := lowered[index+len("charset="):]
		if end := strings.IndexAny(value, ";\"' "); end >= 0 {
			value = value[:end]
		}
		if value != "" {
			return value
		}
	}
	limit := len(data)
	if limit > 2048 {
		limit = 2048
	}
	head := strings.ToLower(string(data[:limit]))
	if index := strings.Index(head, "charset="); index >= 0 {
		value := head[index+len("charset="):]
		value = strings.TrimLeft(value, "\"' ")
		if end := strings.IndexAny(value, "\"'; >"); end >= 0 {
			value = value[:end]
		}
		if value != "" {
			return value
		}
	}
	return ""
}

// looksBinary reports payloads that must never be re-encoded.
func looksBinary(contentType string, data []byte) bool {
	lowered := strings.ToLower(contentType)
	for _, prefix := range []string{"image/", "application/pdf", "application/zip", "application/octet-stream", "audio/", "video/", "font/"} {
		if strings.HasPrefix(lowered, prefix) {
			return true
		}
	}
	if len(data) >= 4 {
		switch {
		case bytes.HasPrefix(data, []byte{0xFF, 0xD8, 0xFF}):
			return true
		case bytes.HasPrefix(data, []byte("\x89PNG")):
			return true
		case bytes.HasPrefix(data, []byte("GIF8")):
			return true
		case bytes.HasPrefix(data, []byte("%PDF")):
			return true
		case bytes.HasPrefix(data, []byte("PK\x03\x04")):
			return true
		}
	}
	return false
}

// decodeBody converts a GBK/Big5 response body to UTF-8. Unknown or already
// UTF-8 payloads are returned untouched.
func decodeBody(contentType string, data []byte) []byte {
	if len(data) == 0 || looksBinary(contentType, data) {
		return data
	}
	charset := detectCharset(contentType, data)
	if isUTF8Name(charset) {
		return data
	}
	decoder := decoderFor(charset)
	if decoder == nil {
		return data
	}
	decoded, _, err := transform.Bytes(decoder, data)
	if err != nil || len(decoded) == 0 {
		return data
	}
	return decoded
}
