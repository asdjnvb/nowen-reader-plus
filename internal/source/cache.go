package source

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// Cache is a TTL file cache for manifests, chapter text and proxied images.
// Keys are hashed so provider refs can contain arbitrary characters.
type Cache struct {
	Dir string
	TTL time.Duration
	mu  sync.Mutex
}

func NewCache(dir string, ttl time.Duration) *Cache {
	if ttl <= 0 {
		ttl = time.Hour
	}
	return &Cache{Dir: dir, TTL: ttl}
}

func (c *Cache) path(key string) string {
	sum := sha256.Sum256([]byte(key))
	return filepath.Join(c.Dir, hex.EncodeToString(sum[:])+".cache")
}

func (c *Cache) Get(key string) ([]byte, bool) {
	if c == nil || c.Dir == "" {
		return nil, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	info, err := os.Stat(c.path(key))
	if err != nil || info.IsDir() {
		return nil, false
	}
	if c.TTL > 0 && time.Since(info.ModTime()) > c.TTL {
		_ = os.Remove(c.path(key))
		return nil, false
	}
	data, err := os.ReadFile(c.path(key))
	if err != nil {
		return nil, false
	}
	return data, true
}

func (c *Cache) Put(key string, data []byte) error {
	if c == nil || c.Dir == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := os.MkdirAll(c.Dir, 0o755); err != nil {
		return err
	}
	return os.WriteFile(c.path(key), data, 0o600)
}

// Delete drops one cached entry. It is used by the "reload chapter" action so
// a bad response can be replaced without waiting for the TTL to expire.
func (c *Cache) Delete(key string) error {
	if c == nil || c.Dir == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	err := os.Remove(c.path(key))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

func (c *Cache) Clear() error {
	if c == nil || c.Dir == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	entries, err := os.ReadDir(c.Dir)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		if err := os.Remove(filepath.Join(c.Dir, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

func (c *Cache) Stats() (int, int64) {
	if c == nil || c.Dir == "" {
		return 0, 0
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	entries, err := os.ReadDir(c.Dir)
	if err != nil {
		return 0, 0
	}
	count, size := 0, int64(0)
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		if info, err := entry.Info(); err == nil {
			count++
			size += info.Size()
		}
	}
	return count, size
}
