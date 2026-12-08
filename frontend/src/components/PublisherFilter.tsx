"use client";

import { useMemo, useState } from "react";
import { Building2, Search } from "lucide-react";
import type { FacetItem } from "@/api/facets";
import { useTranslation } from "@/lib/i18n";
import FilterMoreRow from "@/components/FilterMoreRow";

interface PublisherFilterProps {
  publishers: FacetItem[];
  selectedPublisher: string | null;
  onSelect: (name: string | null) => void;
}

/** 单行最多铺几个原作 chip：大库的原作可能有几千个，全渲染会卡住主线程 */
const ROW_LIMIT = 20;
/** 面板最多铺几个，其余靠搜索 */
const PANEL_LIMIT = 120;

/**
 * 「原作」筛选行。交互与分类行一致：单行 chip、单选。
 * 选项只包含当前分类/标签范围内实际存在的原作，空值不作为选项；
 * 「更多」同样只在第一行显示不全时出现。
 *
 * 大库（上千个原作）只渲染前 ROW_LIMIT 个，面板里带搜索框 + 上限，
 * 避免一次切换书库就往 DOM 里塞几千个按钮。
 */
export default function PublisherFilter({
  publishers,
  selectedPublisher,
  onSelect,
}: PublisherFilterProps) {
  const t = useTranslation();
  const [query, setQuery] = useState("");
  const normalized = query.trim().toLowerCase();

  const filtered = useMemo(() => {
    if (!normalized) return publishers;
    return publishers.filter((item) => item.name.toLowerCase().includes(normalized));
  }, [publishers, normalized]);

  // 选中的原作若已不在当前范围内，仍保留一个可点掉的 chip（否则筛选无法撤销）。
  const selectedOutside = selectedPublisher !== null && !publishers.some((p) => p.name === selectedPublisher);
  if (publishers.length === 0 && !selectedOutside) return null;

  const activeClass = "bg-accent/20 border-accent/50 text-accent";
  const idleClass = "border-border/60 text-muted hover:text-foreground hover:border-border";
  const chipClass = (active: boolean) =>
    `shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
      active ? activeClass : idleClass
    }`;

  const renderChip = (publisher: FacetItem) => (
    <button
      key={publisher.name}
      type="button"
      onClick={() => onSelect(selectedPublisher === publisher.name ? null : publisher.name)}
      aria-pressed={selectedPublisher === publisher.name}
      title={`${publisher.name}（${publisher.count}）`}
      className={chipClass(selectedPublisher === publisher.name)}
    >
      {publisher.name}
      {publisher.count > 0 && <span className="ml-1 text-[10px] opacity-60">{publisher.count}</span>}
    </button>
  );

  const rowChips = filtered.slice(0, ROW_LIMIT);
  const panelChips = filtered.slice(0, PANEL_LIMIT);
  const hasMoreThanRow = publishers.length > ROW_LIMIT || selectedOutside;

  const panel = (
    <>
      {publishers.length > ROW_LIMIT && (
        <div className="mb-1 flex w-full items-center gap-1.5">
          <div className="relative min-w-36 flex-1">
            <Search aria-hidden="true" className="pointer-events-none absolute left-2 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted" />
            <input
              type="search"
              value={query}
              onChange={(event) => setQuery(event.target.value)}
              placeholder={t.publisherFilter.searchPlaceholder}
              aria-label={t.publisherFilter.searchPlaceholder}
              className="h-8 w-full rounded-lg border border-border/50 bg-card/50 pl-7 pr-2 text-xs text-foreground placeholder:text-muted focus:border-accent/50 focus:outline-none"
            />
          </div>
        </div>
      )}
      <button type="button" onClick={() => onSelect(null)} className={chipClass(selectedPublisher === null)}>
        {t.common.all}
      </button>
      {selectedOutside && (
        <button
          type="button"
          onClick={() => onSelect(null)}
          title={t.publisherFilter.outOfScope}
          className="shrink-0 rounded-lg border border-accent/40 bg-accent/10 px-3 py-1.5 text-xs font-medium text-accent transition-all duration-200 whitespace-nowrap"
        >
          {selectedPublisher} ×
        </button>
      )}
      {panelChips.map(renderChip)}
      {filtered.length === 0 && (
        <span role="status" className="px-1 text-xs text-muted">{t.common.noSearchResults}</span>
      )}
      {filtered.length > panelChips.length && (
        <span className="px-1 text-[11px] text-muted/70">{t.common.partialResults}</span>
      )}
    </>
  );

  return (
    <div className="relative flex items-center gap-2">
      <div className="flex items-center gap-1.5 text-muted shrink-0">
        <Building2 className="h-3.5 w-3.5" />
        <span className="text-xs font-medium whitespace-nowrap">{t.publisherFilter.label}</span>
      </div>

      <FilterMoreRow panel={panel} forceMore={hasMoreThanRow}>
        <button type="button" onClick={() => onSelect(null)} className={chipClass(selectedPublisher === null)}>
          {t.common.all}
        </button>

        {selectedOutside && (
          <button
            type="button"
            onClick={() => onSelect(null)}
            title={t.publisherFilter.outOfScope}
            className="shrink-0 rounded-lg border border-accent/40 bg-accent/10 px-3 py-1.5 text-xs font-medium text-accent transition-all duration-200 whitespace-nowrap"
          >
            {selectedPublisher} ×
          </button>
        )}

        {rowChips.map(renderChip)}
      </FilterMoreRow>
    </div>
  );
}
