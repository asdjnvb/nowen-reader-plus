package source

import (
	"fmt"
	"sort"
	"sync"
)

var (
	providersMu sync.RWMutex
	providers   = map[string]Provider{}
)

// RegisterProvider adds a provider. Duplicate IDs are rejected so an admin
// cannot accidentally shadow a built-in source.
func RegisterProvider(provider Provider) error {
	if provider == nil {
		return fmt.Errorf("nil provider")
	}
	id := provider.Descriptor().ID
	if id == "" {
		return fmt.Errorf("provider has no id")
	}
	providersMu.Lock()
	defer providersMu.Unlock()
	if _, exists := providers[id]; exists {
		return fmt.Errorf("source provider %q already registered", id)
	}
	providers[id] = provider
	return nil
}

func GetProvider(id string) (Provider, bool) {
	providersMu.RLock()
	defer providersMu.RUnlock()
	provider, ok := providers[id]
	return provider, ok
}

func AllProviders() []Provider {
	providersMu.RLock()
	defer providersMu.RUnlock()
	result := make([]Provider, 0, len(providers))
	for _, provider := range providers {
		result = append(result, provider)
	}
	sort.Slice(result, func(i, j int) bool {
		return result[i].Descriptor().ID < result[j].Descriptor().ID
	})
	return result
}

func AllDescriptors() []Descriptor {
	all := AllProviders()
	result := make([]Descriptor, 0, len(all))
	for _, provider := range all {
		result = append(result, provider.Descriptor())
	}
	return result
}
