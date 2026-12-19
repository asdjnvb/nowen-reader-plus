package source

// Binary compatibility helpers for the Legado `java.createSymmetricCrypto(...)`
// API. A handful of book sources encrypt their chapter text (or request
// tokens) with AES and call this from a JavaScript rule. Until now the JS
// engine exposed a stub that always threw, so those rules silently failed.
// This file implements the common AES transformations/paddings natively.

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"strings"
)

type aesMode int

const (
	aesModeCBC aesMode = iota
	aesModeECB
	aesModeCTR
	aesModeCFB
	aesModeOFB
)

type aesPadding int

const (
	padPKCS aesPadding = iota // PKCS5 / PKCS7 (identical for 16-byte AES blocks)
	padZero                   // ZeroPadding: trailing 0x00 bytes
	padNone                   // NoPadding / ISO10126 (encrypt pads; decrypt leaves bytes)
)

// symmetricCrypto is the Go side of a Legado SymmetricCrypto object. The JS
// engine builds one per createSymmetricCrypto call.
type symmetricCrypto struct {
	block  cipher.Block
	mode   aesMode
	pad    aesPadding
	iv     []byte
	err    error // construction error, surfaced from every method
}

// newSymmetricCrypto parses a JCE-style transformation such as
// "AES/CBC/PKCS5Padding", "AES/ECB/NoPadding", "AES" (defaults below).
func newSymmetricCrypto(transformation string, key, iv []byte) *symmetricCrypto {
	c := &symmetricCrypto{}
	t := strings.TrimSpace(transformation)
	if t == "" {
		t = "AES"
	}
	parts := strings.Split(t, "/")
	alg := strings.ToUpper(strings.TrimSpace(parts[0]))
	if alg != "AES" {
		c.err = fmt.Errorf("unsupported symmetric algorithm: %s", alg)
		return c
	}
	c.mode = aesModeCBC // Legado default for AES
	if len(parts) >= 2 {
		switch strings.ToUpper(strings.TrimSpace(parts[1])) {
		case "CBC":
			c.mode = aesModeCBC
		case "ECB":
			c.mode = aesModeECB
		case "CTR":
			c.mode = aesModeCTR
		case "CFB":
			c.mode = aesModeCFB
		case "OFB":
			c.mode = aesModeOFB
		default:
			c.err = fmt.Errorf("unsupported AES mode: %s", parts[1])
			return c
		}
	}
	padName := "PKCS5Padding"
	if len(parts) >= 3 {
		padName = strings.TrimSpace(parts[2])
	}
	switch strings.ToUpper(padName) {
	case "PKCS5PADDING", "PKCS7PADDING", "PKCS5", "PKCS7":
		c.pad = padPKCS
	case "ZEROPADDING", "ZERO", "TRAILINGZEROBYTE":
		c.pad = padZero
	case "NOPADDING", "NO", "ISO10126PADDING":
		c.pad = padNone
	default:
		c.err = fmt.Errorf("unsupported AES padding: %s", padName)
		return c
	}
	if len(key) != 16 && len(key) != 24 && len(key) != 32 {
		c.err = fmt.Errorf("invalid AES key length: %d", len(key))
		return c
	}
	c.block, c.err = aes.NewCipher(key)
	if c.err != nil {
		return c
	}
	// ECB needs no IV. Stream modes need a full block IV.
	if c.mode != aesModeECB {
		if len(iv) < aes.BlockSize {
			c.err = fmt.Errorf("invalid AES IV length: %d", len(iv))
			return c
		}
		c.iv = append([]byte(nil), iv[:aes.BlockSize]...)
	}
	return c
}

// applyPadding pads plaintext to a multiple of the AES block size.
func (c *symmetricCrypto) applyPadding(data []byte) []byte {
	switch c.pad {
	case padZero:
		if rem := len(data) % aes.BlockSize; rem != 0 {
			data = append(data, make([]byte, aes.BlockSize-rem)...)
		}
		return data
	case padNone:
		// Caller of ECB/CBC with NoPadding must supply aligned data. If it is
		// not aligned, pad with zeros so the cipher never panics.
		if rem := len(data) % aes.BlockSize; rem != 0 {
			data = append(data, make([]byte, aes.BlockSize-rem)...)
		}
		return data
	default: // PKCS5/7
		n := aes.BlockSize - len(data)%aes.BlockSize
		return append(data, bytesRepeat(byte(n), n)...)
	}
}

func bytesRepeat(b byte, n int) []byte {
	out := make([]byte, n)
	for i := range out {
		out[i] = b
	}
	return out
}

func (c *symmetricCrypto) stripPadding(data []byte) []byte {
	switch c.pad {
	case padZero:
		return bytes.TrimRight(data, "\x00")
	case padPKCS:
		if len(data) == 0 {
			return data
		}
		n := int(data[len(data)-1])
		if n > 0 && n <= aes.BlockSize && n <= len(data) {
			valid := true
			for _, v := range data[len(data)-n:] {
				if int(v) != n {
					valid = false
					break
				}
			}
			if valid {
				return data[:len(data)-n]
			}
		}
		return data
	default: // NoPadding / ISO10126 keep raw bytes
		return data
	}
}

func (c *symmetricCrypto) encryptBytes(plain []byte) ([]byte, error) {
	if c.err != nil {
		return nil, c.err
	}
	padded := c.applyPadding(append([]byte(nil), plain...))
	out := make([]byte, len(padded))
	switch c.mode {
	case aesModeCBC:
		cipher.NewCBCEncrypter(c.block, c.iv).CryptBlocks(out, padded)
	case aesModeECB:
		for off := 0; off < len(padded); off += aes.BlockSize {
			c.block.Encrypt(out[off:off+aes.BlockSize], padded[off:off+aes.BlockSize])
		}
	case aesModeCTR:
		cipher.NewCTR(c.block, c.iv).XORKeyStream(out, plain) // stream: no padding
		out = out[:len(plain)]
	case aesModeCFB:
		cipher.NewCFBEncrypter(c.block, c.iv).XORKeyStream(out, plain)
		out = out[:len(plain)]
	case aesModeOFB:
		cipher.NewOFB(c.block, c.iv).XORKeyStream(out, plain)
		out = out[:len(plain)]
	}
	return out, nil
}

func (c *symmetricCrypto) decryptBytes(encrypted []byte) ([]byte, error) {
	if c.err != nil {
		return nil, c.err
	}
	switch c.mode {
	case aesModeCTR, aesModeCFB, aesModeOFB:
		out := make([]byte, len(encrypted))
		switch c.mode {
		case aesModeCTR:
			cipher.NewCTR(c.block, c.iv).XORKeyStream(out, encrypted)
		case aesModeCFB:
			cipher.NewCFBDecrypter(c.block, c.iv).XORKeyStream(out, encrypted)
		case aesModeOFB:
			cipher.NewOFB(c.block, c.iv).XORKeyStream(out, encrypted)
		}
		return out, nil
	default:
		if len(encrypted) == 0 || len(encrypted)%aes.BlockSize != 0 {
			return nil, fmt.Errorf("ciphertext length %d is not a multiple of block size", len(encrypted))
		}
		out := make([]byte, len(encrypted))
		if c.mode == aesModeCBC {
			cipher.NewCBCDecrypter(c.block, c.iv).CryptBlocks(out, encrypted)
		} else { // ECB
			for off := 0; off < len(encrypted); off += aes.BlockSize {
				c.block.Decrypt(out[off:off+aes.BlockSize], encrypted[off:off+aes.BlockSize])
			}
		}
		return c.stripPadding(out), nil
	}
}

// The methods below mirror Legado's SymmetricCrypto JS surface. They accept
// and return strings so goja can bind them directly.

func (c *symmetricCrypto) decryptStr(cipherText string) string {
	data, err := decodeCipherInput(cipherText)
	if err != nil {
		return ""
	}
	plain, err := c.decryptBytes(data)
	if err != nil {
		return ""
	}
	return string(plain)
}

func (c *symmetricCrypto) decryptBase64(cipherText string) string {
	plain, err := c.decryptBytes(decodeBase64OrRaw(cipherText))
	if err != nil {
		return ""
	}
	return base64.StdEncoding.EncodeToString(plain)
}

func (c *symmetricCrypto) decryptHex(cipherText string) string {
	plain, err := c.decryptBytes(decodeHexOrRaw(cipherText))
	if err != nil {
		return ""
	}
	return hex.EncodeToString(plain)
}

func (c *symmetricCrypto) decrypt(cipherText string) string {
	return c.decryptBase64(cipherText)
}

func (c *symmetricCrypto) encryptBase64(plainText string) string {
	out, err := c.encryptBytes([]byte(plainText))
	if err != nil {
		return ""
	}
	return base64.StdEncoding.EncodeToString(out)
}

func (c *symmetricCrypto) encryptBase64UrlSafe(plainText string) string {
	out, err := c.encryptBytes([]byte(plainText))
	if err != nil {
		return ""
	}
	return base64.URLEncoding.EncodeToString(out)
}

func (c *symmetricCrypto) encryptHex(plainText string) string {
	out, err := c.encryptBytes([]byte(plainText))
	if err != nil {
		return ""
	}
	return hex.EncodeToString(out)
}

func (c *symmetricCrypto) encrypt(plainText string) string {
	return c.encryptBase64(plainText)
}

// decodeCipherInput prefers base64 (Legado hands encrypted payloads as
// base64 strings), falling back to hex and raw UTF-8.
func decodeCipherInput(raw string) ([]byte, error) {
	s := strings.TrimSpace(raw)
	if data, err := base64.StdEncoding.DecodeString(s); err == nil && len(data) > 0 {
		return data, nil
	}
	if data, err := hex.DecodeString(strings.TrimPrefix(s, "0x")); err == nil && len(data) > 0 {
		return data, nil
	}
	return []byte(s), nil
}

func decodeBase64OrRaw(raw string) []byte {
	if data, err := decodeBase64Loose(raw); err == nil {
		return data
	}
	return []byte(raw)
}

func decodeHexOrRaw(raw string) []byte {
	if data, err := hex.DecodeString(strings.TrimPrefix(strings.TrimSpace(raw), "0x")); err == nil {
		return data
	}
	return []byte(raw)
}
