"use client";

import { apiPath } from "@/lib/base-path";
import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import Image from "next/image";
import {
  Clock,
  BookOpen,
  Filter,
  SortAsc,
  CalendarDays,
  Timer,
  BookMarked,
  Sparkles,
  Globe2,
  Trash2,
} from "lucide-react";
import { calculateStoredReadingProgress, getReadingPageNumber, isStoredReadingFinished } from "@/lib/progress";

export interface HistoryComic {
  id: string;
  title: string;
  filename: string;
  pageCount: number;
  fileSize: number;
  lastReadPage: number;
  lastReadAt: string | null;
  totalReadTime: number;
  coverUrl: string;
  coverAspectRatio: number;
  readingStatus?: string;
  type: string;
  author: string;
  /** 来自在线书库（书源虚拟书） */
  isOnline?: boolean;
  sourceName?: string;
}

interface ComicGroup {
  label: string;
  key: string;
  items: HistoryComic[];
}

type FilterKey = "all" | "comic" | "novel" | "reading" | "finished";
type SortKey = "recent" | "duration" | "progress";

// 筛选只按内容类型分（漫画 / 小说），在线书按类型并入，来源用卡片徽章区分，
// 避免同一本书既出现在「小说」又出现在「在线书库」里造成重复观感。
const FILTERS: { key: FilterKey; label: string }[] = [
  { key: "all", label: "全部" },
  { key: "comic", label: "漫画" },
  { key: "novel", label: "小说" },
  { key: "reading", label: "在读" },
  { key: "finished", label: "已完成" },
];

const SORTS: { key: SortKey; label: string }[] = [
  { key: "recent", label: "最近阅读" },
  { key: "duration", label: "阅读时长" },
  { key: "progress", label: "阅读进度" },
];

const GROUP_ORDER = ["今天", "昨天", "近 7 天", "更早"];

function formatDuration(seconds: number): string {
  if (!seconds || seconds <= 0) return "0 分钟";
  const h = Math.floor(seconds / 3600);
  const m = Math.floor((seconds % 3600) / 60);
  if (h > 0) return `${h} 小时 ${m > 0 ? m + " 分" : ""}`.trim();
  if (m > 0) return `${m} 分钟`;
  return `${seconds} 秒`;
}

function formatReadTime(dateStr: string | null): string {
  if (!dateStr) return "";
  const d = new Date(dateStr);
  if (isNaN(d.getTime())) return "";
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const target = new Date(d.getFullYear(), d.getMonth(), d.getDate());
  const diffDays = Math.floor((today.getTime() - target.getTime()) / 86400000);
  const time = d.toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" });
  if (diffDays === 0) return `今天 ${time}`;
  if (diffDays === 1) return `昨天 ${time}`;
  if (diffDays < 7) {
    const weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"];
    return `${weekdays[d.getDay()]} ${time}`;
  }
  return d.toLocaleDateString("zh-CN", { month: "numeric", day: "numeric" }) + " " + time;
}

function getDateGroup(dateStr: string | null): string {
  if (!dateStr) return "更早";
  const d = new Date(dateStr);
  if (isNaN(d.getTime())) return "更早";
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const target = new Date(d.getFullYear(), d.getMonth(), d.getDate());
  const diffDays = Math.floor((today.getTime() - target.getTime()) / 86400000);
  if (diffDays === 0) return "今天";
  if (diffDays === 1) return "昨天";
  if (diffDays < 7) return "近 7 天";
  return "更早";
}

interface OnlineHistoryItem {
  id: string;
  title: string;
  author: string;
  type: string;
  coverUrl: string;
  coverAspectRatio: number;
  pageCount: number;
  lastReadPage: number;
  lastReadAt: string | null;
  totalReadTime: number;
  readingStatus: string;
  sourceName: string;
  inLibrary: boolean;
}

function toHistoryComic(item: OnlineHistoryItem): HistoryComic {
  return {
    id: item.id,
    title: item.title || "未命名作品",
    filename: item.title || "",
    pageCount: item.pageCount || 0,
    fileSize: 0,
    lastReadPage: item.lastReadPage || 0,
    lastReadAt: item.lastReadAt,
    totalReadTime: item.totalReadTime || 0,
    coverUrl: item.coverUrl || "",
    coverAspectRatio: item.coverAspectRatio || 0,
    readingStatus: item.readingStatus || undefined,
    type: item.type === "comic" ? "comic" : "novel",
    author: item.author || "",
    isOnline: true,
    sourceName: item.sourceName || "",
  };
}

export default function HistoryPanel() {
  const [localComics, setLocalComics] = useState<HistoryComic[]>([]);
  const [onlineComics, setOnlineComics] = useState<HistoryComic[]>([]);
  const [loading, setLoading] = useState(true);
  const [activeFilter, setActiveFilter] = useState<FilterKey>("all");
  const [activeSort, setActiveSort] = useState<SortKey>("recent");
  const [deletingIds, setDeletingIds] = useState<string[]>([]);

  useEffect(() => {
    let cancelled = false;

    const loadLocal = fetch(
      apiPath("/api/comics?sortBy=lastReadAt&sortOrder=desc&pageSize=200&page=1"),
      { credentials: "include" }
    )
      .then((res) => (res.ok ? res.json() : null))
      .then((data) => {
        if (!data || cancelled) return;
        const all: HistoryComic[] = data.comics || [];
        setLocalComics(all.filter((c) => !!c.lastReadAt));
      })
      .catch(() => {});

    const loadOnline = fetch(apiPath("/api/reading/online-history?limit=200"), { credentials: "include" })
      .then((res) => (res.ok ? res.json() : null))
      .then((data) => {
        if (!data || cancelled) return;
        const items: OnlineHistoryItem[] = Array.isArray(data.items) ? data.items : [];
        setOnlineComics(items.filter((item) => !!item.lastReadAt).map(toHistoryComic));
      })
      .catch(() => {});

    Promise.all([loadLocal, loadOnline]).finally(() => {
      if (!cancelled) setLoading(false);
    });

    return () => {
      cancelled = true;
    };
  }, []);

  const handleDelete = async (comic: HistoryComic): Promise<boolean> => {
    setDeletingIds((prev) => (prev.includes(comic.id) ? prev : [...prev, comic.id]));
    try {
      const res = await fetch(apiPath(`/api/reading/history?id=${encodeURIComponent(comic.id)}`), {
        method: "DELETE",
        credentials: "include",
      });
      if (!res.ok) return false;
      const titleKey = (comic.title || comic.filename || "").trim().toLowerCase();
      if (comic.isOnline) {
        // 后端按「标题 + 类型」清理换源副本，前端同步移除同一本书的所有卡片。
        setOnlineComics((prev) =>
          prev.filter(
            (c) =>
              !(
                (c.title || c.filename || "").trim().toLowerCase() === titleKey &&
                c.type === comic.type
              )
          )
        );
      } else {
        setLocalComics((prev) => prev.filter((c) => c.id !== comic.id));
      }
      return true;
    } catch {
      return false;
    } finally {
      setDeletingIds((prev) => prev.filter((id) => id !== comic.id));
    }
  };

  // 本地书与在线书统一排序：阅读历史就是「最近读过的作品」。
  const comics = useMemo(() => {
    const merged = [...localComics, ...onlineComics];
    merged.sort((a, b) => new Date(b.lastReadAt || 0).getTime() - new Date(a.lastReadAt || 0).getTime());
    return merged;
  }, [localComics, onlineComics]);

  const filtered = useMemo(() => {
    let items = [...comics];
    if (activeFilter === "comic") items = items.filter((c) => c.type !== "novel");
    else if (activeFilter === "novel") items = items.filter((c) => c.type === "novel");
    else if (activeFilter === "reading") items = items.filter((c) => !isStoredReadingFinished(c.lastReadPage, c.pageCount, c.lastReadAt, c.readingStatus));
    else if (activeFilter === "finished") items = items.filter((c) => isStoredReadingFinished(c.lastReadPage, c.pageCount, c.lastReadAt, c.readingStatus));

    if (activeSort === "recent") {
      items.sort((a, b) => new Date(b.lastReadAt || 0).getTime() - new Date(a.lastReadAt || 0).getTime());
    } else if (activeSort === "duration") {
      items.sort((a, b) => (b.totalReadTime || 0) - (a.totalReadTime || 0));
    } else if (activeSort === "progress") {
      items.sort((a, b) => calculateStoredReadingProgress(b.lastReadPage, b.pageCount, b.lastReadAt, b.readingStatus) - calculateStoredReadingProgress(a.lastReadPage, a.pageCount, a.lastReadAt, a.readingStatus));
    }
    return items;
  }, [comics, activeFilter, activeSort]);

  const grouped = useMemo<ComicGroup[]>(() => {
    if (activeSort !== "recent") {
      return [{ label: "全部", key: "all", items: filtered }];
    }
    const map = new Map<string, HistoryComic[]>();
    for (const c of filtered) {
      const g = getDateGroup(c.lastReadAt);
      if (!map.has(g)) map.set(g, []);
      map.get(g)!.push(c);
    }
    return GROUP_ORDER.filter((g) => map.has(g)).map((g) => ({ label: g, key: g, items: map.get(g)! }));
  }, [filtered, activeSort]);

  if (loading) {
    return (
      <div className="space-y-4">
        {[1, 2, 3].map((i) => (
          <div key={i} className="h-28 animate-pulse rounded-lg bg-card/60" />
        ))}
      </div>
    );
  }

  if (comics.length === 0) {
    return <EmptyState />;
  }

  return (
    <>
      {/* Filters & Sort */}
      <div className="flex flex-wrap items-center gap-2 mb-5">
        <Filter className="h-4 w-4 text-muted" />
        {FILTERS.map((f) => (
          <button
            key={f.key}
            onClick={() => setActiveFilter(f.key)}
            className={`rounded-full px-3 py-1.5 text-xs font-medium transition-all ${
              activeFilter === f.key
                ? "bg-accent text-white"
                : "bg-card border border-border/40 text-muted hover:text-foreground hover:border-border"
            }`}
          >
            {f.label}
          </button>
        ))}
        <div className="mx-2 h-5 w-px bg-border/40" />
        <SortAsc className="h-4 w-4 text-muted" />
        {SORTS.map((s) => (
          <button
            key={s.key}
            onClick={() => setActiveSort(s.key)}
            className={`rounded-full px-3 py-1.5 text-xs font-medium transition-all ${
              activeSort === s.key
                ? "bg-accent text-white"
                : "bg-card border border-border/40 text-muted hover:text-foreground hover:border-border"
            }`}
          >
            {s.label}
          </button>
        ))}
      </div>

      <div className="space-y-6">
        {grouped.map((group) => (
          <div key={group.key}>
            {group.label !== "全部" && (
              <h2 className="flex items-center gap-2 text-sm font-semibold text-muted mb-3">
                <CalendarDays className="h-4 w-4" />
                {group.label}
                <span className="text-xs font-normal text-muted/60">({group.items.length})</span>
              </h2>
            )}
            <div className="space-y-2">
              {group.items.map((comic) => (
                <HistoryCard
                  key={comic.id}
                  comic={comic}
                  deleting={deletingIds.includes(comic.id)}
                  onDelete={handleDelete}
                />
              ))}
            </div>
          </div>
        ))}
      </div>
    </>
  );
}

/** 历史条目导流：在线书进在线详情页，本地书进书籍详情页。 */
function detailHref(comic: HistoryComic): string {
  return comic.isOnline ? `/online/${comic.id}` : `/comic/${comic.id}`;
}

function HistoryCard({
  comic,
  deleting,
  onDelete,
}: {
  comic: HistoryComic;
  deleting: boolean;
  onDelete: (comic: HistoryComic) => Promise<boolean>;
}) {
  const [confirming, setConfirming] = useState(false);
  const [removeFailed, setRemoveFailed] = useState(false);
  const progress = calculateStoredReadingProgress(comic.lastReadPage, comic.pageCount, comic.lastReadAt, comic.readingStatus);
  const finished = isStoredReadingFinished(comic.lastReadPage, comic.pageCount, comic.lastReadAt, comic.readingStatus);
  const hasStarted = !!comic.lastReadAt || comic.lastReadPage > 0;

  let statusText: string;
  let statusColor: string;
  if (finished) {
    statusText = "已完成";
    statusColor = "text-amber-400 bg-amber-500/10";
  } else if (hasStarted && progress > 0) {
    statusText = `${progress}%`;
    statusColor = "text-blue-400 bg-blue-500/10";
  } else if (hasStarted) {
    statusText = "<1%";
    statusColor = "text-blue-400 bg-blue-500/10";
  } else {
    statusText = "未读";
    statusColor = "text-muted bg-muted/10";
  }

  const progressBarWidth = hasStarted && progress === 0 ? 2 : progress;
  const unit = comic.type === "novel" ? "章" : "页";

  // 确认态 6 秒后自动收起，避免误触后一直停在危险状态。
  useEffect(() => {
    if (!confirming) return;
    const timer = setTimeout(() => setConfirming(false), 6000);
    return () => clearTimeout(timer);
  }, [confirming]);

  return (
    <div className="group flex gap-3 rounded-lg border border-border/50 bg-card p-3 transition-colors hover:border-border hover:bg-card-hover sm:gap-4 sm:p-4">
      <Link
        href={detailHref(comic)}
        className="relative h-20 w-14 flex-shrink-0 overflow-hidden rounded-lg bg-muted/10 sm:h-24 sm:w-[68px]"
      >
        {comic.coverUrl ? (
          <Image
            src={comic.coverUrl}
            alt={comic.title}
            fill
            unoptimized
            className="object-contain"
            sizes="68px"
          />
        ) : (
          <div className="flex h-full w-full items-center justify-center text-muted/40">
            <BookOpen className="h-6 w-6" />
          </div>
        )}
      </Link>

      <div className="flex min-w-0 flex-1 flex-col justify-between">
        <div>
          <div className="flex items-center gap-2 flex-wrap">
            <Link href={detailHref(comic)} className="text-sm font-semibold text-foreground hover:text-accent transition-colors truncate">
              {comic.title || comic.filename}
            </Link>
            <span className={`shrink-0 rounded-full px-2 py-0.5 text-[10px] font-medium ${statusColor}`}>
              {statusText}
            </span>
            {comic.isOnline && (
              <span className="shrink-0 rounded-full bg-accent/10 px-2 py-0.5 text-[10px] font-medium text-accent inline-flex items-center gap-1">
                <Globe2 className="h-2.5 w-2.5" />
                {comic.sourceName ? `在线 · ${comic.sourceName}` : "在线书库"}
              </span>
            )}
          </div>

          <div className="mt-1 flex items-center gap-3 text-xs text-muted">
            {comic.author && <span className="truncate">{comic.author}</span>}
            {comic.lastReadAt && (
              <span className="flex items-center gap-1 shrink-0">
                <Clock className="h-3 w-3" />
                {formatReadTime(comic.lastReadAt)}
              </span>
            )}
          </div>
        </div>

        <div className="flex items-center gap-3 mt-2">
          {comic.pageCount > 0 && (
            <div className="flex items-center gap-2 flex-1 min-w-0">
              <div className="h-1.5 flex-1 rounded-full bg-muted/20 overflow-hidden">
                <div
                  className={`h-full rounded-full transition-all ${finished ? "bg-amber-400" : "bg-accent"}`}
                  style={{ width: `${progressBarWidth}%` }}
                />
              </div>
              <span className="text-[10px] text-muted shrink-0">
                {getReadingPageNumber(comic.lastReadPage, comic.pageCount)}/{comic.pageCount} {unit}
              </span>
            </div>
          )}

          {comic.totalReadTime > 0 && (
            <span className="text-[10px] text-muted flex items-center gap-1 shrink-0">
              <Timer className="h-3 w-3" />
              {formatDuration(comic.totalReadTime)}
            </span>
          )}

          <div className="flex items-center gap-1.5 ml-auto shrink-0 flex-wrap justify-end">
            {removeFailed && !confirming && (
              <span className="text-[11px] text-red-400">移除失败，请重试</span>
            )}
            {confirming ? (
              <>
                <span className="text-[11px] text-muted">删除记录？</span>
                <button
                  onClick={async () => {
                    const ok = await onDelete(comic);
                    if (!ok) {
                      setConfirming(false);
                      setRemoveFailed(true);
                    }
                  }}
                  disabled={deleting}
                  className="rounded-lg bg-red-500/15 px-2.5 py-1.5 text-[11px] font-medium text-red-400 transition-all hover:bg-red-500/25 disabled:opacity-50"
                >
                  {deleting ? "删除中" : "删除"}
                </button>
                <button
                  onClick={() => setConfirming(false)}
                  className="rounded-lg border border-border/30 px-2.5 py-1.5 text-[11px] font-medium text-muted transition-all hover:text-foreground hover:border-border/60"
                >
                  取消
                </button>
              </>
            ) : (
              <>
                <Link
                  href={detailHref(comic)}
                  className="rounded-lg px-2.5 py-1.5 text-[11px] font-medium text-muted border border-border/30 hover:text-foreground hover:border-border/60 transition-all"
                >
                  详情
                </Link>
                {!finished && comic.pageCount > 0 && (
                  <Link
                    href={comic.type === "novel" ? `/novel/${comic.id}` : `/reader/${comic.id}`}
                    className="rounded-lg px-2.5 py-1.5 text-[11px] font-medium bg-accent/10 text-accent hover:bg-accent/20 transition-all"
                  >
                    继续阅读
                  </Link>
                )}
                <button
                  onClick={() => {
                    setRemoveFailed(false);
                    setConfirming(true);
                  }}
                  title="删除这条阅读记录（含阅读进度与累计时长）"
                  aria-label="删除这条阅读记录"
                  className="rounded-lg p-1.5 text-muted/70 transition-colors hover:bg-red-500/10 hover:text-red-400"
                >
                  <Trash2 className="h-3.5 w-3.5" />
                </button>
              </>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}

function EmptyState() {
  return (
    <div className="flex flex-col items-center justify-center py-20 text-center">
      <div className="mb-4 flex h-16 w-16 items-center justify-center rounded-lg bg-muted/10">
        <BookOpen className="h-8 w-8 text-muted/40" />
      </div>
      <h3 className="text-base font-semibold text-foreground mb-2">还没有阅读历史</h3>
      <p className="text-sm text-muted mb-6 max-w-xs">
        开始阅读一本作品后，它会出现在这里 —— 本地书籍和在线书库的书都会记录。
      </p>
      <div className="flex flex-wrap items-center justify-center gap-2">
        <Link
          href="/books"
          className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent/10 px-5 py-2.5 text-sm font-medium text-accent transition-colors hover:bg-accent/20"
        >
          <BookMarked className="h-4 w-4" />
          去书库看看
        </Link>
        <Link
          href="/sources"
          className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-border/50 px-5 py-2.5 text-sm font-medium text-muted transition-colors hover:text-foreground hover:border-border"
        >
          <Sparkles className="h-4 w-4" />
          浏览在线书库
        </Link>
      </div>
    </div>
  );
}
