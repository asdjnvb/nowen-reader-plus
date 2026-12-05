package source

import (
	"path/filepath"
	"testing"
	"time"
)

func hitIDs(hits []SourceHit) []string {
	ids := make([]string, 0, len(hits))
	for _, hit := range hits {
		ids = append(ids, hit.InstanceID)
	}
	return ids
}

func TestSortHitsByLatencyPutsFastestFirst(t *testing.T) {
	hits := []SourceHit{
		{InstanceID: "slow", LatencyMS: 900},
		{InstanceID: "unknown"},
		{InstanceID: "fast", LatencyMS: 120},
		{InstanceID: "mid", LatencyMS: 400},
	}
	SortHitsByLatency(hits)

	want := []string{"fast", "mid", "slow", "unknown"}
	got := hitIDs(hits)
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
}

func TestRefreshHitLatencyReadsHealthRecords(t *testing.T) {
	SetSourceHealthPath(filepath.Join(t.TempDir(), "source-health.json"))
	defer SetSourceHealthPath("")

	RecordSourceResult("fast", true, 120*time.Millisecond, nil)
	RecordSourceResult("slow", true, 900*time.Millisecond, nil)

	hits := []SourceHit{
		{InstanceID: "slow"},
		{InstanceID: "never-answered"},
		{InstanceID: "fast"},
	}
	RefreshHitLatency(hits)

	want := []string{"fast", "slow", "never-answered"}
	got := hitIDs(hits)
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("order = %v, want %v", got, want)
		}
	}
	if hits[0].LatencyMS != 120 {
		t.Fatalf("fast latency = %d, want 120", hits[0].LatencyMS)
	}
	if hits[1].LatencyMS != 900 {
		t.Fatalf("slow latency = %d, want 900", hits[1].LatencyMS)
	}
	if hits[2].LatencyMS != 0 {
		t.Fatalf("unmeasured source latency = %d, want 0", hits[2].LatencyMS)
	}
}
