"use client";

import { Layers } from "lucide-react";
import { useTranslation } from "@/lib/i18n";
import { ApiCategory } from "@/hooks/useComics";
import FilterMoreRow from "@/components/FilterMoreRow";

interface CategoryFilterProps {
  categories: ApiCategory[];
  selectedCategory: string | null;
  onCategorySelect: (slug: string | null) => void;
}

/**
 * 分类筛选行：单行 chip、单选。
 * 一屏放得下时不显示「更多」，放不下才出现（逻辑在 FilterMoreRow 里）。
 */
export default function CategoryFilter({
  categories,
  selectedCategory,
  onCategorySelect,
}: CategoryFilterProps) {
  const t = useTranslation();

  if (categories.length === 0) return null;

  const activeClass = "bg-accent/20 border-accent/50 text-accent";
  const idleClass = "border-border/60 text-muted hover:text-foreground hover:border-border";
  const chipClass = (active: boolean) =>
    `shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
      active ? activeClass : idleClass
    }`;

  return (
    <div className="relative flex items-center gap-2">
      <div className="flex items-center gap-1.5 text-muted shrink-0">
        <Layers className="h-3.5 w-3.5" />
        <span className="text-xs font-medium whitespace-nowrap">{t.categoryFilter.label}</span>
      </div>

      <FilterMoreRow>
        <button
          type="button"
          onClick={() => onCategorySelect(null)}
          className={chipClass(selectedCategory === null)}
        >
          {t.common.all}
        </button>

        <button
          type="button"
          onClick={() => onCategorySelect("uncategorized")}
          className={`shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
            selectedCategory === "uncategorized"
              ? "bg-zinc-500/20 border-zinc-500/50 text-zinc-600 dark:text-zinc-300"
              : idleClass
          }`}
        >
          {t.categoryFilter.uncategorized}
        </button>

        {categories.map((cat) => (
          <button
            type="button"
            key={cat.slug}
            onClick={() => onCategorySelect(cat.slug)}
            className={chipClass(selectedCategory === cat.slug)}
          >
            <span className="mr-1">{cat.icon}</span>
            {cat.name}
            {cat.count > 0 && <span className="ml-1 text-[10px] opacity-60">{cat.count}</span>}
          </button>
        ))}
      </FilterMoreRow>
    </div>
  );
}
