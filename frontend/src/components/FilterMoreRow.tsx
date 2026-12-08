"use client";

import { Children, useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useTranslation } from "@/lib/i18n";

/**
 * 单行 chip 筛选行（分类 / 原作）。
 * 选项一屏放得下时与普通行无差别；放不下时右侧才出现「更多」，
 * 点开在下方平铺全部选项 —— 不再靠横向拖动，也不再需要边缘渐隐遮罩。
 *
 * 大库（上万个标签 / 几千个原作）不能把全部选项都挂到 DOM 上：
 * 一次切换书库要排上万个 flex item，主线程会卡住，连鼠标都掉帧。
 * 因此单行只渲染前 rowLimit 个，面板最多渲染 panelLimit 个，
 * 超出部分交给调用方的搜索框缩小范围。
 */
export default function FilterMoreRow({
  children,
  panel,
  className = "",
  panelMaxHeight = 220,
  rowLimit = 24,
  panelLimit = 200,
  forceMore = false,
}: {
  children: ReactNode;
  /** 面板里的内容，缺省与单行里的一致 */
  panel?: ReactNode;
  className?: string;
  panelMaxHeight?: number;
  /** 单行最多渲染多少个选项，超出只在「更多」里出现 */
  rowLimit?: number;
  /** 面板最多渲染多少个选项（防止一次性铺几千个节点） */
  panelLimit?: number;
  /** 调用方自己截断了 children 时，用它强制显示「更多」 */
  forceMore?: boolean;
}) {
  const t = useTranslation();
  const rowRef = useRef<HTMLDivElement | null>(null);
  const [overflowing, setOverflowing] = useState(false);
  const [open, setOpen] = useState(false);

  const items = Children.toArray(children);
  const visibleItems = rowLimit > 0 ? items.slice(0, rowLimit) : items;
  // 被 rowLimit 截断时即使没有横向溢出，也要给出「更多」入口
  const truncated = visibleItems.length < items.length || forceMore;
  const needsMore = overflowing || truncated;
  const panelItems = panelLimit > 0 ? items.slice(0, panelLimit) : items;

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
    if (!needsMore) setOpen(false);
  }, [needsMore]);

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
          {visibleItems}
        </div>
        {/*
         * 「更多」按钮始终占位，不需要时只隐藏不可见：
         * 如果按需挂载/卸载，按钮出现会让行变窄、测量结果翻转成「不溢出」，
         * 按钮再消失、又溢出……形成渲染死循环，主线程一直被占满（表现为鼠标卡顿）。
         */}
        <button
          type="button"
          onClick={() => setOpen((prev) => !prev)}
          aria-expanded={open}
          aria-hidden={!needsMore}
          tabIndex={needsMore ? 0 : -1}
          className={`shrink-0 rounded-lg border border-dashed px-2.5 py-1.5 text-xs font-medium transition-all ${
            !needsMore ? "invisible" : ""
          } ${
            open
              ? "border-accent/50 bg-accent/10 text-accent hover:text-foreground"
              : "border-border/60 text-muted hover:text-foreground hover:border-border"
          }`}
        >
          {open ? t.common.collapse : t.common.more}
        </button>
      </div>

      {open && needsMore && (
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
            {panel ?? (
              <>
                {panelItems}
                {panelItems.length < items.length && (
                  <span className="px-1 text-[11px] text-muted/70">{t.common.partialResults}</span>
                )}
              </>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
