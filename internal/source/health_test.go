package source

import (
	"errors"
	"path/filepath"
	"testing"
	"time"
)

func useTempHealth(t *testing.T) {
	t.Helper()
	SetSourceHealthPath(filepath.Join(t.TempDir(), "source-health.json"))
	t.Cleanup(func() {
		FlushSourceHealth()
		SetSourceHealthPath("")
	})
}

func TestParkedAfterConsecutiveRealFailures(t *testing.T) {
	useTempHealth(t)
	id := "instance-a"
	for i := 0; i < healthFailureThreshold; i++ {
		if ShouldSkipSource(id) {
			t.Fatalf("parked after %d failures, threshold is %d", i, healthFailureThreshold)
		}
		RecordSourceResult(id, false, 10*time.Millisecond, errors.New("dial tcp: connection refused"))
	}
	if !ShouldSkipSource(id) {
		t.Fatal("three real failures in a row should park the source")
	}
	// A single good answer brings it straight back.
	RecordSourceResult(id, true, 120*time.Millisecond, nil)
	if ShouldSkipSource(id) {
		t.Fatal("a successful request must un-park the source")
	}
	record, ok := HealthOf(id)
	if !ok {
		t.Fatal("health record missing")
	}
	if record.ConsecutiveFailures != 0 {
		t.Fatalf("consecutive failures = %d, want 0", record.ConsecutiveFailures)
	}
	if record.AvgLatencyMS != 120 {
		t.Fatalf("avg latency = %d, want 120", record.AvgLatencyMS)
	}
}

// A site that simply has no copy of the searched book is healthy; counting
// those would park half the library after a few niche queries.
func TestNoResultDoesNotCountAsFailure(t *testing.T) {
	useTempHealth(t)
	id := "instance-b"
	for i := 0; i < healthFailureThreshold*3; i++ {
		RecordSourceResult(id, false, time.Second, errors.New("no books found"))
	}
	if ShouldSkipSource(id) {
		t.Fatal("empty search results must not park a source")
	}
	if _, ok := HealthOf(id); ok {
		t.Fatal("empty results should leave no health record at all")
	}
}

func TestHealthRecordSurvivesFlush(t *testing.T) {
	useTempHealth(t)
	id := "instance-c"
	RecordSourceResult(id, false, time.Second, errors.New("500 internal server error"))
	FlushSourceHealth()

	// Drop the in-memory copy and read it back from disk.
	SetSourceHealthPath(SourceHealthPath())
	record, ok := HealthOf(id)
	if !ok {
		t.Fatal("record did not persist")
	}
	if record.Failure != 1 || record.ConsecutiveFailures != 1 {
		t.Fatalf("record = %+v, want one failure", record)
	}
	if record.LastError != "500 internal server error" {
		t.Fatalf("last error = %q", record.LastError)
	}
}

func TestResetSourceHealth(t *testing.T) {
	useTempHealth(t)
	id := "instance-d"
	for i := 0; i < healthFailureThreshold; i++ {
		RecordSourceResult(id, false, time.Second, errors.New("timeout"))
	}
	if !ShouldSkipSource(id) {
		t.Fatal("precondition failed")
	}
	ResetSourceHealth(id)
	if ShouldSkipSource(id) {
		t.Fatal("reset must put the source back into the fan-out")
	}
}

func TestCooldownExpires(t *testing.T) {
	useTempHealth(t)
	id := "instance-e"
	old := time.Now().Add(-2 * healthCooldown).Format(time.RFC3339)
	healthMu.Lock()
	_ = loadHealthLocked()
	healths[id] = &SourceHealth{
		InstanceID:          id,
		ConsecutiveFailures: healthFailureThreshold,
		LastFailAt:          old,
	}
	healthMu.Unlock()

	if ShouldSkipSource(id) {
		t.Fatal("a source whose last failure is older than the cooldown should be retried")
	}
}
