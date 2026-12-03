package store

import (
	"crypto/sha1"
	"encoding/hex"
	"os"
	"path/filepath"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// Online book covers are mirrored to disk when a book is added to the shelf so
// the library keeps rendering even when the upstream site blocks hotlinking or
// is temporarily unreachable.

var coverExtensions = []string{".jpg", ".png", ".gif", ".webp", ".bin"}

func onlineCoverDir() string {
	return filepath.Join(config.DataDir(), "online-covers")
}

func onlineCoverStem(id string) string {
	sum := sha1.Sum([]byte(id))
	return hex.EncodeToString(sum[:])
}

func coverExtension(data []byte) string {
	switch {
	case len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF:
		return ".jpg"
	case len(data) >= 8 && string(data[:8]) == "\x89PNG\r\n\x1a\n":
		return ".png"
	case len(data) >= 6 && (string(data[:6]) == "GIF87a" || string(data[:6]) == "GIF89a"):
		return ".gif"
	case len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP":
		return ".webp"
	}
	return ".bin"
}

func coverMediaType(ext string) string {
	switch ext {
	case ".jpg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	}
	return "application/octet-stream"
}

// SaveOnlineCover mirrors a downloaded cover to the data directory. Stale files
// with a different extension are removed so lookups stay unambiguous.
func SaveOnlineCover(id string, data []byte) (string, error) {
	if id == "" || len(data) == 0 {
		return "", os.ErrInvalid
	}
	dir := onlineCoverDir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	stem := onlineCoverStem(id)
	ext := coverExtension(data)
	path := filepath.Join(dir, stem+ext)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return "", err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	for _, candidate := range coverExtensions {
		if candidate == ext {
			continue
		}
		_ = os.Remove(filepath.Join(dir, stem+candidate))
	}
	return path, nil
}

// LoadOnlineCover returns the mirrored cover and its media type.
func LoadOnlineCover(id string) ([]byte, string, bool) {
	if id == "" {
		return nil, "", false
	}
	stem := onlineCoverStem(id)
	for _, ext := range coverExtensions {
		data, err := os.ReadFile(filepath.Join(onlineCoverDir(), stem+ext))
		if err == nil && len(data) > 0 {
			return data, coverMediaType(ext), true
		}
	}
	return nil, "", false
}

// HasOnlineCover reports whether a mirrored cover exists on disk.
func HasOnlineCover(id string) bool {
	_, _, ok := LoadOnlineCover(id)
	return ok
}
