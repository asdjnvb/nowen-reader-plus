package source

import (
	"os"
	"strings"
	"testing"
)

// kettleContentRule mirrors the rule shipped in sources.json for 倚天中文网
// (kettlerunsports.org). The chapter page embeds the real text as
// x("base64","key","iv") where x() is AES-CBC+ZeroPadding. The old pure-CSS
// rule could only see the empty #booktxthtml container; this JS rule decrypts
// the payload natively via java.createSymmetricCrypto.
const kettleContentRule = `@js:
var html = String(result || '');
function unesc(s) {
  return s.replace(/\\u002b/gi, '+').replace(/\\u002B/gi, '+').replace(/\\\//g, '/');
}
var re = /x\("((?:[^"\\]|\\.)*)","([^"]+)","([^"]+)"\)/g;
var m, best = null;
while ((m = re.exec(html)) !== null) {
  if (!best || m[1].length > best[1].length) best = m;
}
if (!best) { result; }
var data = unesc(best[1]);
var key = unesc(best[2]);
var iv = unesc(best[3]);
var c = java.createSymmetricCrypto("AES/CBC/ZeroPadding", java.strToBytes(key), java.base64DecodeToByteArray(iv));
var out = c.decryptStr(data);
out;`

func TestKettleContentRuleDecryptsRealChapter(t *testing.T) {
	raw, err := os.ReadFile("testdata/biquge_aes_cipher.txt")
	if err != nil {
		t.Fatalf("read cipher fixture: %v", err)
	}
	cipherText := strings.TrimSpace(string(raw))
	iv := "8Zd7/3Azar6MgKC72gz68w=="

	// The live page JS-escapes + and / as \u002b and \/ inside the x() string.
	// Reproduce that form so the rule's unesc() step is exercised too.
	escaped := strings.ReplaceAll(cipherText, "+", `\u002b`)
	escaped = strings.ReplaceAll(escaped, "/", `\/`)
	page := `$('#booktxthtml').html(x("` + escaped + `","encryptedDatastr","` + iv + `"));`

	ctx := &evalContext{raw: page}
	got := queryRule(kettleContentRule, ctx).first()
	if !strings.Contains(got, "郁闲") || !strings.Contains(got, "<p>") {
		t.Fatalf("rule did not decrypt chapter, got %.300q", got)
	}
	if strings.Contains(got, `\u002b`) {
		t.Fatal("JS escapes not restored")
	}
	t.Logf("decrypted %d chars via rule, prefix: %s", len([]rune(got)), firstRunes(got, 40))
}
