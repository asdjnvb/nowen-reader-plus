"use client";

import { useState } from "react";
import { BookOpen, ChevronDown, ChevronUp, Loader2 } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import { resetAltCatalog } from "@/api/sources";
import { onlineComicId } from "@/lib/online-id";
import { clearAlternativesChapters } from "@/lib/source-alternatives-cache";
import type { SourceHit } from "@/api/sources";

interface SourceAlternativesListProps {
  hits: SourceHit[];
  /** 当前正在读的书源，不会出现在候选里（服务端已过滤，这里兜底）。 */
  currentInstanceId?: string;
  variant?: "light" | "dark";
  /** 折叠时显示几条，其余收在「显示更多」后面。 */
  initialVisible?: number;
  /** 最新章节还在回填时为 true，显示一个小转圈。 */
  chaptersLoading?: boolean;
  readLabel?: string;
  onRead: (hit: SourceHit) => void;
  onDetail?: (hit: SourceHit) => void;
}

/** 书源图片走服务端代理，避免站点防盗链直接挡住 <img>。 */
function coverSrc(hit: SourceHit): string {
  if (!hit.book.coverUrl) return "";
  return apiPath(
    `/api/sources/instances/${encodeURIComponent(hit.instanceId)}/image?url=${encodeURIComponent(hit.book.coverUrl)}`,
  );
}

function AltCover({ hit, dark }: { hit: SourceHit; dark: boolean }) {
  const [failed, setFailed] = useState(false);
  const src = coverSrc(hit);
  const shell = dark ? "bg-white/10" : "bg-muted/30";
  if (!src || failed) {
    return (
      <div className={`flex h-[58px] w-[42px] shrink-0 items-center justify-center rounded-md ${shell}`}>
        <BookOpen className={`h-4 w-4 ${dark ? "text-white/30" : "text-muted"}`} />
      </div>
    );
  }
  return (
    // eslint-disable-next-line @next/next/no-img-element
    <img
      src={src}
      alt={hit.book.title || ""}
      loading="lazy"
      onError={() => setFailed(true)}
      className={`h-[58px] w-[42px] shrink-0 rounded-md object-cover ${shell}`}
    />
  );
}

/**
 * 「切换书源」候选列表。详情页与阅读页共用同一份数据结构和缓存，所以两处的
 * 展示、排序、最新章节完全一致。
 */
export default function SourceAlternativesList({
  hits,
  currentInstanceId,
  variant = "light",
  initialVisible = 3,
  chaptersLoading = false,
  readLabel = "用该书源阅读",
  onRead,
  onDetail,
}: SourceAlternativesListProps) {
  const dark = variant === "dark";
  const [expanded, setExpanded] = useState(false);

  // 服务端已按延迟排序，这里再排一次：浏览器缓存里的旧快照可能还是老顺序。
  const visible = hits
    .filter((hit) => hit.instanceId !== currentInstanceId)
    .sort((a, b) => {
      const left = a.latencyMs && a.latencyMs > 0 ? a.latencyMs : Number.POSITIVE_INFINITY;
      const right = b.latencyMs && b.latencyMs > 0 ? b.latencyMs : Number.POSITIVE_INFINITY;
      return left - right;
    });
  if (visible.length === 0) return null;

  const shown = expanded ? visible : visible.slice(0, initialVisible);
  const hidden = visible.length - shown.length;

  const rowClass = dark
    ? "rounded-xl bg-white/5 px-3 py-2.5"
    : "bg-background px-3 py-2.5";
  const titleClass = dark ? "text-sm text-white/90" : "text-sm text-foreground";
  const metaClass = dark ? "text-[11px] text-white/45" : "text-[11px] text-muted";
  const chapterClass = dark ? "text-[11px] text-white/35" : "text-[11px] text-muted/80";
  const siteClass = dark
    ? "rounded bg-white/10 px-1.5 py-0.5 text-[10px] text-white/60"
    : "rounded bg-accent/10 px-1.5 py-0.5 text-[10px] text-accent";

  return (
    <div className="space-y-2">
      {shown.map((hit) => {
        const virtualId = onlineComicId(hit.instanceId, hit.book.id);
        return (
          <div key={virtualId || `${hit.instanceId}-${hit.book.id}`} className={`flex items-center gap-3 ${rowClass}`}>
            <AltCover hit={hit} dark={dark} />
            <div className="min-w-0 flex-1">
              <div className="flex min-w-0 items-center gap-1.5">
                <p className={`truncate ${titleClass}`}>{hit.book.title || "未命名"}</p>
                {hit.inLibrary && (
                  <span className={dark ? "shrink-0 text-[10px] text-accent" : "shrink-0 text-[10px] text-accent"}>
                    已在书库
                  </span>
                )}
              </div>
              <div className="mt-0.5 flex min-w-0 items-center gap-1.5">
                <span className={`truncate ${metaClass}`}>{hit.book.author || "未知作者"}</span>
                <span className={siteClass}>{hit.instanceName}</span>
                <span className={`shrink-0 ${metaClass}`}>
                  {hit.latencyMs && hit.latencyMs > 0 ? `${hit.latencyMs} ms` : "未测速"}
                </span>
              </div>
              <p className={`mt-0.5 truncate ${chapterClass}`}>
                {hit.latestChapter ? (
                  <>
                    最新章节：{hit.latestChapter}
                    {hit.chapterCount ? `（共 ${hit.chapterCount} 章）` : ""}
                  </>
                ) : chaptersLoading ? (
                  <span className="inline-flex items-center gap-1">
                    <Loader2 className="h-3 w-3 animate-spin" /> 读取最新章节…
                  </span>
                ) : (
                  "最新章节：—"
                )}
              </p>
            </div>
            <div className="flex shrink-0 flex-col items-end gap-1.5 sm:flex-row sm:items-center">
              <button
                type="button"
                onClick={() => {
                  // 换源等于换了一套目录：这本书存下来的「最新章节」摘要属于
                  // 刚离开的那个源，服务端和浏览器里的都清掉，下次重新读。
                  clearAlternativesChapters({ title: hit.book.title, author: hit.book.author });
                  void resetAltCatalog(hit.book.title, hit.book.author);
                  onRead(hit);
                }}
                className="rounded-lg bg-accent px-3 py-1.5 text-xs text-accent-foreground"
              >
                {readLabel}
              </button>
              {onDetail && (
                <button
                  type="button"
                  onClick={() => onDetail(hit)}
                  className={`rounded-lg border px-3 py-1.5 text-xs transition ${
                    dark
                      ? "border-white/15 text-white/60 hover:border-accent hover:text-accent"
                      : "border-border text-muted hover:border-accent hover:text-accent"
                  }`}
                >
                  查看详情
                </button>
              )}
            </div>
          </div>
        );
      })}

      {(hidden > 0 || expanded) && visible.length > initialVisible && (
        <button
          type="button"
          onClick={() => setExpanded((current) => !current)}
          className={`inline-flex w-full items-center justify-center gap-1 rounded-lg border border-dashed px-3 py-1.5 text-xs transition ${
            dark
              ? "border-white/15 text-white/50 hover:border-accent hover:text-accent"
              : "border-border text-muted hover:border-accent hover:text-accent"
          }`}
        >
          {expanded ? (
            <>
              <ChevronUp className="h-3.5 w-3.5" /> 收起
            </>
          ) : (
            <>
              <ChevronDown className="h-3.5 w-3.5" /> 显示更多（还有 {hidden} 个书源）
            </>
          )}
        </button>
      )}
    </div>
  );
}
