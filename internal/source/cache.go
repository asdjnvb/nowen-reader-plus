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
//
// An entry either sits in the flat directory (owner "") or inside a per-owner
// shard. Shelf books use shards so every snapshot of one book shares a
// directory and can be dropped together when that book is deleted.
//
// TTL == 0 means "never expires": durable shards keep their entries across
// restarts until the owning book goes away or the cache is cleared.
type Cache struct {
	Dir string
	TTL time.Duration
	mu  sync.Mutex
}

func NewCache(dir string, ttl time.Duration) *Cache {
	if ttl < 0 {
		ttl = 0
	}
	return &Cache{Dir: dir, TTL: ttl}
}

// path resolves one entry. Owner "" is the shared, TTL-bound area.
func (c *Cache) path(owner, key string) string {
	sum := sha256.Sum256([]byte(key))
	name := hex.EncodeToString(sum[:]) + ".cache"
	if owner == "" {
		return filepath.Join(c.Dir, name)
	}
	return filepath.Join(c.Dir, owner, name)
}

func (c *Cache) Get(key string) ([]byte, bool) {
	data, _, ok := c.GetInWithAge("", key)
	return data, ok
}

func (c *Cache) Put(key string, data []byte) error {
	return c.PutIn("", key, data)
}

func (c *Cache) Delete(key string) error {
	return c.DeleteIn("", key)
}

// GetIn reads one sharded entry.
func (c *Cache) GetIn(owner, key string) ([]byte, bool) {
	data, _, ok := c.GetInWithAge(owner, key)
	return data, ok
}

// GetInWithAge also reports how old the entry is, which lets callers serve a
// stale copy immediately and refresh it in the background.
func (c *Cache) GetInWithAge(owner, key string) ([]byte, time.Duration, bool) {
	if c == nil || c.Dir == "" {
		return nil, 0, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	path := c.path(owner, key)
	info, err := os.Stat(path)
	if err != nil || info.IsDir() {
		return nil, 0, false
	}
	age := time.Since(info.ModTime())
	if c.TTL > 0 && age > c.TTL {
		_ = os.Remove(path)
		return nil, 0, false
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, 0, false
	}
	return data, age, true
}

// PutIn writes one sharded entry, creating its directory on first use.
func (c *Cache) PutIn(owner, key string, data []byte) error {
	if c == nil || c.Dir == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	path := c.path(owner, key)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	return os.WriteFile(path, data, 0o600)
}

// DeleteIn drops one sharded entry. It is used by the "reload chapter" and
// "refresh book" actions so a bad response can be replaced without waiting for
// the TTL to expire.
func (c *Cache) DeleteIn(owner, key string) error {
	if c == nil || c.Dir == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	err := os.Remove(c.path(owner, key))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

// RemoveOwner drops a whole shard, i.e. every snapshot of one book.
func (c *Cache) RemoveOwner(owner string) error {
	if c == nil || c.Dir == "" || owner == "" {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	return os.RemoveAll(filepath.Join(c.Dir, owner))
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
		if err := os.RemoveAll(filepath.Join(c.Dir, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

// Stats counts entries and bytes, including the per-owner shards.
func (c *Cache) Stats() (int, int64) {
	if c == nil || c.Dir == "" {
		return 0, 0
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	count, size := 0, int64(0)
	err := filepath.WalkDir(c.Dir, func(path string, entry os.DirEntry, walkErr error) error {
		if walkErr != nil || entry.IsDir() {
			return nil
		}
		if info, err := entry.Info(); err == nil {
			count++
			size += info.Size()
		}
		return nil
	})
	if err != nil {
		return 0, 0
	}
	return count, size
}
