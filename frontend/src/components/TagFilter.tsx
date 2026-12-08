"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Tag, Search, X } from "lucide-react";
import type { FacetItem } from "@/api/facets";
import { useTranslation } from "@/lib/i18n";

interface TagFilterProps {
  /** 当前范围内可选标签及命中作品数，服务端已按数量倒序 */
  tags: FacetItem[];
  selectedTags: string[];
  onTagToggle: (tag: string) => void;
  onClearAll: () => void;
  /** 当前分类等范围下没有任何标签时的提示 */
  emptyHint?: string;
}

const tagColorMap: Record<string, string> = {
  Action: "border-red-500/30 text-red-400 hover:bg-red-500/10",
  Romance: "border-pink-500/30 text-pink-400 hover:bg-pink-500/10",
  Comedy: "border-amber-500/30 text-amber-400 hover:bg-amber-500/10",
  Fantasy: "border-indigo-500/30 text-indigo-400 hover:bg-indigo-500/10",
  Horror: "border-purple-500/30 text-purple-400 hover:bg-purple-500/10",
  "Sci-Fi": "border-cyan-500/30 text-cyan-400 hover:bg-cyan-500/10",
  Drama: "border-green-500/30 text-green-400 hover:bg-green-500/10",
  "Slice of Life": "border-orange-500/30 text-orange-400 hover:bg-orange-500/10",
  Adventure: "border-blue-500/30 text-blue-400 hover:bg-blue-500/10",
  Mystery: "border-rose-500/30 text-rose-400 hover:bg-rose-500/10",
};

const tagActiveColorMap: Record<string, string> = {
  Action: "bg-red-500/20 border-red-500/50 text-red-600 dark:text-red-300",
  Romance: "bg-pink-500/20 border-pink-500/50 text-pink-600 dark:text-pink-300",
  Comedy: "bg-amber-500/20 border-amber-500/50 text-amber-600 dark:text-amber-300",
  Fantasy: "bg-indigo-500/20 border-indigo-500/50 text-indigo-600 dark:text-indigo-300",
  Horror: "bg-purple-500/20 border-purple-500/50 text-purple-600 dark:text-purple-300",
  "Sci-Fi": "bg-cyan-500/20 border-cyan-500/50 text-cyan-600 dark:text-cyan-300",
  Drama: "bg-green-500/20 border-green-500/50 text-green-600 dark:text-green-300",
  "Slice of Life": "bg-orange-500/20 border-orange-500/50 text-orange-600 dark:text-orange-300",
  Adventure: "bg-blue-500/20 border-blue-500/50 text-blue-600 dark:text-blue-300",
  Mystery: "bg-rose-500/20 border-rose-500/50 text-rose-600 dark:text-rose-300",
};

/** 「更多」下拉的三段状态：单行 → 两行 → 全部 */
type MoreState = "closed" | "two" | "all";

const TWO_ROW_MAX_HEIGHT = 68; // 两行标签（含行距）的大致高度
/** 单行最多铺几个标签：大库有几千个标签，全渲染会卡住主线程 */
const ROW_LIMIT = 24;
/** 面板 / 搜索结果最多铺几个，其余交给搜索框 */
const PANEL_LIMIT = 150;

export default function TagFilter({
  tags,
  selectedTags,
  onTagToggle,
  onClearAll,
  emptyHint,
}: TagFilterProps) {
  const t = useTranslation();
  const rootRef = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const searchRef = useRef<HTMLInputElement>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [moreState, setMoreState] = useState<MoreState>("closed");
  const [overflowing, setOverflowing] = useState(false);

  const tagsKey = tags.map((item) => item.name).join("\u0001");
  const normalizedQuery = searchQuery.trim().toLowerCase();
  const isSearching = normalizedQuery.length > 0;

  // 已选标签即使不在当前分类范围内也要保留在列表里（允许筛出空结果），
  // 并固定排在前面，方便直接点掉；这类标签没有可用数量，按 0 处理。
  const mergedTags = useMemo(() => {
    const inScope = new Set(tags.map((item) => item.name));
    const outside: FacetItem[] = selectedTags
      .filter((tag) => !inScope.has(tag))
      .map((tag) => ({ name: tag, count: 0 }));
    return [...outside, ...tags];
  }, [tags, selectedTags]);

  const matchingTags = useMemo(
    () => mergedTags.filter((item) => item.name.toLowerCase().includes(normalizedQuery)),
    [mergedTags, normalizedQuery]
  );

  const checkOverflow = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    setOverflowing(el.scrollWidth > el.clientWidth + 1);
  }, []);

  // 被 ROW_LIMIT 截断时即使没有横向溢出，也要给出「更多」入口
  const rowTags = mergedTags.slice(0, ROW_LIMIT);
  const truncated = rowTags.length < mergedTags.length;
  const needsMore = overflowing || truncated;
  const panelTags = mergedTags.slice(0, PANEL_LIMIT);
  const searchTags = matchingTags.slice(0, PANEL_LIMIT);

  useEffect(() => {
    checkOverflow();
    const el = scrollRef.current;
    if (!el) return;
    const observer = new ResizeObserver(checkOverflow);
    observer.observe(el);
    window.addEventListener("resize", checkOverflow);
    return () => {
      observer.disconnect();
      window.removeEventListener("resize", checkOverflow);
    };
  }, [checkOverflow, tagsKey, isSearching]);

  // 点击面板外或按 Esc 收起。
  useEffect(() => {
    if (moreState === "closed") return;
    const onPointerDown = (event: MouseEvent | TouchEvent) => {
      const target = event.target as Element | null;
      // 用 DOM 归属判断而不是 ref，避免重渲染/重挂载瞬间 ref 指向旧节点导致误判关闭。
      if (!target || !target.closest?.("[data-tag-filter]")) setMoreState("closed");
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setMoreState("closed");
    };
    document.addEventListener("mousedown", onPointerDown);
    document.addEventListener("touchstart", onPointerDown, { passive: true });
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("mousedown", onPointerDown);
      document.removeEventListener("touchstart", onPointerDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [moreState]);

  const cycleMore = () => {
    setMoreState((prev) => (prev === "closed" ? "two" : prev === "two" ? "all" : "closed"));
  };

  const renderChip = (item: FacetItem) => {
    const tag = item.name;
    const isActive = selectedTags.includes(tag);
    return (
      <button
        key={tag}
        type="button"
        onClick={(event) => {
          // 多选追加场景下要让面板保持打开，避免选一个就被外层点击判定收起。
          event.stopPropagation();
          onTagToggle(tag);
        }}
        aria-pressed={isActive}
        title={item.count > 0 ? `${tag}（${item.count}）` : tag}
        className={`shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
          isActive
            ? tagActiveColorMap[tag] || "bg-accent/15 border-accent/40 text-accent"
            : tagColorMap[tag] || "border-border/60 text-muted hover:text-foreground hover:border-border"
        }`}
      >
        {tag}
        {item.count > 0 && <span className="ml-1 text-[10px] opacity-60">{item.count}</span>}
      </button>
    );
  };

  const allButton = (
    <button
      type="button"
      onClick={onClearAll}
      className={`shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 ${
        selectedTags.length === 0
          ? "bg-accent/20 border-accent/50 text-accent"
          : "border-border/60 text-muted hover:text-foreground hover:border-border"
      }`}
    >
      {t.common.all}
    </button>
  );

  return (
    <div ref={rootRef} className="relative space-y-2" data-tag-filter="">
      <div className="flex flex-wrap items-center gap-2">
        <div className="flex items-center gap-1.5 shrink-0 pt-0.5">
          <div className="flex items-center gap-1.5 text-muted">
            <Tag className="h-3.5 w-3.5" />
            <span className="text-xs font-medium whitespace-nowrap">{t.tagFilter.label}</span>
          </div>
        </div>
        <div className="relative ml-auto min-w-36 flex-1 sm:max-w-60">
          <Search aria-hidden="true" className="pointer-events-none absolute left-2 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted" />
          <input
            ref={searchRef}
            type="search"
            value={searchQuery}
            onChange={(event) => setSearchQuery(event.target.value)}
            placeholder={t.tagFilter.searchPlaceholder}
            aria-label={t.tagFilter.searchPlaceholder}
            className="h-8 w-full rounded-lg border border-border/50 bg-card/50 pl-7 pr-8 text-xs text-foreground placeholder:text-muted focus:border-accent/50 focus:outline-none"
          />
          {searchQuery && (
            <button
              type="button"
              aria-label={t.tagFilter.clearSearch}
              title={t.tagFilter.clearSearch}
              onClick={() => {
                setSearchQuery("");
                searchRef.current?.focus();
              }}
              className="absolute right-1 top-1/2 flex h-6 w-6 -translate-y-1/2 items-center justify-center rounded-md text-muted transition-colors hover:bg-accent/10 hover:text-foreground"
            >
              <X aria-hidden="true" className="h-3.5 w-3.5" />
            </button>
          )}
        </div>
      </div>

      {isSearching ? (
        <div className="flex flex-wrap items-center gap-2 max-h-48 overflow-y-auto pr-1" style={{ scrollbarWidth: "thin" }}>
          {allButton}
          {searchTags.map(renderChip)}
          {matchingTags.length === 0 && (
            <span role="status" className="text-xs text-muted">{t.tagFilter.noMatches}</span>
          )}
          {matchingTags.length > searchTags.length && (
            <span className="px-1 text-[11px] text-muted/70">{t.common.partialResults}</span>
          )}
        </div>
      ) : mergedTags.length === 0 ? (
        <span className="text-[11px] text-muted/60 italic">{emptyHint || t.tagFilter.empty}</span>
      ) : (
        <div className="flex min-w-0 items-center gap-2">
          <div
            ref={scrollRef}
            className="flex min-w-0 flex-1 items-center gap-2 overflow-x-auto scrollbar-hide scroll-smooth"
            style={{ scrollbarWidth: "none", msOverflowStyle: "none" }}
          >
            {allButton}
            {rowTags.map(renderChip)}
          </div>
          {/*
           * 「更多」按钮始终占位，不需要时只隐藏不可见。
           * 按需挂载/卸载会让行宽变化，测量结果翻转成「不溢出」，
           * 按钮消失后又溢出……形成渲染死循环，主线程被占满（鼠标卡顿）。
           */}
          <button
            type="button"
            onClick={cycleMore}
            aria-expanded={moreState !== "closed"}
            aria-hidden={!needsMore}
            tabIndex={needsMore ? 0 : -1}
            className={`shrink-0 rounded-lg border border-dashed px-2.5 py-1.5 text-xs font-medium transition-all ${
              !needsMore ? "invisible" : ""
            } ${
              moreState === "closed"
                ? "border-border/60 text-muted hover:text-foreground hover:border-border"
                : "border-accent/50 bg-accent/10 text-accent hover:text-foreground"
            }`}
          >
            {moreState === "closed"
              ? t.common.more
              : moreState === "two"
                ? t.tagFilter.showAll
                : t.common.collapse}
          </button>
        </div>
      )}

      {moreState !== "closed" && !isSearching && (
        <div className="absolute left-0 right-0 top-full z-30 mt-1 overflow-hidden rounded-xl border border-border/60 bg-card/95 shadow-xl backdrop-blur-sm">
          <div
            className="flex flex-wrap items-center gap-2 overflow-y-auto p-2"
            style={{ maxHeight: moreState === "two" ? TWO_ROW_MAX_HEIGHT : "50vh", scrollbarWidth: "thin" }}
          >
            {panelTags.map(renderChip)}
            {panelTags.length < mergedTags.length && (
              <span className="px-1 text-[11px] text-muted/70">{t.common.partialResults}</span>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
