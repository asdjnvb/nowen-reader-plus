package source

import (
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"github.com/google/uuid"
	"github.com/nowen-reader/nowen-reader/internal/config"
)

// Instance is an admin-configured source endpoint. The Provider field selects
// a registered adapter factory; Options carry adapter-specific settings.
type Instance struct {
	ID       string `json:"id"`
	Provider string `json:"provider"`
	Name     string `json:"name"`
	BaseURL  string `json:"baseUrl"`
	Enabled  bool   `json:"enabled"`
	Adult    bool   `json:"adult,omitempty"`
	// Group lets the user bucket sources (e.g. by genre or site family) so
	// search and discover can target one bucket. Empty means "未分组".
	Group   string            `json:"group,omitempty"`
	Options map[string]string `json:"options,omitempty"`
}

// FailedSourceGroup is where sources land automatically after a failed verify.
const FailedSourceGroup = "校验失败"

// UngroupedFilter is the sentinel a caller passes as the group filter to mean
// "only sources that belong to no group". An empty string keeps meaning "no
// filter at all", so the two cases need distinct values.
const UngroupedFilter = "__ungrouped__"

// Factory builds a Provider bound to one configured instance.
type Factory func(Instance) (Provider, error)

var (
	factoryMu sync.RWMutex
	factories = map[string]Factory{}
	descs     = map[string]Descriptor{}

	instanceMu sync.RWMutex
	instances  []Instance
)

// RegisterFactory registers an adapter type. Built-ins register themselves in
// init(); duplicate IDs are rejected to avoid shadowing.
func RegisterFactory(id string, descriptor Descriptor, factory Factory) error {
	if id == "" || factory == nil {
		return fmt.Errorf("factory requires an id and a constructor")
	}
	if descriptor.ID == "" {
		descriptor.ID = id
	}
	factoryMu.Lock()
	defer factoryMu.Unlock()
	if _, exists := factories[id]; exists {
		return fmt.Errorf("source provider %q already registered", id)
	}
	factories[id] = factory
	descs[id] = descriptor
	return nil
}

// RegisteredProviders lists adapter types available for configuration.
func RegisteredProviders() []Descriptor {
	factoryMu.RLock()
	defer factoryMu.RUnlock()
	result := make([]Descriptor, 0, len(descs))
	for _, descriptor := range descs {
		result = append(result, descriptor)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].ID < result[j].ID })
	return result
}

// NewProvider constructs the adapter for an instance.
func NewProvider(instance Instance) (Provider, error) {
	factoryMu.RLock()
	factory, ok := factories[instance.Provider]
	factoryMu.RUnlock()
	if !ok {
		return nil, fmt.Errorf("unknown source provider %q", instance.Provider)
	}
	return factory(instance)
}

// InstancesPath returns the JSON file holding source instances.
func InstancesPath() string {
	return filepath.Join(config.DataDir(), "sources.json")
}

func loadInstancesLocked() error {
	if instances != nil {
		return nil
	}
	data, err := os.ReadFile(InstancesPath())
	if err != nil {
		if os.IsNotExist(err) {
			instances = []Instance{}
			return nil
		}
		return err
	}
	if err := json.Unmarshal(data, &instances); err != nil {
		return fmt.Errorf("parse sources.json: %w", err)
	}
	if instances == nil {
		instances = []Instance{}
	}
	return nil
}

// ListInstances returns a copy of all configured instances.
func ListInstances() ([]Instance, error) {
	instanceMu.Lock()
	defer instanceMu.Unlock()
	if err := loadInstancesLocked(); err != nil {
		return nil, err
	}
	result := make([]Instance, len(instances))
	copy(result, instances)
	sort.Slice(result, func(i, j int) bool { return result[i].Name < result[j].Name })
	return result, nil
}

// GetInstance looks up one instance by ID.
func GetInstance(id string) (Instance, bool, error) {
	instanceMu.Lock()
	defer instanceMu.Unlock()
	if err := loadInstancesLocked(); err != nil {
		return Instance{}, false, err
	}
	for _, instance := range instances {
		if instance.ID == id {
			return instance, true, nil
		}
	}
	return Instance{}, false, nil
}

func validateInstance(instance Instance) error {
	instance.ID = strings.TrimSpace(instance.ID)
	instance.Provider = strings.TrimSpace(instance.Provider)
	instance.Name = strings.TrimSpace(instance.Name)
	instance.BaseURL = strings.TrimSpace(instance.BaseURL)
	if instance.Provider == "" || instance.Name == "" || instance.BaseURL == "" {
		return fmt.Errorf("provider, name and baseUrl are required")
	}
	factoryMu.RLock()
	_, ok := factories[instance.Provider]
	factoryMu.RUnlock()
	if !ok {
		return fmt.Errorf("unknown source provider %q", instance.Provider)
	}
	parsed, err := url.Parse(instance.BaseURL)
	if err != nil {
		return fmt.Errorf("invalid baseUrl: %w", err)
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" || parsed.Host == "" {
		return fmt.Errorf("baseUrl must be an absolute http(s) URL")
	}
	return nil
}

func persistInstancesLocked() error {
	path := InstancesPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(instances, "", "  ")
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	// The set of names that count as "a site name, not a book title" is derived
	// from this list, so it has to follow every edit.
	InvalidateSiteNameCache()
	return nil
}

// SaveInstance creates or updates an instance and persists the list.
func SaveInstance(instance Instance) (Instance, error) {
	instanceMu.Lock()
	defer instanceMu.Unlock()
	if err := loadInstancesLocked(); err != nil {
		return Instance{}, err
	}
	// Built-in adapters (Bika / JM) know their own default endpoint, so the
	// admin does not have to fill a URL they cannot guess. An explicit value
	// still wins.
	if strings.TrimSpace(instance.BaseURL) == "" {
		if fallback := DefaultBaseURL(instance.Provider); fallback != "" {
			instance.BaseURL = fallback
		}
	}
	if err := validateInstance(instance); err != nil {
		return Instance{}, err
	}
	if instance.ID == "" {
		instance.ID = uuid.NewString()
	}
	if instance.Options == nil {
		instance.Options = map[string]string{}
	}
	replaced := false
	for i := range instances {
		if instances[i].ID == instance.ID {
			instances[i] = instance
			replaced = true
			break
		}
	}
	if !replaced {
		instances = append(instances, instance)
	}
	if err := persistInstancesLocked(); err != nil {
		return Instance{}, err
	}
	return instance, nil
}

// DeleteInstance removes an instance by ID.
func DeleteInstance(id string) error {
	instanceMu.Lock()
	defer instanceMu.Unlock()
	if err := loadInstancesLocked(); err != nil {
		return err
	}
	kept := instances[:0]
	found := false
	for _, instance := range instances {
		if instance.ID == id {
			found = true
			continue
		}
		kept = append(kept, instance)
	}
	if !found {
		return fmt.Errorf("source instance not found")
	}
	instances = kept
	return persistInstancesLocked()
}
