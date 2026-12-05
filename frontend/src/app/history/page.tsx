"use client";

import { useMemo } from "react";
import { useSearchParams } from "react-router-dom";
import { BarChart3, Clock } from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import HistoryPanel from "@/components/reading/HistoryPanel";
import StatsPanel from "@/components/reading/StatsPanel";

type ReadingTab = "history" | "stats";

const TABS: { key: ReadingTab; label: string; icon: typeof Clock }[] = [
  { key: "history", label: "阅读历史", icon: Clock },
  { key: "stats", label: "阅读统计", icon: BarChart3 },
];

/**
 * 阅读记录 —— 「阅读历史」和「阅读统计」合并后的页面。
 *
 * 两页原本各自占用一个侧栏位置，内容又高度相关（都是"我读了什么"），
 * 合并成同一个入口后用标签切换：默认落在阅读历史，`?tab=stats` 直达统计，
 * 旧的 /stats 链接会被重定向到这里。
 */
export default function ReadingRecordPage() {
  const [searchParams, setSearchParams] = useSearchParams();
  const tab: ReadingTab = searchParams.get("tab") === "stats" ? "stats" : "history";

  const changeTab = (next: ReadingTab) => {
    const params = new URLSearchParams(searchParams);
    if (next === "stats") params.set("tab", "stats");
    else params.delete("tab");
    setSearchParams(params, { replace: true });
  };

  const tabs = useMemo(
    () => (
      <div className="flex rounded-lg border border-border/50 bg-card p-0.5" role="tablist" aria-label="阅读记录视图">
        {TABS.map((item) => {
          const Icon = item.icon;
          const active = tab === item.key;
          return (
            <button
              key={item.key}
              role="tab"
              aria-selected={active}
              onClick={() => changeTab(item.key)}
              className={`flex min-h-9 items-center gap-1.5 rounded-md px-3 text-xs font-medium transition-colors ${
                active ? "bg-accent text-white" : "text-muted hover:text-foreground"
              }`}
            >
              <Icon className="h-3.5 w-3.5" />
              {item.label}
            </button>
          );
        })}
      </div>
    ),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [tab, searchParams]
  );

  return (
    <>
      <PageHeader
        title="阅读记录"
        description={tab === "stats" ? "阅读数据、习惯与目标进度" : "本地书籍与在线书库的阅读足迹"}
        icon={tab === "stats" ? BarChart3 : Clock}
        actions={tabs}
      />
      <PageContent width={tab === "stats" ? "management" : "wide"}>
        {tab === "stats" ? <StatsPanel /> : <HistoryPanel />}
      </PageContent>
    </>
  );
}
