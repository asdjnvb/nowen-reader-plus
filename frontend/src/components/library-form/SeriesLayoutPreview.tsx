"use client";

import { AlertTriangle, Layers, Lock, RefreshCw } from "lucide-react";
import type { SeriesLayoutPreview, SeriesLayoutLockConflict } from "@/api/libraries";

export const SERIES_DEPTH_OPTIONS = [1, 2, 3, 4, 5, 6, 7, 8] as const;

export function getSeriesDepthOptionLabel(depth: number): string {
  if (depth === 1) return "1（默认：作品名 / 章节文件）";
  if (depth === 2) return "2（单层分类：分类目录 / 作品名 / 章节文件）";
  return `${depth}（${depth - 1} 层分类 / 作品名 / 章节文件）`;
}

export function getSeriesDepthExample(depth: number): { path: string; hint: string } {
  if (depth <= 1) {
    return {
      path: "<书库根目录> / 作品名 / 第01话.cbz",
      hint: "同作品目录下至少 2 个可读文件（或章节目录）聚合为一部作品；单个文件保持独立条目。",
    };
  }
  if (depth === 2) {
    return {
      path: "<书库根目录> / 分类目录（如：韩漫） / 作品名 / 第01话.cbz",
      hint: "第 1 层作为“目录分类”导航，第 2 层作为作品目录（即使只有 1 话也生成作品）；浅于第 2 层的文件保持独立可读。",
    };
  }
  const categories = Array.from({ length: depth - 1 }, (_, idx) => `分类${idx + 1}`).join(" / ");
  return {
    path: `<书库根目录> / ${categories} / 作品名 / 第01话.cbz`,
    hint: `前 ${depth - 1} 层作为“目录分类”逐层导航，第 ${depth} 层作为作品目录（支持单章节作品）；路径层数不足的文件保持独立可读。`,
  };
}

function PreviewGhostButton({
  children,
  onClick,
}: {
  children: React.ReactNode;
  onClick: () => void;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      className="inline-flex items-center gap-2 rounded-lg px-2.5 py-1.5 text-xs text-muted transition-colors hover:bg-card-hover hover:text-foreground"
    >
      {children}
    </button>
  );
}

export function SeriesLayoutPreviewCard({
  preview,
  loading,
  error,
  overrideLockConflicts,
  onRetry,
}: {
  preview: SeriesLayoutPreview | null;
  loading: boolean;
  error: string;
  overrideLockConflicts?: SeriesLayoutLockConflict[];
  onRetry: () => void;
}) {
  if (loading) {
    return (
      <div className="flex items-center gap-2 rounded-2xl border border-border/70 bg-background/60 p-4 text-sm text-muted">
        <RefreshCw className="h-4 w-4 animate-spin text-accent" />
        正在计算作品目录深度变更预览...
      </div>
    );
  }
  if (error) {
    return (
      <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-rose-500/25 bg-rose-500/10 p-4 text-sm text-rose-600 dark:text-rose-400">
        <div className="flex items-center gap-2">
          <AlertTriangle className="h-4 w-4 shrink-0" />
          <span>预览加载失败：{error}</span>
        </div>
        <PreviewGhostButton onClick={onRetry}>
          <RefreshCw className="h-3.5 w-3.5" /> 重试预览
        </PreviewGhostButton>
      </div>
    );
  }
  if (!preview) return null;

  const lockConflicts =
    overrideLockConflicts && overrideLockConflicts.length > 0
      ? overrideLockConflicts
      : preview.lockConflicts || [];

  return (
    <div className="space-y-3 rounded-2xl border border-accent/25 bg-accent/5 p-4 text-xs">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2 text-sm font-semibold text-foreground">
          <Layers className="h-4 w-4 text-accent" />
          深度变更预览（{preview.currentSeriesDepth} → {preview.targetSeriesDepth}）
        </div>
        <span className="text-[11px] text-muted">
          扫描文件 {preview.totalComicFiles} · 保存时自动创建可恢复快照
        </span>
      </div>

      <div className="grid grid-cols-2 gap-2.5 sm:grid-cols-4">
        <div className="rounded-xl border border-border/50 bg-card/80 p-2.5">
          <div className="text-muted">聚合作品数</div>
          <div className="mt-0.5 text-sm font-semibold text-foreground">
            {preview.oldSeriesCount} → {preview.newSeriesCount}
          </div>
          <div className="text-[11px] text-muted">
            书架总项 {preview.oldShelfCount} → {preview.newShelfCount}
          </div>
        </div>
        <div className="rounded-xl border border-border/50 bg-card/80 p-2.5">
          <div className="text-muted">单章节作品 / 浅层文件</div>
          <div className="mt-0.5 text-sm font-semibold text-foreground">
            {preview.singleChapterSeriesCount} / {preview.shallowStandaloneCount}
          </div>
          <div className="text-[11px] text-muted">浅层文件保持独立可读</div>
        </div>
        <div className="rounded-xl border border-border/50 bg-card/80 p-2.5">
          <div className="text-muted">身份保留 / 历史恢复</div>
          <div className="mt-0.5 text-sm font-semibold text-foreground">
            {preview.matchedSeriesCount} / {preview.restoredFromHistoryCount}
          </div>
          <div className="text-[11px] text-muted">新建作品 {preview.createdSeriesCount}</div>
        </div>
        <div className="rounded-xl border border-border/50 bg-card/80 p-2.5">
          <div className="text-muted">归档旧系列</div>
          <div className="mt-0.5 text-sm font-semibold text-foreground">
            {preview.archivedSeriesCount}
          </div>
          <div className="text-[11px] text-muted">
            含人工信息 {preview.archivedWithMetadataCount} 项
          </div>
        </div>
      </div>

      {preview.warnings && preview.warnings.length > 0 && (
        <div className="rounded-xl border border-amber-500/25 bg-amber-500/10 px-3 py-2 text-amber-700 dark:text-amber-300">
          {preview.warnings.map((warning, idx) => (
            <div key={idx} className="flex items-start gap-1.5">
              <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
              <span>{warning}</span>
            </div>
          ))}
        </div>
      )}

      {lockConflicts.length > 0 && (
        <div className="space-y-1.5 rounded-xl border border-rose-500/30 bg-rose-500/10 px-3 py-2.5 text-rose-600 dark:text-rose-400">
          <div className="flex items-center gap-1.5 font-semibold">
            <Lock className="h-3.5 w-3.5 shrink-0" />
            存在 {lockConflicts.length} 个人工结构锁冲突，需先解锁对应作品/分季后再调整深度：
          </div>
          <ul className="space-y-1 pl-5 list-disc">
            {lockConflicts.slice(0, 6).map((conflict, idx) => (
              <li key={`${conflict.seriesId}-${conflict.sectionId || idx}`}>
                <span className="font-medium">{conflict.title}</span>
                {conflict.rootRelativePath ? `（${conflict.rootRelativePath}）` : ""}：{conflict.reason}
              </li>
            ))}
          </ul>
        </div>
      )}

      {(preview.samples.works.length > 0 ||
        preview.samples.archivedSeries.length > 0 ||
        preview.samples.shallowItems.length > 0) && (
        <div className="grid grid-cols-1 gap-2.5 md:grid-cols-3">
          {preview.samples.works.length > 0 && (
            <div className="rounded-xl border border-border/50 bg-card/70 p-2.5">
              <div className="font-medium text-foreground">新作品示例</div>
              <ul className="mt-1 space-y-1 text-muted">
                {preview.samples.works.slice(0, 4).map((w) => (
                  <li key={w.rootRelativePath} className="truncate" title={`${w.title} (${w.rootRelativePath})`}>
                    <span className="text-foreground">{w.title}</span> · {w.itemCount} 项
                    {w.sectionCount > 0 ? ` / ${w.sectionCount} 季` : ""}
                    <span className="ml-1 opacity-75">({w.rootRelativePath})</span>
                  </li>
                ))}
              </ul>
            </div>
          )}
          {preview.samples.archivedSeries.length > 0 && (
            <div className="rounded-xl border border-border/50 bg-card/70 p-2.5">
              <div className="font-medium text-foreground">将归档的旧系列示例</div>
              <ul className="mt-1 space-y-1 text-muted">
                {preview.samples.archivedSeries.slice(0, 4).map((s) => (
                  <li key={s.id} className="truncate" title={`${s.title} (${s.rootRelativePath})`}>
                    <span className="text-foreground">{s.title}</span> · {s.itemCount} 项
                    {s.hasManualMetadata ? " · 含元数据" : ""}
                  </li>
                ))}
              </ul>
            </div>
          )}
          {preview.samples.shallowItems.length > 0 && (
            <div className="rounded-xl border border-border/50 bg-card/70 p-2.5">
              <div className="font-medium text-foreground">保持独立的浅层条目示例</div>
              <ul className="mt-1 space-y-1 text-muted">
                {preview.samples.shallowItems.slice(0, 4).map((item) => (
                  <li key={item.comicId} className="truncate" title={item.relativePath}>
                    {item.relativePath}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
