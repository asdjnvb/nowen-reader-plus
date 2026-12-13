package store

import "testing"

func TestMetadataTranslateLogInsertListFilterClear(t *testing.T) {
	setupTestDB(t)
	clear := func() { _ = ClearMetadataTranslateLogs("") }
	clear()
	defer clear()

	// 插两条成功、一条失败、一条跳过，分两个批次。
	entries := []MetadataTranslateLog{
		{BatchID: "b1", Kind: "comic", TargetID: "c1", Title: "A", Status: "translated", Engine: "local", LibraryID: "lib1"},
		{BatchID: "b1", Kind: "comic", TargetID: "c2", Title: "B", Status: "failed", Reason: "engine-unavailable"},
		{BatchID: "b2", Kind: "series", TargetID: "s1", Title: "C", Status: "skipped", Reason: "already-target-language"},
		{BatchID: "b2", Kind: "comic", TargetID: "c3", Title: "D", Status: "translated", LibraryID: "lib2"},
	}
	for _, e := range entries {
		if err := InsertMetadataTranslateLog(e); err != nil {
			t.Fatalf("insert failed: %v", err)
		}
	}

	stats, err := GetMetadataTranslateLogStats()
	if err != nil {
		t.Fatal(err)
	}
	if stats.Total != 4 || stats.Translated != 2 || stats.Failed != 1 || stats.Skipped != 1 {
		t.Fatalf("unexpected stats: %+v", stats)
	}

	// 按批次查
	b1, err := ListMetadataTranslateLogs(TranslateLogQuery{BatchID: "b1", Limit: 50})
	if err != nil || len(b1) != 2 {
		t.Fatalf("batch filter failed: len=%d err=%v", len(b1), err)
	}
	// 只看失败
	failed, err := ListMetadataTranslateLogs(TranslateLogQuery{FailedOnly: true, Limit: 50})
	if err != nil || len(failed) != 1 || failed[0].Title != "B" || failed[0].Reason != "engine-unavailable" {
		t.Fatalf("failed filter failed: %+v err=%v", failed, err)
	}
	// 按 kind 查
	series, err := ListMetadataTranslateLogs(TranslateLogQuery{Kind: "series", Limit: 50})
	if err != nil || len(series) != 1 || series[0].TargetID != "s1" {
		t.Fatalf("kind filter failed: %+v err=%v", series, err)
	}

	// 计数与列表一致
	n, err := CountMetadataTranslateLogs(TranslateLogQuery{BatchID: "b1"})
	if err != nil || n != 2 {
		t.Fatalf("count failed: n=%d err=%v", n, err)
	}

	// 统计条跟随批次/类型筛选，但状态计数不被 status 筛选清零
	scoped, err := GetMetadataTranslateLogStatsFiltered(TranslateLogQuery{BatchID: "b1", Status: "failed"})
	if err != nil {
		t.Fatal(err)
	}
	if scoped.Total != 2 || scoped.Translated != 1 || scoped.Failed != 1 || scoped.Skipped != 0 {
		t.Fatalf("scoped stats should ignore status filter: %+v", scoped)
	}

	// 清指定批次
	if err := ClearMetadataTranslateLogs("b1"); err != nil {
		t.Fatal(err)
	}
	stats, _ = GetMetadataTranslateLogStats()
	if stats.Total != 2 {
		t.Fatalf("clear batch failed, total=%d", stats.Total)
	}
}
