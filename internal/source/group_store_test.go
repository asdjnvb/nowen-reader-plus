package source

import (
	"path/filepath"
	"testing"
)

func TestDeclaredGroupsRoundTrip(t *testing.T) {
	SetSourceGroupsPath(filepath.Join(t.TempDir(), "source-groups.json"))
	t.Cleanup(func() { SetSourceGroupsPath("") })

	if got := ListDeclaredGroups(); len(got) != 0 {
		t.Fatalf("a fresh store must be empty, got %v", got)
	}
	if err := AddDeclaredGroup("  备用源  "); err != nil {
		t.Fatalf("add: %v", err)
	}
	if err := AddDeclaredGroup("备用源"); err != nil {
		t.Fatalf("adding the same name twice should be a no-op: %v", err)
	}
	got := ListDeclaredGroups()
	if len(got) != 1 || got[0] != "备用源" {
		t.Fatalf("declared groups = %v, want [备用源]", got)
	}
	if err := RemoveDeclaredGroup("备用源"); err != nil {
		t.Fatalf("remove: %v", err)
	}
	if got := ListDeclaredGroups(); len(got) != 0 {
		t.Fatalf("remove left %v", got)
	}
}
