package source

import "testing"

func TestVirtualIDRoundTrip(t *testing.T) {
	for _, ref := range []string{
		"book-1",
		"https://example.com/books/测试?x=1&y=2",
		"/book/1",
	} {
		id := VirtualID("instance-123", ref)
		instanceID, decoded, ok := ParseVirtualID(id)
		if !ok || instanceID != "instance-123" || decoded != ref {
			t.Fatalf("round trip failed for %q: %q %q %v", ref, instanceID, decoded, ok)
		}
		if !IsVirtualID(id) {
			t.Fatalf("expected virtual ID: %s", id)
		}
	}

	for _, invalid := range []string{"", "comic-id", "online:", "online:only-instance", "online:instance:!!!"} {
		if IsVirtualID(invalid) {
			t.Fatalf("unexpected virtual ID: %s", invalid)
		}
	}
}
