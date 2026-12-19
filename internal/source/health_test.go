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

// 按用户要求：连续失败不再把书源踢出搜索（不自动暂停）。健康记录仍照常累计，
// 仅作为诊断信息供前端按错误类型做「停用/删除/启用」决策。
func TestFailuresNeverParkSource(t *testing.T) {
	useTempHealth(t)
	id := "instance-a"
	for i := 0; i < healthFailureThreshold; i++ {
		RecordSourceResult(id, false, 10*time.Millisecond, errors.New("dial tcp: connection refused"))
		if ShouldSkipSource(id) {
			t.Fatalf("source was parked after %d failures; auto-park must stay disabled", i+1)
		}
	}
	record, ok := HealthOf(id)
	if !ok {
		t.Fatal("health record missing")
	}
	if record.ConsecutiveFailures != healthFailureThreshold {
		t.Fatalf("consecutive failures = %d, want %d", record.ConsecutiveFailures, healthFailureThreshold)
	}
	// 一次成功后计数归零，记录功能保持正常。
	RecordSourceResult(id, true, 120*time.Millisecond, nil)
	if ShouldSkipSource(id) {
		t.Fatal("a source must never be parked")
	}
	record, _ = HealthOf(id)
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
	if _, ok := HealthOf(id); !ok {
		t.Fatal("precondition: health record missing")
	}
	ResetSourceHealth(id)
	if _, ok := HealthOf(id); ok {
		t.Fatal("reset must clear the health record")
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
