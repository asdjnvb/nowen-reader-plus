"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { FolderInput, Loader2, X } from "lucide-react";
import ModalDialog from "@/components/ModalDialog";
import { fetchAccessibleLibraries, type Library as ApiLibrary } from "@/api/libraries";
import type { MoveConflictStrategy } from "@/api/comics";

interface MoveToLibraryDialogProps {
  open: boolean;
  onClose: () => void;
  /** 头部副标题（漫画名 / 系列名） */
  subtitle?: string;
  /** 当前所属书库 ID，会被排除在可选项之外（单本/系列使用） */
  currentLibraryId?: string;
  /** 批量操作时排除所有来源书库（可多选跨库时传全部来源） */
  excludeLibraryIds?: string[];
  /** 确认回调：成功后由调用方负责刷新；抛出异常时在弹窗内展示错误 */
  onConfirm: (targetLibraryId: string, strategy: MoveConflictStrategy) => Promise<void> | void;
  /** 是否提供「跳过冲突项」策略（批量/系列使用） */
  allowSkip?: boolean;
  /** 底部说明文字 */
  hint?: string;
}

/**
 * 通用「转移书库」弹窗：列出当前用户可访问、可管理、未锁定且已启用的其它书库；
 * 可选冲突策略（fail / rename / skip）。被单本详情、系列详情、书架批量操作复用。
 */
export default function MoveToLibraryDialog({
  open,
  onClose,
  subtitle,
  currentLibraryId,
  excludeLibraryIds,
  onConfirm,
  allowSkip = false,
  hint,
}: MoveToLibraryDialogProps) {
  const [libraries, setLibraries] = useState<ApiLibrary[]>([]);
  const [loading, setLoading] = useState(false);
  const [targetId, setTargetId] = useState("");
  const [strategy, setStrategy] = useState<MoveConflictStrategy>("fail");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const libs = await fetchAccessibleLibraries();
      setLibraries(libs);
    } catch {
      setLibraries([]);
      setError("加载书库列表失败");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!open) return;
    setTargetId("");
    setStrategy("fail");
    setError("");
    setBusy(false);
    void load();
  }, [open, load]);

  const targets = useMemo(() => {
    const excluded = new Set<string>(excludeLibraryIds || []);
    if (currentLibraryId) excluded.add(currentLibraryId);
    return libraries.filter(
      (lib) =>
        !excluded.has(lib.id) &&
        lib.canManage === true &&
        !lib.locked &&
        lib.enabled !== false,
    );
  }, [libraries, currentLibraryId, excludeLibraryIds]);

  const handleConfirm = async () => {
    if (!targetId) {
      setError("请选择目标书库");
      return;
    }
    setBusy(true);
    setError("");
    try {
      await onConfirm(targetId, strategy);
      onClose();
    } catch (e: unknown) {
      setError((e as { message?: string })?.message || "转移书库失败");
    } finally {
      setBusy(false);
    }
  };

  if (!open) return null;

  return (
    <ModalDialog
      open={open}
      onClose={() => {
        if (!busy) onClose();
      }}
      dismissible={!busy}
      ariaLabelledBy="move-library-dialog-title"
      className="w-[min(440px,calc(100vw-1.5rem))]"
    >
      <div className="flex max-h-[calc(100dvh-2rem)] flex-col overflow-hidden rounded-2xl border border-border bg-card text-foreground shadow-2xl animate-modal-in">
        <div className="flex items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
          <div className="flex min-w-0 items-center gap-3">
            <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
              <FolderInput className="h-5 w-5" />
            </span>
            <div className="min-w-0">
              <h2 id="move-library-dialog-title" className="text-base font-semibold text-foreground">
                转移书库
              </h2>
              <p className="mt-0.5 truncate text-xs text-muted">{subtitle || "移动到其它书库目录"}</p>
            </div>
          </div>
          <button
            type="button"
            onClick={() => {
              if (!busy) onClose();
            }}
            aria-label="关闭"
            className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <div className="min-h-0 flex-1 overflow-y-auto px-5 py-4">
          {loading ? (
            <div className="flex items-center justify-center gap-2 py-6 text-xs text-muted">
              <Loader2 className="h-4 w-4 animate-spin" />
              正在加载书库…
            </div>
          ) : targets.length === 0 ? (
            <p className="rounded-xl border border-border/60 bg-background/50 px-3 py-4 text-center text-xs text-muted">
              没有可转移的目标书库（需要启用且有管理权限的其它书库）。
            </p>
          ) : (
            <div className="space-y-1.5">
              {targets.map((lib) => {
                const selected = targetId === lib.id;
                return (
                  <button
                    key={lib.id}
                    type="button"
                    onClick={() => setTargetId(lib.id)}
                    disabled={busy}
                    className={`flex w-full items-center justify-between gap-2 rounded-lg border px-3 py-2 text-left text-sm transition-colors ${
                      selected
                        ? "border-accent/60 bg-accent/10 text-foreground"
                        : "border-border/50 bg-background/40 text-foreground hover:border-accent/40"
                    }`}
                  >
                    <span className="min-w-0 flex-1 truncate">{lib.name}</span>
                    <span className="shrink-0 text-[11px] text-muted">{lib.comicCount} 本</span>
                  </button>
                );
              })}
            </div>
          )}

          <div className="mt-4">
            <p className="mb-1.5 text-[11px] font-medium text-muted">目标路径已存在同名时的处理方式</p>
            <div className="flex flex-wrap gap-1.5">
              {(
                [
                  { key: "fail", label: "遇到冲突则失败" },
                  { key: "rename", label: "自动加后缀重命名" },
                  ...(allowSkip ? [{ key: "skip" as MoveConflictStrategy, label: "跳过冲突项" }] : []),
                ] as Array<{ key: MoveConflictStrategy; label: string }>
              ).map((item) => (
                <button
                  key={item.key}
                  type="button"
                  disabled={busy}
                  onClick={() => setStrategy(item.key)}
                  className={`rounded-lg border px-2.5 py-1 text-[11px] transition-colors ${
                    strategy === item.key
                      ? "border-accent/60 bg-accent/10 text-foreground"
                      : "border-border/50 bg-background/40 text-muted hover:border-accent/40 hover:text-foreground"
                  }`}
                >
                  {item.label}
                </button>
              ))}
            </div>
          </div>

          {error && (
            <p className="mt-3 rounded-lg border border-red-500/30 bg-red-500/10 px-3 py-2 text-[11px] leading-relaxed text-red-400">
              {error}
            </p>
          )}

          <p className="mt-3 text-[11px] leading-relaxed text-muted/70">
            {hint ||
              "保持原相对路径移动到目标书库（多根目录取第一个可用根目录）；同盘立即完成，跨盘自动复制并校验后替换。转移后阅读进度、书签、标签、分享均保留。"}
          </p>
        </div>

        <div className="flex items-center justify-end gap-2 border-t border-border/70 px-5 py-3">
          <button
            type="button"
            onClick={onClose}
            disabled={busy}
            className="rounded-lg bg-background px-3 py-1.5 text-xs font-medium text-muted ring-1 ring-border/60 transition-colors hover:text-foreground disabled:opacity-50"
          >
            取消
          </button>
          <button
            type="button"
            onClick={() => void handleConfirm()}
            disabled={!targetId || busy || loading}
            className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-1.5 text-xs font-medium text-white transition-colors hover:bg-accent-hover disabled:opacity-50"
          >
            {busy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <FolderInput className="h-3.5 w-3.5" />}
            确认转移
          </button>
        </div>
      </div>
    </ModalDialog>
  );
}
