"use client";

import Image from "next/image";
import Link from "next/link";
import { memo, useCallback, useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { createPortal } from "react-dom";
import { Comic } from "@/types/comic";
import { BookOpen, Heart, Star, Info, GripVertical, Globe, Check, Layers, Loader2 } from "lucide-react";
import NSFWCoverGuard from "@/components/NSFWCoverGuard";
import { usePrivacyMode } from "@/hooks/usePrivacyMode";
import { isNSFW } from "@/lib/nsfw";
import { useTranslation } from "@/lib/i18n";
import type { ApiComicTag } from "@/hooks/useComicTypes";
import { libraryCardState } from "@/lib/library-card";
import { isOnlineComicId } from "@/lib/online-id";
import "./book-card-size.css";
import "./library-book-card.css";

// Check if file is a novel type: prioritize DB type field, fallback to filename extension
function isNovelFile(filename?: string): boolean {
  if (!filename) return false;
  const ext = filename.toLowerCase();
  return ext.endsWith(".txt") || ext.endsWith(".epub") || ext.endsWith(".mobi") || ext.endsWith(".azw3") || ext.endsWith(".html") || ext.endsWith(".htm");
}

function getReaderUrl(comic: Comic): string {
  // 优先使用数据库中的 type 字段判断（支持 mobi 漫画等特殊情况）
  if (comic.type === "comic") return `/reader/${comic.id}`;
  if (comic.type === "novel") return `/novel/${comic.id}`;
  // fallback: 按文件后缀判断
  return isNovelFile(comic.filename)
    ? `/novel/${comic.id}`
    : `/reader/${comic.id}`;
}

const tagStyleMap: Record<string, string> = {
  Action: "tag-action",
  Romance: "tag-romance",
  Comedy: "tag-comedy",
  Fantasy: "tag-fantasy",
  Horror: "tag-horror",
  "Sci-Fi": "tag-sci-fi",
  Drama: "tag-drama",
  "Slice of Life": "tag-slice-of-life",
  Adventure: "tag-adventure",
  Mystery: "tag-mystery",
};

/** 从DB color字段生成内联样式，fallback到预设CSS类 */
function getTagStyle(tag: string | ApiComicTag): { className?: string; style?: React.CSSProperties } {
  const name = typeof tag === "string" ? tag : tag.name;
  const color = typeof tag === "string" ? "" : (tag.color || "");

  // 如果DB中设置了自定义颜色（hex格式），使用内联样式。
  // 文字色走 CSS 变量而不是内联 color，这样 hover 时仍能被强调色覆盖。
  if (color && color.startsWith("#")) {
    return {
      className: "tag-chip-ink",
      style: {
        background: `${color}26`, // 15% opacity
        "--tag-ink": color,
      } as React.CSSProperties,
    };
  }

  // fallback: 预设映射 → 默认灰色
  const cls = tagStyleMap[name] || "tag-default";
  return { className: cls };
}

interface ComicCardProps {
  comic: Comic;
  onClick?: (comic: Comic, event?: React.MouseEvent) => void;
  /** 从详情/阅读器返回书架时短暂高亮定位 */
  located?: boolean;
  isReal?: boolean;
  viewMode?: "grid" | "list";
  batchMode?: boolean;
  isSelected?: boolean;
  onSelect?: (id: string, shiftKey?: boolean) => void;
  draggable?: boolean;
  onDragStart?: (id: string) => void;
  onDragOver?: (id: string) => void;
  onDragEnd?: () => void;
  isDragOver?: boolean;
  /** 标记此卡片是否正在被拖拽 */
  isDragging?: boolean;
  /** 带颜色的原始标签数据 */
  tagData?: ApiComicTag[];
  /** 右键菜单回调 */
  onContextMenu?: (e: React.MouseEvent, comic: Comic) => void;
  /** 交错入场动画索引，不传则不启用 */
  animationIndex?: number;
  /** 删除动画：设为 true 时播放收缩消失动画 */
  isRemoving?: boolean;
  /** Poster aspect ratio override (CSS value like "3/4", "2/3") */
  posterAspect?: string;
  /** Compact mode: smaller padding, hide tags, single-line title */
  compact?: boolean;
  /** Title max visible lines */
  titleMaxLines?: 1 | 2 | 3;
  /** Show star rating on card */
  showRating?: boolean;
  /** Show reading progress bar */
  showProgress?: boolean;
  /** Hide metadata (tags, badges) */
  hideMeta?: boolean;
  appearance?: "default" | "shelf";
  onToggleFavorite?: (id: string) => void;
  favoritePending?: boolean;
  /** 书架卡片：点击作者名按该作者筛选（原地筛选，不刷新页面） */
  onAuthorClick?: (author: string) => void;
  /** 书架卡片：点击原作名按该原作筛选（原地筛选，不刷新页面） */
  onPublisherClick?: (publisher: string) => void;
  /** 书架卡片：点击标签只看该标签 */
  onTagClick?: (tag: string) => void;
}

/** 渲染标签chip；传入 onClick 时整块可点（用于「只看这个标签」） */
function TagChip({
  tag,
  tagObj,
  onClick,
}: {
  tag: string;
  tagObj?: ApiComicTag;
  onClick?: (tag: string) => void;
}) {
  const source = tagObj || tag;
  const { className, style } = getTagStyle(source);
  const name = typeof source === "string" ? source : source.name;
  const chipClass = `inline-flex items-center rounded-md px-2 py-0.5 text-[10px] leading-normal font-medium ${className || ""}`;
  if (onClick) {
    return (
      <button
        type="button"
        className={`tag-chip-link ${chipClass}`}
        style={style}
        title={`只看「${name}」`}
        onClick={(event) => {
          event.preventDefault();
          event.stopPropagation();
          onClick(name);
        }}
      >
        {name}
      </button>
    );
  }
  return (
    <span className={chipClass} style={style}>
      {name}
    </span>
  );
}

/**
 * 原作 chip：样式与普通标签一致，作为标签行的第一个 chip，
 * 与标签共享「最多两行」的折叠预算（不再单独占一行）。
 */
function PublisherChip({
  publisher,
  onClick,
}: {
  publisher: string;
  onClick?: (publisher: string) => void;
}) {
  const chipClass = "library-book-publisher inline-flex items-center rounded-md px-2 py-0.5 text-[10px] leading-normal font-medium tag-default";
  if (onClick) {
    return (
      <button
        type="button"
        className={`tag-chip-link ${chipClass}`}
        title={publisher}
        aria-label={`只看原作：${publisher}`}
        onClick={(event) => {
          event.preventDefault();
          event.stopPropagation();
          onClick(publisher);
        }}
      >
        {publisher}
      </button>
    );
  }
  return (
    <span className={chipClass} title={publisher}>
      {publisher}
    </span>
  );
}

/**
 * 折叠出来的 +N：悬停 / 聚焦 / 点击展开浮层，浮层里每个标签同样可点（只看该标签）。
 * 浮层 portal 到 body + fixed 定位：书库页的卡片、网格、滚动容器都可能裁剪绝对定位元素，
 * 挂到 body 才不会被裁掉或被相邻卡片盖住。
 */
function TagMore({
  tags,
  tagMap,
  onTagClick,
}: {
  tags: string[];
  tagMap?: Map<string, ApiComicTag>;
  onTagClick?: (tag: string) => void;
}) {
  const btnRef = useRef<HTMLButtonElement | null>(null);
  const popRef = useRef<HTMLDivElement | null>(null);
  const closeTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{ left: number; top: number; width: number; up: boolean } | null>(null);

  const cancelClose = useCallback(() => {
    if (closeTimer.current) {
      clearTimeout(closeTimer.current);
      closeTimer.current = null;
    }
  }, []);

  // 留缓冲：鼠标从 +N 移到浮层中间有空隙
  const scheduleClose = useCallback(() => {
    cancelClose();
    closeTimer.current = setTimeout(() => setOpen(false), 240);
  }, [cancelClose]);

  const openNow = useCallback(() => {
    cancelClose();
    setOpen(true);
  }, [cancelClose]);

  // 浮层挂在 body 上，位置必须自己算：贴着 +N 展开，下方不够就向上翻，右侧越界就收进视口
  const place = useCallback(() => {
    const btn = btnRef.current;
    if (!btn) return;
    const rect = btn.getBoundingClientRect();
    const width = 240;
    const up = window.innerHeight - rect.bottom < 180 && rect.top > 180;
    let left = rect.left;
    if (left + width > window.innerWidth - 8) left = Math.max(8, window.innerWidth - 8 - width);
    setPos({ left, top: up ? rect.top - 6 : rect.bottom + 6, width, up });
  }, []);

  useLayoutEffect(() => {
    if (open) place();
  }, [open, place]);

  useEffect(() => {
    if (!open) return;
    const onMove = () => place();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    const onDown = (event: MouseEvent) => {
      const target = event.target as Node | null;
      if (btnRef.current?.contains(target) || popRef.current?.contains(target)) return;
      setOpen(false);
    };
    window.addEventListener("scroll", onMove, true);
    window.addEventListener("resize", onMove);
    window.addEventListener("keydown", onKey);
    document.addEventListener("mousedown", onDown);
    return () => {
      window.removeEventListener("scroll", onMove, true);
      window.removeEventListener("resize", onMove);
      window.removeEventListener("keydown", onKey);
      document.removeEventListener("mousedown", onDown);
    };
  }, [open, place]);

  useEffect(() => () => {
    if (closeTimer.current) clearTimeout(closeTimer.current);
  }, []);

  return (
    <span
      data-tag-more="1"
      className="flex flex-shrink-0 items-center"
      onMouseEnter={openNow}
      onMouseLeave={scheduleClose}
    >
      <button
        ref={btnRef}
        type="button"
        aria-haspopup="true"
        aria-expanded={open}
        aria-label={`其余 ${tags.length} 个标签`}
        title={`其余 ${tags.length} 个标签`}
        onFocus={openNow}
        onBlur={scheduleClose}
        onClick={(event) => {
          event.preventDefault();
          event.stopPropagation();
          if (open) setOpen(false);
          else openNow();
        }}
        className={`inline-flex items-center rounded-md border px-1.5 py-0.5 text-[10px] leading-normal font-medium transition-colors ${
          open
            ? "border-accent/60 bg-accent/10 text-accent"
            : "border-border/60 text-muted hover:border-accent/50 hover:text-accent"
        }`}
      >
        +{tags.length}
      </button>
      {open && pos &&
        createPortal(
          <div
            ref={popRef}
            style={{
              left: pos.left,
              top: pos.top,
              width: pos.width,
              transform: pos.up ? "translateY(-100%)" : undefined,
            }}
            className="fixed z-[80] rounded-lg border border-border bg-popover p-2 shadow-2xl shadow-black/50 ring-1 ring-black/20"
            onMouseEnter={cancelClose}
            onMouseLeave={scheduleClose}
          >
            <div className="mb-1.5 flex items-center justify-between gap-2 px-0.5">
              <span className="text-[10px] font-medium text-muted">其余 {tags.length} 个标签</span>
              {onTagClick ? <span className="text-[10px] text-muted/60">点击筛选</span> : null}
            </div>
            <div className="flex max-h-[200px] flex-wrap gap-1 overflow-y-auto">
              {tags.map((tag) => (
                <span key={tag} className="flex max-w-full flex-shrink-0 items-center">
                  <TagChip
                    tag={tag}
                    tagObj={tagMap?.get(tag)}
                    onClick={
                      onTagClick
                        ? (name: string) => {
                            onTagClick(name);
                            setOpen(false);
                          }
                        : undefined
                    }
                  />
                </span>
              ))}
            </div>
          </div>,
          document.body
        )}
    </span>
  );
}

/**
 * 标签列表：最多显示 maxLines 行，超出部分折叠成 +N（悬停可看全部）。
 *
 * 折叠数量按「真实宽度精确装箱」算：隐藏探针先量出每个 chip 和 +N 的宽度，
 * 再按 gap 顺序装行，二分出「连 +N 一起还能放下」的最大标签数。
 * 这样每行都填到极限，不会出现「明明还有空白却已经折叠」。
 */
function TagChips({
  tags,
  tagMap,
  maxLines = 2,
  className = "",
  onTagClick,
  leading,
}: {
  tags?: string[] | null;
  tagMap?: Map<string, ApiComicTag>;
  maxLines?: number;
  className?: string;
  onTagClick?: (tag: string) => void;
  /** 固定显示在最前面的 chip（原作），同样计入行数测量，但不会被折叠进 +N */
  leading?: React.ReactNode;
}) {
  const list = tags || [];
  const ref = useRef<HTMLDivElement | null>(null);
  const probeRef = useRef<HTMLDivElement | null>(null);
  const [visible, setVisible] = useState(list.length);
  const tagsKey = list.join("\u0001");

  // 标签集合变化：先全显，等宽度测量给出精确结果再折叠
  useEffect(() => {
    setVisible(list.length);
  }, [tagsKey, list.length]);

  useLayoutEffect(() => {
    const el = ref.current;
    const probe = probeRef.current;
    if (!el || !probe) return;
    const total = list.length;
    if (total === 0) return;
    const width = Math.round(el.clientWidth);
    if (width <= 0) return;

    // 探针与容器同宽：chip 上的 max-width:100% 才能解析出和真实布局一致的结果
    probe.style.width = `${width}px`;
    const nodes = Array.from(probe.children) as HTMLElement[];
    if (nodes.length < total + 1) return;

    const gap = parseFloat(getComputedStyle(el).columnGap) || 0;
    let idx = 0;
    let leadWidth = 0;
    if (leading) {
      leadWidth = nodes[idx].getBoundingClientRect().width;
      idx += 1;
    }
    const chipWidths: number[] = [];
    for (let i = 0; i < total; i += 1) {
      chipWidths.push(nodes[idx + i].getBoundingClientRect().width);
    }
    const moreWidth = nodes[idx + total].getBoundingClientRect().width;

    // 原作 + 前 k 个标签 + +N 能否塞进 maxLines 行（k === total 时没有 +N）
    const fits = (k: number): boolean => {
      const items: number[] = [];
      if (leading) items.push(leadWidth);
      for (let i = 0; i < k; i += 1) items.push(chipWidths[i]);
      if (k < total) items.push(moreWidth);
      let rows = 1;
      let used = 0;
      for (const w of items) {
        const next = used > 0 ? used + gap + w : w;
        if (used > 0 && next > width + 0.5) {
          rows += 1;
          if (rows > maxLines) return false;
          used = w;
        } else {
          used = next;
        }
      }
      return true;
    };

    // fits 对 k 单调递减，二分出「还能放下 +N」的最大标签数：每行填到极限，不留空白
    let lo = 0;
    let hi = total;
    while (lo < hi) {
      const mid = Math.ceil((lo + hi) / 2);
      if (fits(mid)) lo = mid;
      else hi = mid - 1;
    }
    if (visible !== lo) setVisible(lo);
  });

  if (list.length === 0 && !leading) return null;

  const shown = list.slice(0, Math.min(visible, list.length));
  const hiddenCount = list.length - shown.length;

  return (
    <div ref={ref} className={`flex flex-wrap items-center ${className}`}>
      {/* 隐藏探针：只用来量每个 chip 与 +N 的真实宽度，绝对定位不参与布局 */}
      <div
        ref={probeRef}
        aria-hidden="true"
        style={{
          position: "absolute",
          top: 0,
          left: 0,
          display: "flex",
          flexWrap: "nowrap",
          gap: 0,
          height: "auto",
          overflow: "hidden",
          visibility: "hidden",
          pointerEvents: "none",
        }}
      >
        {leading ? <span className="flex max-w-full flex-shrink-0 items-center">{leading}</span> : null}
        {list.map((tag) => (
          <span key={tag} className="flex max-w-full flex-shrink-0 items-center">
            <TagChip tag={tag} tagObj={tagMap?.get(tag)} />
          </span>
        ))}
        <span className="flex flex-shrink-0 items-center">
          <span className="inline-flex items-center rounded-md border px-1.5 py-0.5 text-[10px] leading-normal font-medium">+{Math.max(list.length, 1)}</span>
        </span>
      </div>
      {leading ? (
        <span className="flex max-w-full flex-shrink-0 items-center">
          {leading}
        </span>
      ) : null}
      {shown.map((tag) => (
        <span key={tag} className="flex max-w-full flex-shrink-0 items-center">
          <TagChip tag={tag} tagObj={tagMap?.get(tag)} onClick={onTagClick} />
        </span>
      ))}
      {hiddenCount > 0 && (
        <TagMore tags={list.slice(shown.length)} tagMap={tagMap} onTagClick={onTagClick} />
      )}
    </div>
  );
}

const ComicCard = memo(function ComicCard({
  comic,
  onClick,
  located = false,
  isReal,
  viewMode = "grid",
  batchMode,
  isSelected,
  onSelect,
  draggable,
  onDragStart,
  onDragOver,
  onDragEnd,
  isDragOver,
  isDragging,
  tagData,
  onContextMenu,
  animationIndex,
  isRemoving,
  posterAspect,
  compact = false,
  titleMaxLines = 2,
  showRating = false,
  showProgress = false,
  hideMeta = false,
  appearance = "default",
  onToggleFavorite,
  favoritePending = false,
  onAuthorClick,
  onPublisherClick,
  onTagClick,
}: ComicCardProps) {

  // 构建 tag name → ApiComicTag 的映射
  const tagMap = new Map<string, ApiComicTag>();
  if (tagData) {
    for (const t of tagData) {
      tagMap.set(t.name, t);
    }
  }
  const t = useTranslation();
  const { enabled: privacyEnabled, blurNSFW } = usePrivacyMode();
  const [coverLoaded, setCoverLoaded] = useState(false);

  // Detect landscape cover: aspect ratio > 1.3 means wide cover
  const isLandscape = (comic.coverAspectRatio ?? 0) > 1.3;
  const coverAspectClass = `aspect-[${posterAspect || "5/7"}]`;
  const coverObjectFit = "object-cover"; // Use cover to fill container properly

  const handleClick = (e: React.MouseEvent) => {
    if (batchMode) {
      e.preventDefault();
      e.stopPropagation();
      onSelect?.(comic.id, e.shiftKey);
    }
    onClick?.(comic, e);
  };

  // 通用右键处理
  const handleContextMenu = (e: React.MouseEvent) => {
    if (batchMode || !onContextMenu) return;
    e.preventDefault();
    e.stopPropagation();
    onContextMenu(e, comic);
  };

  if (viewMode === "list") {
    const shelfState = appearance === "shelf" ? libraryCardState(comic) : undefined;
    const listReaderUrl = shelfState ? shelfState.readerUrl : getReaderUrl(comic);
    const listDetailUrl = shelfState ? shelfState.detailUrl : `/comic/${comic.id}`;
    const listProgressPct = shelfState ? shelfState.progress : (comic.progress ?? 0);
    const shelfProgress = shelfState?.finished ? t.home.statusFinished : shelfState?.started ? `${shelfState.progress}%` : t.dashboard.unread;
    const shelfColumns = shelfState && <>
      <span className="library-list-format" title={!shelfState.seriesId && shelfState.formats.length > 1 ? shelfState.formats.join(" / ") : undefined}>{shelfState.seriesId ? t.comicCard.series : (shelfState.formatBadge || shelfState.format)}</span>
      <span className="library-list-progress">{shelfProgress}</span>
    </>;
    return (
      <div
        className={`group relative block overflow-hidden ${isDragOver ? "drag-over-target" : ""} ${isDragging ? "drag-active" : ""} ${animationIndex !== undefined ? "animate-card-in" : ""} ${isRemoving ? "animate-item-remove" : ""}`}
        style={animationIndex !== undefined ? { animationDelay: `${animationIndex * 40}ms` } : undefined}
        draggable={draggable}
        onContextMenu={handleContextMenu}
        onDragStart={(e) => {
          e.dataTransfer.effectAllowed = "move";
          onDragStart?.(comic.id);
        }}
        onDragOver={(e) => {
          e.preventDefault();
          onDragOver?.(comic.id);
        }}
        onDrop={(e) => {
          e.preventDefault();
          onDragEnd?.();
        }}
      >
        {batchMode ? (
          <div
            onClick={handleClick}
            className={`flex cursor-pointer items-center gap-3 sm:gap-4 rounded-xl p-2.5 sm:p-3 transition-all duration-200 ${
              isSelected
                ? "bg-accent/15 ring-1 ring-accent/50"
                : "bg-card hover:bg-card-hover"
            }`}
          >
            {/* Checkbox */}
            <div
              className={`flex h-5 w-5 flex-shrink-0 items-center justify-center rounded border-2 transition-all ${
                isSelected
                  ? "border-accent bg-accent"
                  : "border-muted/40"
              }`}
            >
              {isSelected && (
                <svg className="h-3 w-3 text-white" viewBox="0 0 12 12" fill="none">
                  <path d="M2 6l3 3 5-5" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
                </svg>
              )}
            </div>

            {/* Thumbnail */}
            <div className="relative h-20 w-14 sm:h-16 sm:w-12 flex-shrink-0 overflow-hidden rounded-lg">
              <Image src={comic.coverUrl} alt={comic.title} fill unoptimized={isReal} className="object-cover" sizes="56px" />
            </div>

            {/* Info */}
            <div className="min-w-0 flex-1">
              <h3 className="truncate text-sm font-medium text-foreground/90">{comic.title}</h3>
              <div className="mt-1 flex items-center gap-2">
                {comic.rating && comic.rating > 0 && (
                  <div className="flex items-center gap-0.5">
                    <Star className="h-3 w-3 fill-amber-400 text-amber-400" />
                    <span className="text-[10px] text-amber-400">{comic.rating}</span>
                  </div>
                )}
                {comic.externalRating != null && (
                  <div
                    className="flex items-center gap-0.5"
                    aria-label={`External rating: ${comic.externalRating}${comic.externalRatingMax ? ` out of ${comic.externalRatingMax}` : ""} from ${comic.externalRatingSource || "unknown"}`}
                  >
                    <Globe className="h-3 w-3 text-blue-400 dark:text-blue-200" />
                    <span className="text-[10px] text-blue-400 dark:text-blue-300">{comic.externalRating}</span>
                  </div>
                )}
              </div>
            </div>

            {shelfColumns}
            {!shelfState && comic.progress !== undefined && comic.progress > 0 && (
              <div className="flex-shrink-0 text-xs text-muted">{Math.round(comic.progress)}%</div>
            )}
            {shelfState && <span className="hidden h-4 w-4 shrink-0 sm:block" aria-hidden="true" />}
          </div>
        ) : (
          <div className="flex items-center gap-1 min-w-0">
            {draggable && (
              <div className="flex-shrink-0 cursor-grab text-muted/40 hover:text-muted active:cursor-grabbing">
                <GripVertical className="h-4 w-4" />
              </div>
            )}
            <Link
              href={listReaderUrl}
              onClick={(e) => onClick?.(comic, e)}
              className="flex flex-1 min-w-0 items-center gap-3 sm:gap-4 rounded-xl bg-card/70 backdrop-blur-sm border border-white/[0.04] p-2.5 sm:p-3 transition-all duration-200 group-hover:bg-card-hover group-hover:border-white/[0.08] group-hover:shadow-lg group-hover:shadow-accent/5"
            >
              {/* Thumbnail */}
              <div className="relative h-20 w-14 sm:h-16 sm:w-12 flex-shrink-0 overflow-hidden rounded-lg">
                <NSFWCoverGuard src={comic.coverUrl} alt={comic.title} isNSFW={isNSFW(comic)} blurEnabled={privacyEnabled && blurNSFW} fill unoptimized={isReal} className="object-cover image-outline" sizes="56px" />
                {comic.isFavorite && (
                  <div className="absolute top-0.5 right-0.5 z-10">
                    <Heart className="h-3 w-3 fill-rose-500 text-rose-500" />
                  </div>
                )}
                {/* 阅读进度条（移动端） */}
                {listProgressPct > 0 && (
                  <div className="absolute bottom-0 left-0 right-0 h-1 bg-black/40 sm:hidden">
                    <div className="h-full bg-accent" style={{ width: `${listProgressPct}%` }} />
                  </div>
                )}
              </div>

              {/* Info */}
              <div className="min-w-0 flex-1">
                <h3 className="truncate text-sm font-medium text-foreground/90 group-hover:text-foreground text-balance">{comic.title}</h3>
                {/* 作者（如果有） */}
                {comic.author && (
                  <p className="mt-0.5 truncate text-[11px] text-muted/60 sm:hidden">{comic.author}</p>
                )}
                <div className="mt-1 flex items-center gap-2 overflow-hidden">
                  {comic.rating && comic.rating > 0 && (
                    <div className="flex-shrink-0 flex items-center gap-0.5">
                      <Star className="h-3 w-3 fill-amber-400 text-amber-400" />
                      <span className="text-[10px] text-amber-400">{comic.rating}</span>
                    </div>
                  )}
                  {comic.externalRating != null && (
                    <div
                      className="flex-shrink-0 flex items-center gap-0.5"
                      aria-label={`External rating: ${comic.externalRating}${comic.externalRatingMax ? ` out of ${comic.externalRatingMax}` : ""} from ${comic.externalRatingSource || "unknown"}`}
                    >
                      <Globe className="h-3 w-3 text-blue-400 dark:text-blue-200" />
                      <span className="text-[10px] text-blue-400 dark:text-blue-300">{comic.externalRating}</span>
                    </div>
                  )}
                  <div className="flex flex-wrap items-center gap-1">
                    {(comic.tags || []).map((tag) => (
                      <span key={tag} className="flex-shrink-0">
                        <TagChip tag={tag} tagObj={tagMap.get(tag)} />
                      </span>
                    ))}
                  </div>
                </div>
              </div>

              {/* Progress (桌面端数字显示) */}
              {shelfColumns}
              {!shelfState && comic.progress !== undefined && comic.progress > 0 && (
                <div className="hidden sm:block flex-shrink-0 text-xs text-muted">{Math.round(comic.progress)}%</div>
              )}

              <BookOpen className="h-4 w-4 flex-shrink-0 text-muted opacity-0 transition-opacity group-hover:opacity-100 hidden sm:block" />
            </Link>

            {/* Detail link — 移动端始终显示 */}
            {isReal && (
              <Link
                href={listDetailUrl}
                className="flex-shrink-0 rounded-lg p-2 text-muted/60 sm:text-muted/40 transition-colors hover:bg-card hover:text-muted"
                title={t.comicCard.detail}
                onClick={(e) => {
                  e.stopPropagation();
                  onClick?.(comic, e);
                }}
              >
                <Info className="h-4 w-4" />
              </Link>
            )}
          </div>
        )}
      </div>
    );
  }

  if (appearance === "shelf") {
    const state = libraryCardState(comic);
    const unit = state.unit === "item" ? t.comicCard.itemUnit : state.unit === "chapter" ? (t.continueReading.chapterUnit || t.continueReading.chapter) : t.continueReading.pageUnit;
    const progressLabel = state.finished ? t.home.statusFinished : !state.started ? t.dashboard.unread : `${state.progress}%`;
    const sizeLabel = state.total > 0 ? `${state.total} ${unit}` : "";
    const publisher = (comic.publisher || "").trim();
    const metadata = [comic.author, sizeLabel].filter(Boolean).join(" · ");
    const favoriteLabel = state.seriesId
      ? (comic.isFavorite ? "取消收藏整个系列（含全部卷）" : "收藏整个系列（含全部卷）")
      : (comic.isFavorite ? (t.contextMenu?.unfavorite || t.batch.unfavorite) : (t.contextMenu?.favorite || t.batch.favorite));
    const cover = <>
      {!coverLoaded && <div className="absolute inset-0 skeleton-shimmer" aria-hidden="true" />}
      <NSFWCoverGuard src={comic.coverUrl} alt={comic.title} isNSFW={isNSFW(comic)} blurEnabled={privacyEnabled && blurNSFW}
        fill unoptimized={isReal} className={`object-cover ${coverLoaded ? "opacity-100" : "opacity-0"}`}
        sizes="(max-width: 639px) 50vw, 300px"
        onLoad={() => setCoverLoaded(true)} onError={() => setCoverLoaded(true)} />
      {state.showProgress && <span className="library-book-progress" title={progressLabel} aria-label={progressLabel}
        style={{ "--library-progress": `${state.progress}%`, "--library-progress-color": state.progressColor } as CSSProperties}>
        <span>{state.finished ? <Check size={16} /> : progressLabel}</span>
      </span>}
      <span className="library-book-format" title={!state.seriesId && state.formats.length > 1 ? state.formats.join(" / ") : undefined}>{state.seriesId ? <><Layers size={11} />{t.comicCard.series}</> : (state.formatBadge || state.format)}</span>
      {draggable && !batchMode && <span className="library-book-drag" aria-hidden="true"><GripVertical size={16} /></span>}
    </>;
    return <article
      data-comic-id={comic.id}
      className={`group library-book-card${isSelected && batchMode ? " library-selected" : ""} ${located ? " library-card-located" : ""} ${isDragOver ? "drag-over-target" : ""} ${isDragging ? "drag-active" : ""} ${animationIndex !== undefined ? "animate-card-in" : ""} ${isRemoving ? "animate-item-remove" : ""}`}
      style={animationIndex !== undefined ? { animationDelay: `${animationIndex * 40}ms` } : undefined}
      draggable={draggable}
      onContextMenu={handleContextMenu}
      onDragStart={(e) => { e.dataTransfer.effectAllowed = "move"; onDragStart?.(comic.id); }}
      onDragOver={(e) => { e.preventDefault(); onDragOver?.(comic.id); }}
      onDrop={(e) => { e.preventDefault(); onDragEnd?.(); }}
    >
      {batchMode ? <div className="library-book-cover">{cover}</div> : <Link href={state.readerUrl} className="library-book-cover"
        aria-label={`${t.contextMenu?.read || t.dashboard.continueAction} ${comic.title}`} onClick={(e) => onClick?.(comic, e)}>{cover}</Link>}
      <h3 className="library-book-title" title={comic.title}>
        {isReal && !batchMode ? <Link href={state.detailUrl} aria-label={`${t.comicCard.detail} ${comic.title}`}>{comic.title}</Link> : <span>{comic.title}</span>}
      </h3>
      <p className="library-book-meta" title={metadata}>
        {comic.author && (onAuthorClick ? (
          <button
            type="button"
            className="library-book-meta-link"
            title={`只看作者：${comic.author}`}
            onClick={(event) => {
              event.preventDefault();
              event.stopPropagation();
              onAuthorClick(comic.author!);
            }}
          >
            {comic.author}
          </button>
        ) : (
          <span>{comic.author}</span>
        ))}
        {comic.author && sizeLabel ? <span aria-hidden="true"> · </span> : null}
        {sizeLabel}
      </p>
      {!hideMeta && !compact && (publisher !== "" || (comic.tags?.length ?? 0) > 0 || (comic.rating ?? 0) > 0 || comic.externalRating != null) && <div className="library-book-extra">
        {(comic.rating ?? 0) > 0 && <span className="library-book-rating text-amber-400" title={`${t.comicDetail.rating}: ${comic.rating}`}><Star size={11} fill="currentColor" />{comic.rating}</span>}
        {comic.externalRating != null && <span className="library-book-rating text-blue-400" title={`${t.comicDetail.externalRating}: ${comic.externalRating}${comic.externalRatingMax ? `/${comic.externalRatingMax}` : ""} · ${comic.externalRatingSource || ""}`}><Globe size={11} />{comic.externalRating}</span>}
        <TagChips
          tags={comic.tags}
          tagMap={tagMap}
          maxLines={2}
          className="library-book-tags"
          onTagClick={onTagClick}
          leading={publisher !== "" ? <PublisherChip publisher={publisher} onClick={onPublisherClick} /> : undefined}
        />
      </div>}
      {batchMode ? <button type="button" className="library-select-target" aria-label={`${t.comicCard.select} ${comic.title}`} aria-pressed={Boolean(isSelected)} onClick={handleClick}>
        <span className="library-select-check" aria-hidden="true">{isSelected && <Check size={16} />}</span>
      </button> : onToggleFavorite ? <button type="button" className={`library-book-favorite${comic.isFavorite ? " library-saved" : ""}`}
        onClick={() => onToggleFavorite(comic.id)} disabled={favoritePending} aria-pressed={Boolean(comic.isFavorite)} aria-label={`${favoriteLabel} ${comic.title}`} title={favoriteLabel}>
        {favoritePending ? <Loader2 size={16} className="animate-spin" /> : <Heart size={16} fill={comic.isFavorite ? "currentColor" : "none"} />}
      </button> : comic.isFavorite && <span className="library-book-favorite library-saved" title={t.contextMenu?.favorite || t.batch.favorite}><Heart size={16} fill="currentColor" /></span>}
    </article>;
  }

  // Grid view
  return (
    <div
      data-comic-id={comic.id}
      className={`group relative hover:z-30 ${located ? "library-card-located" : ""} ${isDragOver ? "drag-over-target" : ""} ${isDragging ? "drag-active" : ""} ${animationIndex !== undefined ? "animate-card-in" : ""} ${isRemoving ? "animate-item-remove" : ""}`}
      style={animationIndex !== undefined ? { animationDelay: `${animationIndex * 40}ms` } : undefined}
      draggable={draggable}
      onContextMenu={handleContextMenu}
      onDragStart={(e) => {
        e.dataTransfer.effectAllowed = "move";
        onDragStart?.(comic.id);
      }}
      onDragOver={(e) => {
        e.preventDefault();
        onDragOver?.(comic.id);
      }}
      onDrop={(e) => {
        e.preventDefault();
        onDragEnd?.();
      }}
    >
      {batchMode ? (
        <div onClick={handleClick} className="cursor-pointer">
          {/* Batch Selection Overlay */}
          <div
            className={`relative overflow-hidden rounded-xl bg-card/70 backdrop-blur-sm border border-white/[0.04] transition-all duration-300 ease-out ${
              isSelected ? "ring-2 ring-accent scale-[0.96]" : "hover:scale-[1.03]"
            }`}
          >
            {/* Checkbox */}
            <div className="absolute top-2 left-2 z-20">
              <div
                className={`flex h-6 w-6 items-center justify-center rounded-md border-2 transition-all ${
                  isSelected
                    ? "border-accent bg-accent shadow-lg shadow-accent/30"
                    : "border-white/40 bg-black/30 backdrop-blur-sm"
                }`}
              >
                {isSelected && (
                  <svg className="h-3.5 w-3.5 text-white" viewBox="0 0 12 12" fill="none">
                    <path d="M2 6l3 3 5-5" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
                  </svg>
                )}
              </div>
            </div>

            <div className={`relative ${coverAspectClass} w-full overflow-hidden`}>
              <NSFWCoverGuard src={comic.coverUrl} alt={comic.title} isNSFW={isNSFW(comic)} blurEnabled={privacyEnabled && blurNSFW} fill unoptimized={isReal} className={coverObjectFit} sizes="(max-width: 640px) 50vw, (max-width: 1024px) 33vw, 20vw" />
              {comic.progress !== undefined && comic.progress > 0 && (
                <div className="absolute bottom-0 left-0 right-0 h-1 bg-black/40">
                  <div className="h-full bg-accent transition-all duration-300" style={{ width: `${comic.progress}%` }} />
                </div>
              )}
            </div>
            <div className="p-3">
              <h3 className={`mb-2 text-sm font-medium text-foreground/90 ${titleMaxLines === 1 ? "truncate" : `line-clamp-${titleMaxLines}`}`}>{comic.title}</h3>
              {/* 在线书显示缓存的简介，书库列表也能看出作品内容 */}
              {isOnlineComicId(comic.id) && comic.description && (
                <p className="mb-2 line-clamp-2 text-[11px] leading-4 text-muted/70">{comic.description}</p>
              )}
<TagChips tags={comic.tags} tagMap={tagMap} maxLines={2} className="gap-1.5" onTagClick={onTagClick} />
            </div>
          </div>
        </div>
      ) : (
        <>
          {/* Drag handle overlay */}
          {draggable && (
            <div className="absolute top-2 left-2 z-20 cursor-grab rounded-md bg-black/40 p-1 opacity-0 backdrop-blur-sm transition-opacity group-hover:opacity-100 active:cursor-grabbing">
              <GripVertical className="h-4 w-4 text-white/70" />
            </div>
          )}

          <div className={`motion-cover relative overflow-hidden rounded-xl bg-card/70 backdrop-blur-sm border border-white/[0.04] group-hover:shadow-accent/10 group-hover:border-white/[0.08] ${compact ? "shadow-sm" : ""}`}>
            {/* Cover Image — 点击进入阅读 */}
            <Link
              href={getReaderUrl(comic)}
              className="block"
              onClick={(e) => onClick?.(comic, e)}
            >
              <div className={`relative ${coverAspectClass} w-full overflow-hidden ${isLandscape ? "bg-black/5 dark:bg-white/5" : ""}`}>
                {/* 骨架屏加载占位 */}
                {!coverLoaded && (
                  <div className="absolute inset-0 animate-pulse bg-gradient-to-b from-muted/30 to-muted/10" />
                )}
                <NSFWCoverGuard
                  src={comic.coverUrl}
                  alt={comic.title}
                  isNSFW={isNSFW(comic)}
                  blurEnabled={privacyEnabled && blurNSFW}
                  fill
                  unoptimized={isReal}
                  className={`${coverObjectFit} image-outline transition-all duration-500 group-hover:scale-110 ${
                    coverLoaded ? "opacity-100" : "opacity-0"
                  }`}
                  sizes="(max-width: 640px) 50vw, (max-width: 1024px) 33vw, 20vw"
                  onLoad={() => setCoverLoaded(true)}
                  onError={() => setCoverLoaded(true)}
                />

                <div className="absolute inset-0 bg-gradient-to-t from-black/80 via-transparent to-transparent opacity-0 transition-opacity duration-300 group-hover:opacity-100" />

                {comic.isFavorite && (
                  <div className="absolute top-2 right-2 z-10">
                    <Heart className="h-4 w-4 fill-rose-500 text-rose-500 drop-shadow-lg" />
                  </div>
                )}

                {comic.externalRating != null && (
                  <div
                    className={`absolute ${comic.isFavorite ? "top-10" : "top-2"} right-2 z-10 flex items-center gap-0.5 rounded-md bg-black/60 px-1.5 py-0.5 backdrop-blur-sm`}
                    aria-label={`External rating: ${comic.externalRating}${comic.externalRatingMax ? ` out of ${comic.externalRatingMax}` : ""} from ${comic.externalRatingSource || "unknown"}`}
                  >
                    <Globe className="h-3 w-3 text-blue-400 dark:text-blue-200" />
                    <span className="text-[10px] font-medium text-blue-400 dark:text-blue-300">
                      {comic.externalRating}
                    </span>
                  </div>
                )}

                {comic.rating && comic.rating > 0 && (
                  <div className="absolute top-2 left-2 z-10 flex items-center gap-0.5 rounded-md bg-black/60 px-1.5 py-0.5 backdrop-blur-sm">
                    <Star className="h-3 w-3 fill-amber-400 text-amber-400" />
                    <span className="text-[10px] font-medium text-amber-400">{comic.rating}</span>
                  </div>
                )}


                <div className="absolute inset-0 flex items-center justify-center opacity-0 transition-all duration-300 group-hover:opacity-100">
                  <div className="flex h-14 w-14 items-center justify-center rounded-full bg-accent/90 shadow-lg shadow-accent/30 backdrop-blur-sm transition-transform duration-300 group-hover:scale-100 scale-75">
                    <BookOpen className="h-6 w-6 text-white" />
                  </div>
                </div>

                {comic.progress !== undefined && comic.progress > 0 && (
                  <div className="absolute bottom-0 left-0 right-0 h-1 bg-black/40">
                    <div className="h-full bg-accent transition-all duration-300" style={{ width: `${comic.progress}%` }} />
                  </div>
                )}
              </div>
            </Link>

            {/* 底部信息区 — 名字点击进入详情 */}
            <div className="p-3">
              {isReal ? (
                <Link
                  href={`/comic/${comic.id}`}
                  className="mb-2 block truncate text-sm font-medium text-foreground/90 transition-colors hover:text-accent text-balance"
                  onClick={(e) => {
                    e.stopPropagation();
                    onClick?.(comic, e);
                  }}
                  title={comic.title}
                >
                  {comic.title}
                </Link>
              ) : (
                <h3 className={`mb-2 text-sm font-medium text-foreground/90 text-balance ${titleMaxLines === 1 ? "truncate" : `line-clamp-${titleMaxLines}`}`}>{comic.title}</h3>
              )}
              <TagChips tags={comic.tags} tagMap={tagMap} maxLines={2} className="gap-1.5" onTagClick={onTagClick} />
            </div>
          </div>


        </>
      )}
    </div>
  );
});

export default ComicCard;
