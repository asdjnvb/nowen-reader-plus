"use client";

import { useEffect, useMemo, useState } from "react";
import { Check, Loader2, Search, X } from "lucide-react";
import ModalDialog from "@/components/ModalDialog";

export interface PublisherOption {
  name: string;
  count: number;
}

interface PublisherPickerDialogProps {
  open: boolean;
  onClose: () => void;
  options: PublisherOption[];
  selected?: string;
  loading?: boolean;
  onPick: (name: string) => void;
}

const MAX_SHOWN = 80;

/**
 * 已有原作选择器（单选）：顶部搜索 + 按引用数排序并截断，点一项直接填回输入框。
 * 只负责把选中的名字交回调用方；保存仍走原有元数据编辑逻辑，手输新建不受影响。
 */
export default function PublisherPickerDialog({
  open,
  onClose,
  options,
  selected = "",
  loading = false,
  onPick,
}: PublisherPickerDialogProps) {
  const [query, setQuery] = useState("");

  useEffect(() => {
    if (open) setQuery("");
  }, [open]);

  const { shown, filteredCount } = useMemo(() => {
    const q = query.trim().toLowerCase();
    const filtered = options
      .filter((item) => item.name && item.name.toLowerCase().includes(q))
      .sort((a, b) => {
        const byCount = b.count - a.count;
        return byCount !== 0 ? byCount : a.name.localeCompare(b.name, "zh-CN");
      });
    return { shown: filtered.slice(0, MAX_SHOWN), filteredCount: filtered.length };
  }, [options, query]);

  const trimmedQuery = query.trim();
  const selectedName = selected.trim();

  return (
    <ModalDialog
      open={open}
      onClose={onClose}
      ariaLabelledBy="publisher-picker-title"
      className="w-[min(440px,calc(100vw-1.5rem))]"
    >
      <div className="flex max-h-[min(560px,calc(100dvh-2rem))] flex-col overflow-hidden rounded-2xl border border-border bg-card text-foreground shadow-2xl animate-modal-in">
        <div className="flex items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
          <div className="min-w-0">
            <h2 id="publisher-picker-title" className="text-base font-semibold text-foreground">
              选择原作
            </h2>
            <p className="mt-0.5 text-xs text-muted">点一项填回输入框；没有的请关闭后直接手输新建</p>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="关闭"
            className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <div className="border-b border-border/60 px-5 py-3">
          <div className="relative">
            <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted/70" />
            <input
              type="text"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder="搜索已有原作；没有的请关掉后手输"
              spellCheck={false}
              aria-label="搜索已有原作"
              data-autofocus
              className="w-full rounded-lg bg-background py-2 pl-9 pr-3 text-sm text-foreground outline-none ring-1 ring-border/60 placeholder:text-muted/60 focus:ring-accent/50"
            />
          </div>
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto px-2 py-2">
          {loading ? (
            <div className="flex items-center justify-center gap-2 py-8 text-xs text-muted">
              <Loader2 className="h-4 w-4 animate-spin" />
              正在加载已有原作…
            </div>
          ) : shown.length === 0 ? (
            <p className="px-3 py-8 text-center text-xs leading-relaxed text-muted">
              {trimmedQuery
                ? `没有匹配「${trimmedQuery}」的已有原作，关掉后手输新建即可`
                : "还没有已有原作，直接手输即可"}
            </p>
          ) : (
            <div className="space-y-0.5">
              {shown.map((item) => {
                const active = item.name === selectedName;
                return (
                  <button
                    key={item.name}
                    type="button"
                    onClick={() => {
                      onPick(item.name);
                      onClose();
                    }}
                    className={`flex w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left transition-colors ${
                      active
                        ? "bg-accent/10 text-accent"
                        : "text-foreground hover:bg-card-hover"
                    }`}
                  >
                    <span className="min-w-0 flex-1">
                      <span className="block truncate text-sm font-medium">{item.name}</span>
                      <span className="mt-0.5 block text-[11px] text-muted">{item.count} 本引用</span>
                    </span>
                    {active && <Check className="h-4 w-4 shrink-0 text-accent" />}
                  </button>
                );
              })}
            </div>
          )}
        </div>

        {!loading && filteredCount > shown.length && (
          <p className="border-t border-border/60 px-5 py-2.5 text-[11px] text-muted">
            只显示前 {MAX_SHOWN} 项，继续输入关键词缩小范围
          </p>
        )}
      </div>
    </ModalDialog>
  );
}
