"use client";

import { ChevronRight, Folder } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import type { LibraryDirectoryNode } from "@/api/libraries";

export type DirectoryCategoryViewMode = "card" | "list";

interface DirectoryCategoryGridProps {
  nodes: LibraryDirectoryNode[];
  viewMode?: DirectoryCategoryViewMode;
  /** preview：书架页首页预览，8 个一行/两行；full：弹窗完整网格 */
  variant?: "full" | "preview";
  /** 卡片视图每行封面数量；不传时使用默认响应式列数 */
  columns?: number;
  onOpen: (node: LibraryDirectoryNode) => void;
}

const CARD_GRID_CLASS: Record<"full" | "preview", string> = {
  full: "grid grid-cols-2 gap-x-3 gap-y-4 min-[480px]:grid-cols-3 md:grid-cols-4 lg:grid-cols-6 xl:grid-cols-7 2xl:grid-cols-8",
  preview: "grid grid-cols-2 gap-x-3 gap-y-4 sm:grid-cols-4 xl:grid-cols-8",
};

/** 目录分类（子目录）展示：大封面卡片 / 紧凑列表两种视图，书架页与 /directory 页面共用 */
export default function DirectoryCategoryGrid({
  nodes,
  viewMode = "card",
  variant = "full",
  columns,
  onOpen,
}: DirectoryCategoryGridProps) {
  if (viewMode === "list") {
    return (
      <div className="grid grid-cols-1 gap-1.5 md:grid-cols-2">
        {nodes.map((node) => (
          <button
            key={node.path}
            type="button"
            onClick={() => onOpen(node)}
            className="group flex min-w-0 items-center gap-3 rounded-xl border border-border/40 bg-card/60 px-2.5 py-2 text-left transition-all hover:border-accent/40 hover:bg-card"
          >
            <div className="relative flex h-14 w-10 shrink-0 items-center justify-center overflow-hidden rounded-lg bg-muted/20">
              {node.coverUrl ? (
                <img
                  src={apiPath(node.coverUrl)}
                  alt={node.name}
                  loading="lazy"
                  className="h-full w-full object-cover transition-transform duration-200 group-hover:scale-105"
                />
              ) : (
                <Folder className="h-4 w-4 text-accent/80" />
              )}
            </div>
            <div className="min-w-0 flex-1">
              <div className="truncate text-[13px] font-medium text-foreground group-hover:text-accent" title={node.name}>
                {node.name}
              </div>
              <div className="mt-0.5 flex items-center gap-1 text-[11px] text-muted">
                <span>{node.workCount} 部作品</span>
                {node.hasChildren && <span className="text-muted/80">· 含子目录</span>}
              </div>
            </div>
            <ChevronRight className="h-4 w-4 shrink-0 text-muted/60 transition-colors group-hover:text-accent" />
          </button>
        ))}
      </div>
    );
  }

  const customColumns =
    typeof columns === "number" && Number.isFinite(columns) && columns > 0
      ? Math.max(1, Math.round(columns))
      : null;

  return (
    <div
      className={customColumns ? "grid gap-x-3 gap-y-4" : CARD_GRID_CLASS[variant]}
      style={
        customColumns
          ? { gridTemplateColumns: `repeat(${customColumns}, minmax(0, 1fr))` }
          : undefined
      }
    >
      {nodes.map((node) => (
        <button
          key={node.path}
          type="button"
          onClick={() => onOpen(node)}
          className="group flex min-w-0 flex-col text-left"
        >
          <div className="relative aspect-[3/4] w-full overflow-hidden rounded-xl border border-border/40 bg-muted/20 transition-colors group-hover:border-accent/50">
            {node.coverUrl ? (
              <img
                src={apiPath(node.coverUrl)}
                alt={node.name}
                loading="lazy"
                className="h-full w-full object-cover transition-transform duration-200 group-hover:scale-[1.04]"
              />
            ) : (
              <div className="flex h-full w-full items-center justify-center">
                <Folder className="h-7 w-7 text-accent/70" />
              </div>
            )}
            {node.hasChildren && (
              <span className="absolute bottom-1.5 right-1.5 inline-flex items-center rounded-md bg-black/60 p-1 text-white">
                <ChevronRight className="h-3 w-3" />
              </span>
            )}
          </div>
          <div
            className="mt-2 line-clamp-2 break-words text-xs font-medium leading-[1.4] text-foreground transition-colors group-hover:text-accent sm:text-[13px]"
            title={node.name}
          >
            {node.name}
          </div>
          <div className="mt-0.5 text-[11px] text-muted">
            {node.workCount} 部作品
          </div>
        </button>
      ))}
    </div>
  );
}
