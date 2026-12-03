package source

import (
	"encoding/base64"
	"strings"
)

// VirtualIDPrefix marks comics that live in an online source rather than the
// local library. Virtual IDs are accepted by the existing /api/comics/*
// endpoints so the original reader views can render online books unchanged.
const VirtualIDPrefix = "online:"

// VirtualID builds a provider-scoped virtual comic ID.
func VirtualID(instanceID, bookRef string) string {
	return VirtualIDPrefix + instanceID + ":" + EncodeRef(bookRef)
}

// ParseVirtualID splits a virtual comic ID into its instance ID and raw book
// reference. The third value reports whether the ID has the expected shape.
func ParseVirtualID(id string) (instanceID, bookRef string, ok bool) {
	if !strings.HasPrefix(id, VirtualIDPrefix) {
		return "", "", false
	}
	parts := strings.SplitN(strings.TrimPrefix(id, VirtualIDPrefix), ":", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return "", "", false
	}
	ref, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil || len(ref) == 0 {
		return "", "", false
	}
	return parts[0], string(ref), true
}

// IsVirtualID reports whether id refers to an online source book.
func IsVirtualID(id string) bool {
	_, _, ok := ParseVirtualID(id)
	return ok
}
