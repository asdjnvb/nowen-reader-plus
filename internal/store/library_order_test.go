package store

import (
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/model"
)

func seedOrderLibrary(t *testing.T, id, name string) {
	t.Helper()
	err := CreateLibrary(&model.Library{
		ID:            id,
		Name:          name,
		Type:          "novel",
		RootPath:      t.TempDir(),
		Enabled:       true,
		DefaultAccess: "private",
	})
	if err != nil {
		t.Fatalf("CreateLibrary(%s): %v", id, err)
	}
}

func libraryOrder(t *testing.T) []string {
	t.Helper()
	libraries, err := GetAllLibraries()
	if err != nil {
		t.Fatalf("GetAllLibraries: %v", err)
	}
	ids := make([]string, 0, len(libraries))
	for i, lib := range libraries {
		if lib.SortOrder != i {
			t.Fatalf("library %s sortOrder = %d, want %d", lib.ID, lib.SortOrder, i)
		}
		ids = append(ids, lib.ID)
	}
	return ids
}

func TestReorderLibrariesFullOrder(t *testing.T) {
	setupTestDB(t)
	seedOrderLibrary(t, "lib-a", "A")
	seedOrderLibrary(t, "lib-b", "B")
	seedOrderLibrary(t, "lib-c", "C")

	if err := ReorderLibraries([]string{"lib-c", "lib-a", "lib-b"}); err != nil {
		t.Fatalf("ReorderLibraries: %v", err)
	}

	got := libraryOrder(t)
	want := []string{"lib-c", "lib-a", "lib-b"}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
}

// 只传部分 ID：其余书库按原有相对顺序追加到末尾，不产生顺序空洞。
func TestReorderLibrariesPartialKeepsRemainder(t *testing.T) {
	setupTestDB(t)
	seedOrderLibrary(t, "lib-a", "A")
	seedOrderLibrary(t, "lib-b", "B")
	seedOrderLibrary(t, "lib-c", "C")

	if err := ReorderLibraries([]string{"lib-c", "lib-a", "lib-b"}); err != nil {
		t.Fatalf("ReorderLibraries: %v", err)
	}
	if err := ReorderLibraries([]string{"lib-b"}); err != nil {
		t.Fatalf("ReorderLibraries partial: %v", err)
	}

	got := libraryOrder(t)
	want := []string{"lib-b", "lib-c", "lib-a"}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
}

// 未知 ID 与重复 ID 被忽略，不影响已有书库顺序。
func TestReorderLibrariesIgnoresInvalidIDs(t *testing.T) {
	setupTestDB(t)
	seedOrderLibrary(t, "lib-a", "A")
	seedOrderLibrary(t, "lib-b", "B")

	if err := ReorderLibraries([]string{"missing", "lib-b", "lib-b", "  "}); err != nil {
		t.Fatalf("ReorderLibraries: %v", err)
	}

	got := libraryOrder(t)
	want := []string{"lib-b", "lib-a"}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
}
