package source

import "testing"

// 站点可达、规则跑通、只是通用关键词没命中：这一档只能算警告，否则一次
// 「校验全部」就会把库里所有小众源判死并自动停用。
func TestVerifyNoResultIsWarningNotFailure(t *testing.T) {
	result := VerifyResult{
		Steps: []VerifyStep{
			{Key: "config", Name: "书源配置", OK: true},
			{Key: "site", Name: "站点可达", OK: true},
			{Key: "search", Name: "搜索", Warning: true, Message: "测试关键词均无结果"},
			{Key: "detail", Name: "书籍详情", Skipped: true},
			{Key: "manifest", Name: "章节目录", Skipped: true},
			{Key: "content", Name: "正文内容", Skipped: true},
		},
	}
	final := result.finalize()
	if !final.OK {
		t.Fatalf("a warning-only result must not fail verification: %+v", final)
	}
	if final.Score != 100 {
		t.Fatalf("warnings should count as passed, score = %d", final.Score)
	}
}

func TestVerifyRealErrorStillFails(t *testing.T) {
	result := VerifyResult{
		Steps: []VerifyStep{
			{Key: "config", Name: "书源配置", OK: true},
			{Key: "site", Name: "站点可达", OK: false, Message: "Bad Gateway"},
			{Key: "search", Name: "搜索", Warning: true},
		},
	}
	final := result.finalize()
	if final.OK {
		t.Fatal("an unreachable site must still fail verification")
	}
	if final.Score == 100 {
		t.Fatalf("one failed step should cost points, got %d", final.Score)
	}
}
