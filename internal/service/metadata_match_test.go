package service

import "testing"

func TestMatchScoreTiers(t *testing.T) {
	cases := []struct {
		name     string
		query    string
		title    string
		minScore int
		maxScore int
	}{
		{"完全一致", "火影忍者", "火影忍者", 100, 100},
		{"忽略大小写与分隔符", "One Piece", "one-piece", 100, 100},
		{"忽略书名号", "《火影忍者》", "火影忍者", 100, 100},
		{"查询占标题大半", "火影忍者疾风传", "火影忍者疾风传 特别篇", 85, 95},
		{"查询只占一小段", "火影", "火影忍者疾风传", 60, 75},
		{"标题是查询子串", "火影忍者疾风传", "火影忍者", 70, 85},
		{"完全无关", "火影忍者", "进击的巨人", 0, 30},
		{"空标题", "火影忍者", "", 0, 0},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := MatchScore(tc.query, tc.title)
			if got < tc.minScore || got > tc.maxScore {
				t.Fatalf("MatchScore(%q, %q) = %d，期望落在 [%d, %d]",
					tc.query, tc.title, got, tc.minScore, tc.maxScore)
			}
		})
	}
}

func TestPickBestMatchHighConfidence(t *testing.T) {
	results := []ComicMetadata{
		{Title: "进击的巨人", Source: "anilist"},
		{Title: "火影忍者", Source: "bangumi"},
	}
	d := PickBestMatch("火影忍者", results)
	if d.Confidence != "high" {
		t.Fatalf("期望 high，实际 %s（score=%d reason=%s）", d.Confidence, d.Score, d.Reason)
	}
	if d.Best.Title != "火影忍者" {
		t.Fatalf("期望选中「火影忍者」，实际 %q", d.Best.Title)
	}
}

func TestPickBestMatchLowConfidence(t *testing.T) {
	results := []ComicMetadata{
		{Title: "火影忍者疾风传", Source: "anilist"},
	}
	d := PickBestMatch("火影", results)
	if d.Confidence != "low" {
		t.Fatalf("期望 low，实际 %s（score=%d）", d.Confidence, d.Score)
	}
	if d.Reason != ReasonLowConfidence {
		t.Fatalf("期望原因 %s，实际 %s", ReasonLowConfidence, d.Reason)
	}
	if len(d.Candidates) == 0 {
		t.Fatal("待确认清单应带上候选")
	}
}

func TestPickBestMatchAmbiguous(t *testing.T) {
	// 两个候选都完整包含查询、分数一样高，但标题明显不是同一部作品：不做猜测。
	// 例如文件名只写了「死神」，而源里同时有「死神1」和「死神2」两条。
	results := []ComicMetadata{
		{Title: "死神 1", Source: "anilist"},
		{Title: "死神 2", Source: "bangumi"},
	}
	d := PickBestMatch("死神", results)
	if d.Confidence != "low" || d.Reason != ReasonAmbiguous {
		t.Fatalf("期望 ambiguous，实际 confidence=%s reason=%s score=%d", d.Confidence, d.Reason, d.Score)
	}
	if len(d.Candidates) < 2 {
		t.Fatalf("待确认清单应带上两条候选，实际 %d 条", len(d.Candidates))
	}
}

func TestPickBestMatchSameWorkFromTwoSources(t *testing.T) {
	// 同一部作品被两个源返回、标题一致：直接采用，不算歧义。
	results := []ComicMetadata{
		{Title: "火影忍者", Source: "anilist"},
		{Title: "火影忍者", Source: "bangumi"},
	}
	d := PickBestMatch("火影忍者", results)
	if d.Confidence != "high" {
		t.Fatalf("期望 high，实际 %s（reason=%s）", d.Confidence, d.Reason)
	}
}

func TestPickBestMatchNoResults(t *testing.T) {
	if d := PickBestMatch("火影忍者", nil); d.Confidence != "none" || d.Reason != ReasonNoResults {
		t.Fatalf("空结果应返回 none/no-results，实际 %s/%s", d.Confidence, d.Reason)
	}

	// 有结果但全都不相关：同样按「没搜到」处理，不进待确认清单。
	d := PickBestMatch("火影忍者", []ComicMetadata{{Title: "进击的巨人", Source: "anilist"}})
	if d.Confidence != "none" {
		t.Fatalf("不相关结果应返回 none，实际 %s（score=%d）", d.Confidence, d.Score)
	}
	if len(d.Candidates) != 0 {
		t.Fatalf("不相关结果不应进待确认清单，实际 %d 条", len(d.Candidates))
	}
}

func TestSortByRelevanceUsesMatchScore(t *testing.T) {
	results := []ComicMetadata{
		{Title: "进击的巨人"},
		{Title: "火影忍者"},
		{Title: "火影"},
	}
	sortByRelevance(results, "火影忍者")
	if results[0].Title != "火影忍者" {
		t.Fatalf("完全匹配应排第一，实际 %q", results[0].Title)
	}
}

func TestScoreResults(t *testing.T) {
	results := []ComicMetadata{
		{Title: "火影忍者疾风传", Source: "anilist"},
		{Title: "火影", Source: "bangumi"},
		{Title: "海贼王", Source: "kitsu"},
	}
	scored := ScoreResults("火影", results)
	if len(scored) != len(results) {
		t.Fatalf("期望 %d 条，实际 %d 条", len(results), len(scored))
	}
	if scored[0].Title != results[0].Title || scored[0].Source != results[0].Source {
		t.Fatalf("ScoreResults 不应改变原有顺序与内容")
	}
	if scored[0].Score >= scored[1].Score {
		t.Fatalf("「火影忍者疾风传」应得分更高，实际 %d vs %d", scored[0].Score, scored[1].Score)
	}
	if scored[2].Score >= MatchScoreDiscard {
		t.Fatalf("无关结果应低于丢弃线，实际 %d", scored[2].Score)
	}
}

func TestApplyOptionFieldAllowed(t *testing.T) {
	// 字段列表为空：保持旧行为，全写。
	all := ApplyOption{}
	if !all.FieldAllowed(FieldTitle) || !all.FieldAllowed(FieldCover) {
		t.Fatalf("未指定字段时应允许全部字段")
	}

	// 只勾选封面与来源：其余字段不得写入。
	only := ApplyOption{Fields: []string{FieldCover, FieldSource}}
	if !only.FieldAllowed(FieldCover) || !only.FieldAllowed(FieldSource) {
		t.Fatalf("已勾选的字段应允许")
	}
	for _, f := range []string{FieldTitle, FieldAuthor, FieldGenre, FieldDescription, FieldYear} {
		if only.FieldAllowed(f) {
			t.Fatalf("未勾选的字段 %s 不应被写入", f)
		}
	}
}
