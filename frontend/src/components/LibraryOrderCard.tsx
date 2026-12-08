"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  ArrowDown,
  ArrowUp,
  Book,
  BookOpen,
  Check,
  ChevronDown,
  GripVertical,
  Layers,
  Library as LibraryIcon,
  Loader2,
  ListOrdered,
} from "lucide-react";
import { reorderLibraries, type Library } from "@/api/libraries";

const typeIcons: Record<string, typeof LibraryIcon> = {
  comic: Book,
  novel: BookOpen,
  mixed: Layers,
};

const typeLabels: Record<string, string> = {
  comic: "漫画",
  novel: "小说",
  mixed: "混合",
};

interface LibraryOrderCardProps {
  libraries: Library[];
  /** 保存成功后回传服务端返回的完整顺序，父组件可直接替换列表。 */
  onReordered?: (libraries: Library[]) => void;
  onError?: (message: string) => void;
  onSaved?: (message: string) => void;
}

/**
 * 书库显示顺序编辑器。
 *
 * 顺序存在 `Library.sortOrder`，后端查询统一按 `sortOrder, name` 排序，
 * 因此这里的调整会同时影响书库页顶部标签、上传选择器与权限列表。
 * 桌面端可拖动行，触屏/键盘用上下箭头；每次变动立即保存，失败回滚。
 */
export function LibraryOrderCard({
  libraries,
  onReordered,
  onError,
  onSaved,
}: LibraryOrderCardProps) {
  const [items, setItems] = useState<Library[]>(libraries);
  const [expanded, setExpanded] = useState(false);
  const [saving, setSaving] = useState(false);
  const [savedAt, setSavedAt] = useState(0);
  const [dragIndex, setDragIndex] = useState<number | null>(null);
  const [overIndex, setOverIndex] = useState<number | null>(null);
  const itemsRef = useRef<Library[]>(libraries);
  const requestSeq = useRef(0);

  useEffect(() => {
    itemsRef.current = items;
  }, [items]);

  // 外部列表变化（新建 / 删除 / 刷新）时同步，但保存过程中不要被旧数据覆盖。
  useEffect(() => {
    if (saving) return;
    setItems(libraries);
  }, [libraries, saving]);

  const persist = useCallback(
    async (next: Library[]) => {
      const previous = itemsRef.current;
      setItems(next);
      setSaving(true);
      const seq = ++requestSeq.current;
      try {
        const updated = await reorderLibraries(next.map((item) => item.id));
        if (seq !== requestSeq.current) return;
        if (updated.length > 0) {
          setItems(updated);
          onReordered?.(updated);
        } else {
          onReordered?.(next);
        }
        setSavedAt(Date.now());
        onSaved?.("书库顺序已更新");
      } catch (err) {
        if (seq !== requestSeq.current) return;
        setItems(previous);
        onError?.(err instanceof Error ? err.message : "保存书库顺序失败");
      } finally {
        if (seq === requestSeq.current) setSaving(false);
      }
    },
    [onError, onReordered, onSaved]
  );

  const move = useCallback(
    (from: number, to: number) => {
      const current = itemsRef.current;
      if (from === to || from < 0 || to < 0 || from >= current.length || to >= current.length) return;
      const next = [...current];
      const [moved] = next.splice(from, 1);
      next.splice(to, 0, moved);
      void persist(next);
    },
    [persist]
  );

  const resetDrag = () => {
    setDragIndex(null);
    setOverIndex(null);
  };

  if (libraries.length < 2) return null;

  return (
    <div className="rounded-[20px] border border-border/70 bg-card/70">
      <button
        type="button"
        onClick={() => setExpanded((prev) => !prev)}
        aria-expanded={expanded}
        className="flex w-full items-center justify-between gap-3 px-5 py-4 text-left"
      >
        <span className="flex min-w-0 items-center gap-2.5">
          <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
            <ListOrdered className="h-4 w-4" />
          </span>
          <span className="min-w-0">
            <span className="block text-sm font-semibold text-foreground">显示顺序</span>
            <span className="mt-0.5 block truncate text-xs text-muted">
              拖动或用箭头调整，顺序同步到书库页标签、上传选择器与权限列表
            </span>
          </span>
        </span>
        <span className="flex shrink-0 items-center gap-2 text-xs text-muted">
          {saving ? (
            <span className="flex items-center gap-1">
              <Loader2 className="h-3.5 w-3.5 animate-spin" /> 保存中
            </span>
          ) : savedAt > 0 ? (
            <span className="flex items-center gap-1 text-emerald-600 dark:text-emerald-400">
              <Check className="h-3.5 w-3.5" /> 已保存
            </span>
          ) : null}
          <ChevronDown className={`h-4 w-4 transition-transform ${expanded ? "" : "-rotate-90"}`} />
        </span>
      </button>

      {expanded && (
        <div className="max-h-[320px] overflow-y-auto border-t border-border/60 px-3 py-2">
          <ol className="space-y-1">
            {items.map((item, index) => {
              const Icon = typeIcons[item.type] ?? LibraryIcon;
              const isDragging = dragIndex === index;
              const isOver = overIndex === index && dragIndex !== null && dragIndex !== index;
              return (
                <li
                  key={item.id}
                  draggable
                  onDragStart={(event) => {
                    setDragIndex(index);
                    event.dataTransfer.effectAllowed = "move";
                    event.dataTransfer.setData("text/plain", String(index));
                  }}
                  onDragOver={(event) => {
                    if (dragIndex === null) return;
                    event.preventDefault();
                    event.dataTransfer.dropEffect = "move";
                    if (overIndex !== index) setOverIndex(index);
                  }}
                  onDrop={(event) => {
                    event.preventDefault();
                    const raw = dragIndex ?? Number(event.dataTransfer.getData("text/plain"));
                    resetDrag();
                    if (Number.isFinite(raw)) move(raw, index);
                  }}
                  onDragEnd={resetDrag}
                  className={`group flex items-center gap-2 rounded-xl border px-2 py-1.5 transition-colors ${
                    isDragging
                      ? "border-accent/40 bg-accent/5 opacity-60"
                      : isOver
                        ? "border-accent/50 bg-accent/5"
                        : "border-transparent hover:border-border/70 hover:bg-card-hover"
                  } ${item.enabled ? "" : "opacity-70"}`}
                >
                  <span
                    className="flex h-7 w-5 shrink-0 cursor-grab items-center justify-center text-muted/60 group-hover:text-muted active:cursor-grabbing"
                    title="拖动调整顺序"
                    aria-hidden
                  >
                    <GripVertical className="h-4 w-4" />
                  </span>
                  <span className="w-5 shrink-0 text-center text-xs tabular-nums text-muted/70">
                    {index + 1}
                  </span>
                  <Icon className="h-3.5 w-3.5 shrink-0 text-muted" />
                  <span className="min-w-0 flex-1 truncate text-sm text-foreground" title={item.name}>
                    {item.name}
                  </span>
                  <span className="shrink-0 rounded-md bg-card px-1.5 py-0.5 text-[11px] text-muted ring-1 ring-border/60">
                    {typeLabels[item.type] ?? item.type}
                  </span>
                  {!item.enabled && (
                    <span className="shrink-0 rounded-md bg-amber-500/10 px-1.5 py-0.5 text-[11px] text-amber-600 dark:text-amber-400">
                      已禁用
                    </span>
                  )}
                  <span className="flex shrink-0 items-center gap-0.5">
                    <button
                      type="button"
                      aria-label={`上移 ${item.name}`}
                      title="上移"
                      disabled={index === 0 || saving}
                      onClick={() => move(index, index - 1)}
                      className="flex h-7 w-7 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card hover:text-foreground disabled:opacity-30 disabled:hover:bg-transparent"
                    >
                      <ArrowUp className="h-3.5 w-3.5" />
                    </button>
                    <button
                      type="button"
                      aria-label={`下移 ${item.name}`}
                      title="下移"
                      disabled={index === items.length - 1 || saving}
                      onClick={() => move(index, index + 1)}
                      className="flex h-7 w-7 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card hover:text-foreground disabled:opacity-30 disabled:hover:bg-transparent"
                    >
                      <ArrowDown className="h-3.5 w-3.5" />
                    </button>
                  </span>
                </li>
              );
            })}
          </ol>
        </div>
      )}
    </div>
  );
}
