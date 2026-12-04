package source

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"time"
)

// Source verification exercises the real rule chain (site → search → detail →
// catalog → content) so an admin can tell "the site is down" apart from "the
// search rule no longer matches" before shipping a source to users.

const (
	verifyStepTimeout = 20 * time.Second
	verifySiteBytes   = 512 << 10
)

// verifyKeywords are tried in order until one returns results. Sources serving
// niche content may miss the first one, so a single keyword would produce
// misleading failures.
var verifyKeywords = []string{"剑", "修仙", "都市", "总裁"}

// VerifyStep is one stage of the verification chain.
type VerifyStep struct {
	Key     string `json:"key"`
	Name    string `json:"name"`
	OK      bool   `json:"ok"`
	Skipped bool   `json:"skipped,omitempty"`
	// Warning marks a step that ran but proved nothing: the site answered and
	// the rules executed, they just matched no books. That is a content hint,
	// not proof the source is broken, so it must not fail the whole check —
	// otherwise one 校验全部 run disables every niche source in the library.
	Warning    bool     `json:"warning,omitempty"`
	Message    string   `json:"message,omitempty"`
	Samples    []string `json:"samples,omitempty"`
	DurationMs int64    `json:"durationMs"`
}

// VerifyResult is the full verification report for one source.
type VerifyResult struct {
	InstanceID string       `json:"instanceId"`
	Name       string       `json:"name"`
	OK         bool         `json:"ok"`
	Score      int          `json:"score"`
	Error      string       `json:"error,omitempty"`
	CheckedAt  string       `json:"checkedAt"`
	Steps      []VerifyStep `json:"steps"`
}

func (r *VerifyResult) add(step VerifyStep) {
	r.Steps = append(r.Steps, step)
}

func (r *VerifyResult) finalize() VerifyResult {
	core := 0
	passed := 0
	failed := false
	for _, step := range r.Steps {
		if step.Skipped {
			continue
		}
		core++
		if step.OK || step.Warning {
			passed++
		} else {
			failed = true
		}
	}
	if core > 0 {
		r.Score = passed * 100 / core
	}
	r.OK = !failed
	// Verification is the authority on whether a source is broken: a pass
	// un-parks it immediately, a failure parks it out of the fan-out.
	if r.InstanceID != "" {
		if r.OK {
			ResetSourceHealth(r.InstanceID)
		} else if reason := r.failureReason(); reason != "" {
			RecordSourceResult(r.InstanceID, false, 0, fmt.Errorf("%s", reason))
		}
	}
	return *r
}

// failureReason picks the first concrete error so the health record explains
// why the source was parked.
func (r *VerifyResult) failureReason() string {
	if strings.TrimSpace(r.Error) != "" {
		return r.Error
	}
	for _, step := range r.Steps {
		if !step.Skipped && !step.OK && strings.TrimSpace(step.Message) != "" {
			return step.Name + "：" + step.Message
		}
	}
	return "校验未通过"
}

func timedStep(key, name string, fn func(ctx context.Context) (string, []string, error)) VerifyStep {
	started := time.Now()
	ctx, cancel := context.WithTimeout(context.Background(), verifyStepTimeout)
	defer cancel()
	message, samples, err := fn(ctx)
	step := VerifyStep{
		Key:        key,
		Name:       name,
		OK:         err == nil,
		DurationMs: time.Since(started).Milliseconds(),
		Samples:    samples,
	}
	if err != nil {
		step.Message = err.Error()
	} else {
		step.Message = message
	}
	return step
}

// Verify runs the chain for one instance. A disabled instance is still checked
// so an admin can validate a source before enabling it.
func (m *Manager) Verify(ctx context.Context, instanceID string) VerifyResult {
	result := VerifyResult{
		InstanceID: instanceID,
		CheckedAt:  time.Now().Format(time.RFC3339),
		Steps:      make([]VerifyStep, 0, 6),
	}
	instance, found, err := GetInstance(instanceID)
	if err != nil {
		result.Error = err.Error()
		return result.finalize()
	}
	if !found {
		result.Error = "source instance not found"
		return result.finalize()
	}
	result.Name = instance.Name

	// Step 1 — configuration: the provider must build from its stored JSON.
	var provider Provider
	configStep := timedStep("config", "书源配置", func(_ context.Context) (string, []string, error) {
		built, buildErr := NewProvider(instance)
		if buildErr != nil {
			return "", nil, buildErr
		}
		provider = built
		descriptor := built.Descriptor()
		if name := strings.TrimSpace(descriptor.Name); name != "" {
			result.Name = name
		}
		notes := make([]string, 0, 2)
		if !instance.Enabled {
			notes = append(notes, "书源当前为停用状态")
		}
		if instance.Adult {
			notes = append(notes, "成人向书源，需要站点开关同时开启")
		}
		message := fmt.Sprintf("Provider %s · 能力 %s", instance.Provider, strings.Join(descriptor.Capabilities, "/"))
		if len(notes) > 0 {
			message += "；" + strings.Join(notes, "；")
		}
		return message, nil, nil
	})
	result.add(configStep)
	if provider == nil {
		return result.finalize()
	}

	// Step 2 — site reachability. Uses the same SSRF-guarded fetcher as reads.
	result.add(timedStep("site", "站点可达", func(ctx context.Context) (string, []string, error) {
		body, contentType, fetchErr := Fetch(ctx, instance.BaseURL, instance.BaseURL, verifySiteBytes)
		if fetchErr != nil {
			return "", nil, fetchErr
		}
		return fmt.Sprintf("HTTP 200 · %s · %d 字节", trimContentType(contentType), len(body)), nil, nil
	}))

	// Step 3 — search. "no books found" means the rules ran but matched nothing,
	// which is a content problem, not a rule problem.
	var sample *Book
	searchStep := VerifyStep{Key: "search", Name: "搜索"}
	searchStart := time.Now()
	var lastErr error
	for _, keyword := range verifyKeywords {
		searchCtx, cancel := context.WithTimeout(ctx, verifyStepTimeout)
		books, searchErr := provider.Search(searchCtx, keyword, 1)
		cancel()
		if searchErr != nil {
			lastErr = searchErr
			if isNoResultError(searchErr) {
				continue
			}
			break
		}
		if len(books) > 0 {
			sample = &books[0]
			searchStep.OK = true
			searchStep.Message = fmt.Sprintf("关键词「%s」返回 %d 本", keyword, len(books))
			samples := make([]string, 0, 3)
			for i, book := range books {
				if i >= 3 {
					break
				}
				samples = append(samples, strings.TrimSpace(book.Title+" "+book.Author))
			}
			searchStep.Samples = samples
			break
		}
		lastErr = fmt.Errorf("no books found")
	}
	if !searchStep.OK && lastErr != nil {
		searchStep.Message = lastErr.Error()
		if isNoResultError(lastErr) {
			searchStep.Message = "搜索规则可执行，但测试关键词均无结果（可能是站点内容或规则范围问题）"
			// 站点可达、规则也跑通了，只是没命中这几个通用词：记警告，不判死。
			searchStep.Warning = true
		}
	}
	searchStep.DurationMs = time.Since(searchStart).Milliseconds()
	result.add(searchStep)
	if sample == nil {
		// Nothing to chain from; remaining steps are reported as skipped.
		for _, step := range []struct{ key, name string }{
			{"detail", "书籍详情"},
			{"manifest", "章节目录"},
			{"content", "正文内容"},
		} {
			result.add(VerifyStep{Key: step.key, Name: step.name, Skipped: true, Message: "缺少可用的搜索样本"})
		}
		return result.finalize()
	}

	// Step 4 — detail page.
	result.add(timedStep("detail", "书籍详情", func(detailCtx context.Context) (string, []string, error) {
		book, detailErr := provider.Detail(detailCtx, sample.ID)
		if detailErr != nil {
			return "", nil, detailErr
		}
		message := fmt.Sprintf("《%s》 作者：%s", book.Title, fallback(book.Author, "未知"))
		if book.CoverURL == "" {
			message += "；未解析到封面"
		}
		if book.Description == "" {
			message += "；未解析到简介"
		}
		return message, nil, nil
	}))

	// Step 5 — catalog.
	var manifest *Manifest
	result.add(timedStep("manifest", "章节目录", func(manifestCtx context.Context) (string, []string, error) {
		chapters, manifestErr := provider.Manifest(manifestCtx, sample.ID)
		if manifestErr != nil {
			return "", nil, manifestErr
		}
		manifest = chapters
		samples := make([]string, 0, 3)
		for i, item := range chapters.Items {
			if i >= 3 {
				break
			}
			samples = append(samples, fmt.Sprintf("%d. %s", i+1, strings.TrimSpace(item.Title)))
		}
		return fmt.Sprintf("解析到 %d 章/页", len(chapters.Items)), samples, nil
	}))

	// Step 6 — content of the first entry.
	if manifest != nil && len(manifest.Items) > 0 {
		first := manifest.Items[0]
		result.add(timedStep("content", "正文内容", func(contentCtx context.Context) (string, []string, error) {
			content, contentErr := provider.Content(contentCtx, sample.ID, first.Ref)
			if contentErr != nil {
				return "", nil, contentErr
			}
			if content == nil {
				return "", nil, fmt.Errorf("正文为空")
			}
			if len(content.Images) > 0 {
				return fmt.Sprintf("解析到 %d 张图片", len(content.Images)), nil, nil
			}
			text := strings.TrimSpace(content.Text)
			if text == "" {
				return "", nil, fmt.Errorf("正文为空")
			}
			preview := []rune(text)
			if len(preview) > 60 {
				preview = preview[:60]
			}
			return fmt.Sprintf("解析到 %d 字", len([]rune(text))), []string{string(preview)}, nil
		}))
	} else {
		result.add(VerifyStep{Key: "content", Name: "正文内容", Skipped: true, Message: "目录为空，无法校验正文"})
	}

	return result.finalize()
}

// verifyManyWorkers bounds how many sources are checked at once. Verifying one
// source means up to six upstream requests, so a fully sequential pass over a
// hundred sources never finishes inside an HTTP response window; a handful of
// workers keeps the wall time sane without hammering the same sites.
const verifyManyWorkers = 6

// VerifyMany runs Verify over the given sources with bounded parallelism.
// Results keep the input order so the caller's list stays stable.
func (m *Manager) VerifyMany(ctx context.Context, instanceIDs []string) []VerifyResult {
	results := make([]VerifyResult, len(instanceIDs))
	if len(instanceIDs) == 0 {
		return results
	}
	workers := verifyManyWorkers
	if len(instanceIDs) < workers {
		workers = len(instanceIDs)
	}
	jobs := make(chan int, len(instanceIDs))
	for index := range instanceIDs {
		jobs <- index
	}
	close(jobs)
	var wg sync.WaitGroup
	for worker := 0; worker < workers; worker++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for index := range jobs {
				results[index] = m.Verify(ctx, instanceIDs[index])
			}
		}()
	}
	wg.Wait()
	return results
}

func isNoResultError(err error) bool {
	if err == nil {
		return false
	}
	message := strings.ToLower(err.Error())
	return strings.Contains(message, "no books found") || strings.Contains(message, "no chapters found")
}

func trimContentType(raw string) string {
	if index := strings.Index(raw, ";"); index >= 0 {
		raw = raw[:index]
	}
	return strings.TrimSpace(fallback(raw, "unknown"))
}

func fallback(value, def string) string {
	if strings.TrimSpace(value) == "" {
		return def
	}
	return value
}
