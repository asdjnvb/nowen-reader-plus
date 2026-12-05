"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { Building2, ChevronLeft, ChevronRight } from "lucide-react";
import type { FacetItem } from "@/api/facets";

interface PublisherFilterProps {
  publishers: FacetItem[];
  selectedPublisher: string | null;
  onSelect: (name: string | null) => void;
}

/**
 * 「原作」筛选行。交互与分类行一致：横向 chip、可滚动、单选。
 * 选项只包含当前分类/标签范围内实际存在的原作，空值不作为选项。
 */
export default function PublisherFilter({
  publishers,
  selectedPublisher,
  onSelect,
}: PublisherFilterProps) {
  const scrollRef = useRef<HTMLDivElement>(null);
  const [canScrollLeft, setCanScrollLeft] = useState(false);
  const [canScrollRight, setCanScrollRight] = useState(false);

  const checkScroll = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    setCanScrollLeft(el.scrollLeft > 0);
    setCanScrollRight(el.scrollLeft + el.clientWidth < el.scrollWidth - 1);
  }, []);

  useEffect(() => {
    checkScroll();
    const el = scrollRef.current;
    if (!el) return;
    el.addEventListener("scroll", checkScroll, { passive: true });
    const observer = new ResizeObserver(checkScroll);
    observer.observe(el);
    return () => {
      el.removeEventListener("scroll", checkScroll);
      observer.disconnect();
    };
  }, [checkScroll, publishers]);

  const scroll = (dir: "left" | "right") => {
    const el = scrollRef.current;
    if (!el) return;
    const amount = el.clientWidth * 0.6;
    el.scrollBy({ left: dir === "left" ? -amount : amount, behavior: "smooth" });
  };

  // 选中的原作若已不在当前范围内，仍保留一个可点掉的 chip（否则筛选无法撤销）。
  const selectedOutside = selectedPublisher !== null && !publishers.some((p) => p.name === selectedPublisher);
  if (publishers.length === 0 && !selectedOutside) return null;

  return (
    <div className="relative flex items-center gap-2">
      <div className="flex items-center gap-1.5 text-muted shrink-0">
        <Building2 className="h-3.5 w-3.5" />
        <span className="text-xs font-medium whitespace-nowrap">原作</span>
      </div>

      {canScrollLeft && (
        <button
          type="button"
          onClick={() => scroll("left")}
          className="absolute left-16 z-10 flex h-6 w-6 items-center justify-center rounded-full bg-background/90 border border-border/60 text-muted hover:text-foreground shadow-sm backdrop-blur-sm transition-all"
          aria-label="向左滚动"
        >
          <ChevronLeft className="h-3.5 w-3.5" />
        </button>
      )}

      <div
        ref={scrollRef}
        className="flex items-center gap-2 overflow-x-auto scrollbar-hide scroll-smooth"
        style={{ scrollbarWidth: "none", msOverflowStyle: "none" }}
      >
        <button
          type="button"
          onClick={() => onSelect(null)}
          className={`shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 ${
            selectedPublisher === null
              ? "bg-accent/20 border-accent/50 text-accent"
              : "border-border/60 text-muted hover:text-foreground hover:border-border"
          }`}
        >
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
            className={`shrink-0 rounded-lg border px-3 py-1.5 text-xs font-medium transition-all duration-200 whitespace-nowrap ${
              selectedPublisher === publisher.name
                ? "bg-accent/20 border-accent/50 text-accent"
                : "border-border/60 text-muted hover:text-foreground hover:border-border"
            }`}
          >
            {publisher.name}
            {publisher.count > 0 && <span className="ml-1 text-[10px] opacity-60">{publisher.count}</span>}
          </button>
        ))}
      </div>

      {canScrollRight && (
        <button
          type="button"
          onClick={() => scroll("right")}
          className="absolute right-0 z-10 flex h-6 w-6 items-center justify-center rounded-full bg-background/90 border border-border/60 text-muted hover:text-foreground shadow-sm backdrop-blur-sm transition-all"
          aria-label="向右滚动"
        >
          <ChevronRight className="h-3.5 w-3.5" />
        </button>
      )}

      {canScrollLeft && (
        <div className="pointer-events-none absolute left-14 top-0 bottom-0 w-6 bg-gradient-to-r from-background to-transparent z-[5]" />
      )}
      {canScrollRight && (
        <div className="pointer-events-none absolute right-0 top-0 bottom-0 w-6 bg-gradient-to-l from-background to-transparent z-[5]" />
      )}
    </div>
  );
}
