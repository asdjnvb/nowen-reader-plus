package source

import (
	"encoding/base64"
	"os"
	"strings"
	"testing"
)

func TestSymmetricCryptoRealBiqugeChapter(t *testing.T) {
	// Real ciphertext captured from kettlerunsports.org (倚天中文网, a biquge
	// clone). The page embeds: x("<data>", "encryptedDatastr", "<iv>") where
	// x() is AES-CBC + ZeroPadding. This is the exact case that used to fail
	// because createSymmetricCrypto was a throwing stub.
	raw, err := os.ReadFile("testdata/biquge_aes_cipher.txt")
	if err != nil {
		t.Fatalf("read cipher fixture: %v", err)
	}
	cipherText := strings.TrimSpace(string(raw))
	iv := "8Zd7/3Azar6MgKC72gz68w=="
	ivBytes, err := base64.StdEncoding.DecodeString(iv)
	if err != nil {
		t.Fatalf("decode iv: %v", err)
	}

	c := newSymmetricCrypto("AES/CBC/ZeroPadding", []byte("encryptedDatastr"), ivBytes)
	plain := c.decryptStr(cipherText)
	if plain == "" {
		t.Fatal("decryptStr returned empty — AES decryption failed")
	}
	if !strings.Contains(plain, "郁闲") || !strings.Contains(plain, "<p>") {
		t.Fatalf("decryption did not produce expected Chinese chapter text. got: %.200q", plain)
	}
	// ZeroPadding must not leak trailing NUL bytes.
	if strings.ContainsRune(plain, 0) {
		t.Fatal("decrypted text contains NUL bytes (ZeroPadding not stripped)")
	}
	t.Logf("decrypted %d chars, prefix: %s", len(plain), firstRunes(plain, 40))
}

func TestSymmetricCryptoPKCS5RoundTrip(t *testing.T) {
	key := []byte("0123456789abcdef") // 16 bytes
	iv := []byte("abcdef0123456789")
	c := newSymmetricCrypto("AES/CBC/PKCS5Padding", key, iv)
	plain := "第一章 测试章节\n这是一段中文正文，用于验证 AES 加解密往返是否正确。"
	enc := c.encryptBase64(plain)
	if enc == "" {
		t.Fatal("encryptBase64 returned empty")
	}
	dec := c.decryptStr(enc)
	if dec != plain {
		t.Fatalf("round trip mismatch: got %q want %q", dec, plain)
	}
	// decryptBase64 should return base64 of the plaintext bytes.
	wantB64 := base64.StdEncoding.EncodeToString([]byte(plain))
	if got := c.decryptBase64(enc); got != wantB64 {
		t.Fatalf("decryptBase64 mismatch: got %q want %q", got, wantB64)
	}
}

func TestSymmetricCryptoECBAndModes(t *testing.T) {
	key := []byte("0123456789abcdef")
	iv := []byte("abcdef0123456789")
	for _, trans := range []string{
		"AES/CBC/PKCS5Padding",
		"AES/ECB/PKCS5Padding",
		"AES/CBC/ZeroPadding",
		"AES/CBC/NoPadding",
		"AES/CTR/NoPadding",
		"AES/CFB/NoPadding",
		"AES/OFB/NoPadding",
	} {
		c := newSymmetricCrypto(trans, key, iv)
		if c.err != nil {
			t.Errorf("%s: construct failed: %v", trans, c.err)
			continue
		}
		plain := "Hello 世界! This is a test string with length varying."
		// NoPadding does not strip padding on decrypt, so use block-aligned
		// plaintext for that mode to keep the round trip exact.
		if strings.Contains(trans, "NoPadding") {
			plain = "0123456789abcdef0123456789abcdef" // 32 bytes, 2 blocks
		}
		enc := c.encryptBase64(plain)
		dec := c.decryptStr(enc)
		if dec != plain {
			t.Errorf("%s: round trip mismatch got %q want %q", trans, dec, plain)
		}
	}
}

func firstRunes(s string, n int) string {
	r := []rune(s)
	if len(r) > n {
		r = r[:n]
	}
	return string(r)
}
