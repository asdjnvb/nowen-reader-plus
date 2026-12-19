package source

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// healthFailureThreshold is the consecutive-failure count shown in the UI as
// a hint. It no longer parks a source: by user request, a failing source stays
// in the aggregated fan-out and is only acted on explicitly (disable/delete/
// enable) based on the reported error type. "no books found" is still not an
// error — the rules ran, the site simply has no copy of that book.
const healthFailureThreshold = 3

// healthCooldown is retained for record-keeping only; it no longer removes a
// source from search. Kept as a variable so existing tests/tunables compile.
var healthCooldown = 6 * time.Hour

// SourceHealth is the running record for one source instance. Every search
// feeds it, so a dead site stops costing every query 12 seconds.
type SourceHealth struct {
	InstanceID          string `json:"instanceId"`
	Success             int    `json:"success"`
	Failure             int    `json:"failure"`
	ConsecutiveFailures int    `json:"consecutiveFailures"`
	LastOKAt            string `json:"lastOkAt,omitempty"`
	LastFailAt          string `json:"lastFailAt,omitempty"`
	LastError           string `json:"lastError,omitempty"`
	AvgLatencyMS        int    `json:"avgLatencyMs,omitempty"`
}

// cooling always reports false: a source is never auto-parked out of the
// fan-out. Health records are kept purely as diagnostics so the UI can show
// the last error and offer an explicit disable/delete/enable action.
func (h SourceHealth) cooling(now time.Time) bool {
	return false
}

var (
	healthMu    sync.Mutex
	healths     map[string]*SourceHealth
	healthDirty bool
	healthTimer *time.Timer
	// healthPath is overridable so tests never touch the real data folder.
	healthPath string
)

// SourceHealthPath returns the JSON file holding the health records.
func SourceHealthPath() string {
	healthMu.Lock()
	defer healthMu.Unlock()
	if healthPath != "" {
		return healthPath
	}
	return filepath.Join(config.DataDir(), "source-health.json")
}

// SetSourceHealthPath points the store at another file (tests only).
func SetSourceHealthPath(path string) {
	healthMu.Lock()
	defer healthMu.Unlock()
	healthPath = path
	healths = nil
}

func loadHealthLocked() error {
	if healths != nil {
		return nil
	}
	healths = map[string]*SourceHealth{}
	path := healthPath
	if path == "" {
		path = filepath.Join(config.DataDir(), "source-health.json")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	loaded := map[string]*SourceHealth{}
	if err := json.Unmarshal(data, &loaded); err != nil {
		// A corrupt cache must not break search; start over.
		return nil
	}
	healths = loaded
	return nil
}

func persistHealthLocked() {
	if healths == nil {
		return
	}
	path := healthPath
	if path == "" {
		path = filepath.Join(config.DataDir(), "source-health.json")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return
	}
	data, err := json.MarshalIndent(healths, "", "  ")
	if err != nil {
		return
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return
	}
	_ = os.Rename(tmp, path)
}

// scheduleHealthFlush batches writes: one search can record hundreds of results
// and rewriting the file per source would be pure churn.
func scheduleHealthFlushLocked() {
	healthDirty = true
	if healthTimer != nil {
		return
	}
	healthTimer = time.AfterFunc(2*time.Second, func() {
		healthMu.Lock()
		defer healthMu.Unlock()
		healthTimer = nil
		if healthDirty {
			healthDirty = false
			persistHealthLocked()
		}
	})
}

// FlushSourceHealth writes pending records now (tests and shutdown).
func FlushSourceHealth() {
	healthMu.Lock()
	defer healthMu.Unlock()
	if healthTimer != nil {
		healthTimer.Stop()
		healthTimer = nil
	}
	if healthDirty {
		healthDirty = false
		persistHealthLocked()
	}
}

// RecordSourceResult feeds one finished request into the health record.
// A "no books found" answer leaves the record untouched: it says nothing about
// whether the source works.
func RecordSourceResult(instanceID string, ok bool, latency time.Duration, cause error) {
	if instanceID == "" {
		return
	}
	if !ok && isNoResultError(cause) {
		return
	}
	errMsg := ""
	if cause != nil {
		errMsg = cause.Error()
	}
	healthMu.Lock()
	defer healthMu.Unlock()
	_ = loadHealthLocked()
	record := healths[instanceID]
	if record == nil {
		record = &SourceHealth{InstanceID: instanceID}
		healths[instanceID] = record
	}
	now := time.Now()
	if ok {
		record.Success++
		record.ConsecutiveFailures = 0
		record.LastOKAt = now.Format(time.RFC3339)
		record.LastError = ""
		if ms := int(latency.Milliseconds()); ms > 0 {
			if record.AvgLatencyMS == 0 {
				record.AvgLatencyMS = ms
			} else {
				// Exponential moving average: recent answers matter more.
				record.AvgLatencyMS = (record.AvgLatencyMS*3 + ms) / 4
			}
		}
	} else {
		record.Failure++
		record.ConsecutiveFailures++
		record.LastFailAt = now.Format(time.RFC3339)
		if len(errMsg) > 300 {
			errMsg = errMsg[:300]
		}
		record.LastError = errMsg
	}
	scheduleHealthFlushLocked()
}

// LatencyOf returns a source's recent average response time in milliseconds.
// 0 means "never answered successfully", which callers must treat as unknown
// rather than instant.
func LatencyOf(instanceID string) int {
	record, ok := HealthOf(instanceID)
	if !ok {
		return 0
	}
	return record.AvgLatencyMS
}

// ShouldSkipSource reports whether the source is parked out of the fan-out.
func ShouldSkipSource(instanceID string) bool {
	if instanceID == "" {
		return false
	}
	healthMu.Lock()
	defer healthMu.Unlock()
	if err := loadHealthLocked(); err != nil {
		return false
	}
	record := healths[instanceID]
	if record == nil {
		return false
	}
	return record.cooling(time.Now())
}

// ResetSourceHealth clears the record of one source, e.g. after the user fixed
// its rules or wants it retried now.
func ResetSourceHealth(instanceID string) {
	healthMu.Lock()
	defer healthMu.Unlock()
	if err := loadHealthLocked(); err != nil {
		return
	}
	delete(healths, instanceID)
	scheduleHealthFlushLocked()
}

// HealthList returns every record, worst first.
func HealthList() []SourceHealth {
	healthMu.Lock()
	defer healthMu.Unlock()
	_ = loadHealthLocked()
	list := make([]SourceHealth, 0, len(healths))
	now := time.Now()
	for _, record := range healths {
		copied := *record
		if record.cooling(now) {
			copied.LastError = record.LastError
		}
		list = append(list, copied)
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].ConsecutiveFailures != list[j].ConsecutiveFailures {
			return list[i].ConsecutiveFailures > list[j].ConsecutiveFailures
		}
		if list[i].Failure != list[j].Failure {
			return list[i].Failure > list[j].Failure
		}
		return list[i].InstanceID < list[j].InstanceID
	})
	return list
}

// HealthOf returns one record.
func HealthOf(instanceID string) (SourceHealth, bool) {
	healthMu.Lock()
	defer healthMu.Unlock()
	if err := loadHealthLocked(); err != nil {
		return SourceHealth{}, false
	}
	record, ok := healths[instanceID]
	if !ok {
		return SourceHealth{}, false
	}
	return *record, true
}
