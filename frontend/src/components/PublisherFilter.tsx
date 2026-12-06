"use client";

import { Building2 } from "lucide-react";
import type { FacetItem } from "@/api/facets";
import FilterMoreRow from "@/components/FilterMoreRow";

interface PublisherFilterProps {
  publishers: FacetItem[];
  selectedPublisher: string | null;
  onSelect: (name: string | null) => void;
}

/**
 * 「原作」筛选行。交互与分类行一致：单行 chip、单选。
 * 选项只包含当前分类/标签范围内实际存在的原作，空值不作为选项；
 * 「更多」同样只在第一行显示不全时出现。
 */
export default function PublisherFilter({
  publishers,
  selectedPublisher,
  onSelect,
}: PublisherFilterProps) {
  // 选中的原作若已不在当前范围内，仍保留一个可点掉的 chip（否则筛选无法撤销）。
  const selectedOutside = selectedPublisher !== null && !publishers.some((p) => p.name === selectedPublisher);
  if (publishers.length === 0 && !selectedOutside) return null;

  const activeClass = "bg-accent/20 border-accent/50 text-accent";
  const idleClass = "border-border/60 text-muted hover:text-foreground hover:border-border";
  const chipClass = (active: boolean) =>
    `shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
      active ? activeClass : idleClass
    }`;

  return (
    <div className="relative flex items-center gap-2">
      <div className="flex items-center gap-1.5 text-muted shrink-0">
        <Building2 className="h-3.5 w-3.5" />
        <span className="text-xs font-medium whitespace-nowrap">原作</span>
      </div>

      <FilterMoreRow>
        <button type="button" onClick={() => onSelect(null)} className={chipClass(selectedPublisher === null)}>
          全部
        </button>

        {selectedOutside && (
          <button
            type="button"
            onClick={() => onSelect(null)}
            title="该原作不在当前分类/标签范围内，点击清除"
            className="shrink-0 rounded-lg border border-accent/40 bg-accent/10 px-3 py-1.5 text-xs font-medium text-accent transition-all duration-200 whitespace-nowrap"
          >
            {selectedPublisher} ×
          </button>
        )}

        {publishers.map((publisher) => (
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
        ))}
      </FilterMoreRow>
    </div>
  );
}
