package source

// Minimal org.jsoup bridge for JavaScript rules. Legado sources routinely build
// search/explore values with Jsoup instead of CSS-first rules, e.g.
//
//	org.jsoup.Jsoup.parse(java.ajax(url)).select('meta[property=og:image]').first().attr('content')
//
// Only the surface those sources touch is implemented: parse, select,
// selectFirst, first/last/get/eq/size, text, html, outerHtml and attr.

import (
	"regexp"
	"strconv"
	"strings"

	"github.com/andybalholm/cascadia"
	"github.com/dop251/goja"
	"golang.org/x/net/html"
)

// jsoupObject builds the `org` global.
func jsoupObject(vm *goja.Runtime) goja.Value {
	parse := func(raw string) goja.Value {
		doc, err := html.Parse(strings.NewReader(raw))
		if err != nil {
			return jsElements(vm, nil)
		}
		return jsElements(vm, []*html.Node{doc})
	}
	jsoup := vm.NewObject()
	_ = jsoup.Set("parse", parse)
	_ = jsoup.Set("parseBodyFragment", parse)

	pkg := vm.NewObject()
	_ = pkg.Set("Jsoup", jsoup)

	org := vm.NewObject()
	_ = org.Set("jsoup", pkg)
	return org
}

// jsElements renders a node list as the Jsoup Elements/Element object scripts
// expect: indexable, with the selection and traversal helpers.
func jsElements(vm *goja.Runtime, nodes []*html.Node) goja.Value {
	return jsElementsWith(vm, nodes, true)
}

// jsElement renders one node. It does not mirror numeric indexes, which keeps
// the collection from building itself recursively forever.
func jsElement(vm *goja.Runtime, node *html.Node) goja.Value {
	return jsElementsWith(vm, []*html.Node{node}, false)
}

func jsElementsWith(vm *goja.Runtime, nodes []*html.Node, indexable bool) goja.Value {
	obj := vm.NewObject()
	_ = obj.Set("length", len(nodes))
	_ = obj.Set("size", func() int { return len(nodes) })
	_ = obj.Set("isEmpty", func() bool { return len(nodes) == 0 })
	_ = obj.Set("first", func() goja.Value {
		if len(nodes) == 0 {
			return goja.Null()
		}
		return jsElement(vm, nodes[0])
	})
	_ = obj.Set("last", func() goja.Value {
		if len(nodes) == 0 {
			return goja.Null()
		}
		return jsElement(vm, nodes[len(nodes)-1])
	})
	_ = obj.Set("get", func(index int) goja.Value {
		if index < 0 || index >= len(nodes) {
			return goja.Null()
		}
		return jsElement(vm, nodes[index])
	})
	_ = obj.Set("eq", func(index int) goja.Value {
		if index < 0 || index >= len(nodes) {
			return goja.Null()
		}
		return jsElement(vm, nodes[index])
	})
	_ = obj.Set("text", func() string {
		parts := make([]string, 0, len(nodes))
		for _, node := range nodes {
			if text := jsoupText(node); text != "" {
				parts = append(parts, text)
			}
		}
		return strings.Join(parts, " ")
	})
	_ = obj.Set("html", func() string {
		if len(nodes) == 0 {
			return ""
		}
		var b strings.Builder
		for child := nodes[0].FirstChild; child != nil; child = child.NextSibling {
			b.WriteString(renderNode(child))
		}
		return b.String()
	})
	_ = obj.Set("outerHtml", func() string {
		if len(nodes) == 0 {
			return ""
		}
		return renderNode(nodes[0])
	})
	_ = obj.Set("toString", func() string {
		if len(nodes) == 0 {
			return ""
		}
		return renderNode(nodes[0])
	})
	_ = obj.Set("attr", func(name string) string {
		for _, node := range nodes {
			if value, ok := nodeAttribute(node, name); ok {
				return value
			}
		}
		return ""
	})
	_ = obj.Set("select", func(selector string) goja.Value {
		return jsElements(vm, jsoupSelect(nodes, selector))
	})
	_ = obj.Set("selectFirst", func(selector string) goja.Value {
		matched := jsoupSelect(nodes, selector)
		if len(matched) == 0 {
			return goja.Null()
		}
		return jsElement(vm, matched[0])
	})
	if indexable {
		for index, node := range nodes {
			_ = obj.Set(strconv.Itoa(index), jsElement(vm, node))
		}
	}
	return obj
}

func jsoupSelect(nodes []*html.Node, selector string) []*html.Node {
	selector = strings.TrimSpace(selector)
	if selector == "" {
		return nil
	}
	selector = quoteAttributeValues(selector)
	compiled, err := cascadia.Compile(selector)
	if err != nil || compiled == nil {
		return nil
	}
	var matched []*html.Node
	for _, node := range nodes {
		matched = append(matched, cascadia.QueryAll(node, compiled)...)
	}
	return matched
}

func nodeAttribute(node *html.Node, name string) (string, bool) {
	for _, attribute := range node.Attr {
		if strings.EqualFold(attribute.Key, name) {
			return strings.TrimSpace(attribute.Val), true
		}
	}
	return "", false
}

// jsoupText collapses whitespace the way Jsoup's text() does. Block elements
// separate their text with a space, so <p>一</p><p>二</p> reads "一 二" rather
// than "一二".
func jsoupText(node *html.Node) string {
	var parts []string
	var walk func(*html.Node)
	walk = func(current *html.Node) {
		if current.Type == html.TextNode {
			if trimmed := strings.TrimSpace(current.Data); trimmed != "" {
				parts = append(parts, trimmed)
			}
			return
		}
		for child := current.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
	}
	walk(node)
	if len(parts) == 0 {
		return ""
	}
	return strings.Join(strings.Fields(strings.Join(parts, " ")), " ")
}

// attributeValuePattern finds the unquoted attribute values Jsoup accepts but
// cascadia rejects, e.g. [property=og:image] or [href^=/book/].
var attributeValuePattern = regexp.MustCompile(`\[\s*([\w:-]+)\s*([~^$*|]?=)\s*([^\]\s"']+)\s*\]`)

// quoteAttributeValues quotes those values so the selector compiles.
func quoteAttributeValues(selector string) string {
	return attributeValuePattern.ReplaceAllStringFunc(selector, func(match string) string {
		parts := attributeValuePattern.FindStringSubmatch(match)
		if len(parts) != 4 {
			return match
		}
		value := parts[3]
		if value == "" {
			return match
		}
		return "[" + parts[1] + parts[2] + `"` + value + `"]`
	})
}
