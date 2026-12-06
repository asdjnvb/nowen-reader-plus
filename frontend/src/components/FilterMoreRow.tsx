"use client";

import { useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useTranslation } from "@/lib/i18n";

/**
 * 单行 chip 筛选行（分类 / 原作）。
 * 选项一屏放得下时与普通行无差别；放不下时右侧才出现「更多」，
 * 点开在下方平铺全部选项 —— 不再靠横向拖动，也不再需要边缘渐隐遮罩。
 */
export default function FilterMoreRow({
  children,
  panel,
  className = "",
  panelMaxHeight = 220,
}: {
  children: ReactNode;
  /** 面板里的内容，缺省与单行里的一致 */
  panel?: ReactNode;
  className?: string;
  panelMaxHeight?: number;
}) {
  const t = useTranslation();
  const rowRef = useRef<HTMLDivElement | null>(null);
  const [overflowing, setOverflowing] = useState(false);
  const [open, setOpen] = useState(false);

  const measure = useCallback(() => {
    const el = rowRef.current;
    if (!el) return;
    setOverflowing(el.scrollWidth > el.clientWidth + 1);
  }, []);

  // 每次渲染后测量：chip 数量、容器宽度、字体缩放都会影响是否溢出
  useLayoutEffect(() => {
    measure();
  });

  useEffect(() => {
    const el = rowRef.current;
    if (!el) return;
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    window.addEventListener("resize", measure);
    return () => {
      observer.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [measure]);

  // 不再溢出时自动收起，避免「更多」消失而面板还挂在页面上
  useEffect(() => {
    if (!overflowing) setOpen(false);
  }, [overflowing]);

  // 点面板外或按 Esc 收起
  useEffect(() => {
    if (!open) return;
    const onPointerDown = (event: MouseEvent | TouchEvent) => {
      const target = event.target as Element | null;
      if (!target || !target.closest?.("[data-filter-more]")) setOpen(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    document.addEventListener("mousedown", onPointerDown);
    document.addEventListener("touchstart", onPointerDown, { passive: true });
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("mousedown", onPointerDown);
      document.removeEventListener("touchstart", onPointerDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [open]);

  return (
    <div className="relative min-w-0 flex-1" data-filter-more="">
      <div className="flex min-w-0 items-center gap-2">
        <div
          ref={rowRef}
          className={`flex min-w-0 flex-1 items-center gap-2 overflow-x-auto scrollbar-hide scroll-smooth ${className}`}
          style={{ scrollbarWidth: "none", msOverflowStyle: "none" }}
        >
          {children}
        </div>
        {overflowing && (
          <button
            type="button"
            onClick={() => setOpen((prev) => !prev)}
            aria-expanded={open}
            className={`shrink-0 rounded-lg border border-dashed px-2.5 py-1.5 text-xs font-medium transition-all ${
              open
                ? "border-accent/50 bg-accent/10 text-accent hover:text-foreground"
                : "border-border/60 text-muted hover:text-foreground hover:border-border"
            }`}
          >
            {open ? t.common.collapse : t.common.more}
          </button>
        )}
      </div>

      {open && overflowing && (
        <div
          className="absolute left-0 right-0 top-full z-30 mt-1 overflow-hidden rounded-xl border border-border/60 bg-card/95 shadow-xl backdrop-blur-sm"
          onClick={(event) => {
            // 选中任意一项就收起面板，不用再点一次「收起」
            if ((event.target as HTMLElement).closest("button")) setOpen(false);
          }}
        >
          <div
            className="flex flex-wrap items-center gap-2 overflow-y-auto p-2"
            style={{ maxHeight: panelMaxHeight, scrollbarWidth: "thin" }}
          >
            {panel ?? children}
          </div>
        </div>
      )}
    </div>
  );
}
