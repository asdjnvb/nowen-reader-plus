"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { X, Download, AlertCircle, CheckCircle2 } from "lucide-react";
import { useTranslation } from "@/lib/i18n";
import ModalDialog from "@/components/ModalDialog";
import { fetchAccessibleLibraries, type Library } from "@/api/libraries";
import {
  startOnlineImport,
  fetchOnlineImportStatus,
  cancelOnlineImport,
  type OnlineImportJob,
} from "@/api/sources";

interface OnlineImportDialogProps {
  open: boolean;
  virtualId: string;
  bookTitle?: string;
  onClose: () => void;
}

type ImportFormat = "txt" | "epub";

const POLL_INTERVAL = 1500;

/**
 * 把在线书合并成 TXT / EPUB 写进本地书库。
 *
 * 任务是服务端后台跑的，这里只负责发起、轮询进度、展示结果；
 * 关掉弹窗不会中断任务，下次打开会读回服务端记录的状态。
 */
export default function OnlineImportDialog({
  open,
  virtualId,
  bookTitle,
  onClose,
}: OnlineImportDialogProps) {
  const t = useTranslation();
  const [libraries, setLibraries] = useState<Library[]>([]);
  const [loadingLibraries, setLoadingLibraries] = useState(false);
  const [libraryId, setLibraryId] = useState("");
  const [format, setFormat] = useState<ImportFormat>("txt");
  const [job, setJob] = useState<OnlineImportJob | null>(null);
  const [error, setError] = useState("");
  const [starting, setStarting] = useState(false);
  const pollTimer = useRef<ReturnType<typeof setInterval> | null>(null);

  const stopPolling = useCallback(() => {
    if (pollTimer.current) {
      clearInterval(pollTimer.current);
      pollTimer.current = null;
    }
  }, []);

  // 漫画书库不收文字书籍，直接从可选列表里排掉，别让用户选完再被后端拒绝。
  const writableLibraries = useMemo(
    () =>
      libraries.filter(
        (lib) =>
          lib.enabled &&
          lib.layout !== "calibre" &&
          lib.type !== "comic" &&
          !lib.locked,
      ),
    [libraries],
  );

  const canManage = useMemo(
    () => writableLibraries.filter((lib) => lib.canManage !== false),
    [writableLibraries],
  );

  // 打开弹窗：拉书库列表 + 读回服务端已有的任务状态。
  useEffect(() => {
    if (!open) {
      stopPolling();
      return;
    }
    setError("");
    setLoadingLibraries(true);
    fetchAccessibleLibraries()
      .then((items) => {
        setLibraries(items);
      })
      .catch(() => {
        setError(t.onlineImport.failed);
      })
      .finally(() => setLoadingLibraries(false));

    fetchOnlineImportStatus(virtualId)
      .then((status) => {
        setJob(status);
        if (status) {
          // 有过任务就沿用它的目标书库/格式，避免重复导入到另一个库。
          if (status.libraryId) setLibraryId(status.libraryId);
          if (status.format === "epub" || status.format === "txt") setFormat(status.format);
        }
      })
      .catch(() => {});
  }, [open, virtualId, stopPolling, t.onlineImport.failed]);

  // 默认选中第一个可管理的可写书库。
  useEffect(() => {
    if (!libraryId && canManage.length > 0) {
      const preferred = canManage.find((lib) => lib.type === "novel") ?? canManage[0];
      setLibraryId(preferred.id);
    }
  }, [canManage, libraryId]);

  // 任务运行中时轮询进度。
  useEffect(() => {
    if (!open || !job || job.status !== "running") {
      stopPolling();
      return;
    }
    stopPolling();
    pollTimer.current = setInterval(() => {
      fetchOnlineImportStatus(virtualId)
        .then((status) => {
          if (status) setJob(status);
        })
        .catch(() => {});
    }, POLL_INTERVAL);
    return stopPolling;
  }, [open, job, virtualId, stopPolling]);

  const handleStart = useCallback(async () => {
    if (!libraryId || starting) return;
    setStarting(true);
    setError("");
    try {
      const response = await startOnlineImport(virtualId, { libraryId, format });
      setJob(response.job);
    } catch (err) {
      setError(err instanceof Error ? err.message : t.onlineImport.failed);
    } finally {
      setStarting(false);
    }
  }, [libraryId, format, virtualId, starting, t.onlineImport.failed]);

  const handleCancel = useCallback(async () => {
    try {
      await cancelOnlineImport(virtualId);
    } catch {
      // 取消失败不阻塞 UI，轮询会继续显示真实状态
    }
  }, [virtualId]);

  const running = job?.status === "running";
  const percent = job && job.total > 0 ? Math.min(100, Math.round((job.done / job.total) * 100)) : 0;

  const stageLabel = useMemo(() => {
    switch (job?.stage) {
      case "fetching":
        return t.onlineImport.stageFetching;
      case "merging":
        return t.onlineImport.stageMerging;
      case "writing":
        return t.onlineImport.stageWriting;
      case "scanning":
        return t.onlineImport.stageScanning;
      default:
        return "";
    }
  }, [job?.stage, t.onlineImport]);

  return (
    <ModalDialog
      open={open}
      onClose={onClose}
      ariaLabelledBy="online-import-title"
      className="w-[min(92vw,30rem)]"
    >
      <div className="rounded-2xl border border-border/60 bg-card p-5">
        <div className="flex items-start justify-between gap-3">
          <div>
            <h2 id="online-import-title" className="text-sm font-medium text-foreground">
              {t.onlineImport.title}
            </h2>
            {bookTitle && <p className="mt-1 max-w-[22rem] truncate text-xs text-muted">{bookTitle}</p>}
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label={t.onlineImport.close}
            className="rounded-lg p-1 text-muted transition-colors hover:bg-accent/10 hover:text-foreground"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <p className="mt-2 text-xs leading-relaxed text-muted">{t.onlineImport.description}</p>

        {!running && job?.status !== "done" && (
          <div className="mt-4 space-y-3">
            <div>
              <label htmlFor="online-import-library" className="text-xs font-medium text-foreground">
                {t.onlineImport.libraryLabel}
              </label>
              <select
                id="online-import-library"
                value={libraryId}
                onChange={(event) => setLibraryId(event.target.value)}
                disabled={loadingLibraries || canManage.length === 0}
                className="mt-1 h-9 w-full rounded-lg border border-border/60 bg-card/60 px-2 text-xs text-foreground focus:border-accent/50 focus:outline-none"
              >
                {canManage.length === 0 && <option value="">—</option>}
                {canManage.map((lib) => (
                  <option key={lib.id} value={lib.id}>
                    {lib.name}
                  </option>
                ))}
              </select>
              {!loadingLibraries && canManage.length === 0 && (
                <p className="mt-1 text-[11px] text-muted/80">{t.onlineImport.noLibrary}</p>
              )}
            </div>

            <div>
              <span className="text-xs font-medium text-foreground">{t.onlineImport.formatLabel}</span>
              <div className="mt-1 flex flex-wrap gap-2">
                {(["txt", "epub"] as ImportFormat[]).map((value) => (
                  <button
                    key={value}
                    type="button"
                    onClick={() => setFormat(value)}
                    aria-pressed={format === value}
                    className={`rounded-lg border px-3 py-1.5 text-xs font-medium transition-all ${
                      format === value
                        ? "border-accent/50 bg-accent/20 text-accent"
                        : "border-border/60 text-muted hover:border-border hover:text-foreground"
                    }`}
                  >
                    {value === "txt" ? t.onlineImport.formatTxt : t.onlineImport.formatEpub}
                  </button>
                ))}
              </div>
            </div>

            {error && (
              <div className="flex items-start gap-1.5 rounded-lg border border-red-500/30 bg-red-500/10 px-2.5 py-2 text-[11px] text-red-500">
                <AlertCircle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                <span>{error}</span>
              </div>
            )}

            <button
              type="button"
              onClick={handleStart}
              disabled={!libraryId || starting}
              className="inline-flex w-full items-center justify-center gap-1.5 rounded-lg border border-accent/50 bg-accent/20 px-3 py-2 text-xs font-medium text-accent transition-all hover:bg-accent/30 disabled:cursor-not-allowed disabled:opacity-50"
            >
              <Download className="h-3.5 w-3.5" />
              {starting ? t.onlineImport.running : t.onlineImport.start}
            </button>
          </div>
        )}

        {job && (running || job.status === "done" || job.status === "failed" || job.status === "cancelled") && (
          <div className="mt-4 space-y-2">
            <div className="flex items-center justify-between text-xs">
              <span className="text-foreground">
                {running
                  ? `${t.onlineImport.running} ${stageLabel}`
                  : job.status === "done"
                    ? t.onlineImport.done
                    : job.status === "cancelled"
                      ? t.onlineImport.cancelled
                      : t.onlineImport.failed}
              </span>
              {job.total > 0 && (
                <span className="text-muted">
                  {t.onlineImport.progressLabel} {job.done}/{job.total}
                </span>
              )}
            </div>

            <div className="h-1.5 w-full overflow-hidden rounded-full bg-muted">
              <div
                className={`h-full rounded-full transition-all ${
                  job.status === "failed" ? "bg-red-500/70" : job.status === "done" ? "bg-accent" : "bg-accent/70"
                }`}
                style={{ width: `${job.status === "done" ? 100 : percent}%` }}
              />
            </div>

            {job.message && (
              <p className="flex items-start gap-1.5 text-[11px] text-muted">
                {job.status === "done" ? (
                  <CheckCircle2 className="mt-0.5 h-3.5 w-3.5 shrink-0 text-accent" />
                ) : (
                  <AlertCircle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                )}
                <span>{job.message}</span>
              </p>
            )}

            {running && (
              <button
                type="button"
                onClick={handleCancel}
                className="rounded-lg border border-border/60 px-3 py-1.5 text-xs font-medium text-muted transition-all hover:border-border hover:text-foreground"
              >
                {t.onlineImport.cancelRun}
              </button>
            )}

            {job.status === "done" && job.newComicId && (
              <a
                href={`/comic/${encodeURIComponent(job.newComicId)}`}
                className="inline-flex items-center gap-1.5 rounded-lg border border-accent/50 bg-accent/20 px-3 py-1.5 text-xs font-medium text-accent transition-all hover:bg-accent/30"
              >
                {t.onlineImport.openResult}
              </a>
            )}

            {!running && job.status !== "done" && (
              <button
                type="button"
                onClick={() => {
                  setJob(null);
                  setError("");
                }}
                className="ml-2 rounded-lg border border-border/60 px-3 py-1.5 text-xs font-medium text-muted transition-all hover:border-border hover:text-foreground"
              >
                {t.onlineImport.start}
              </button>
            )}
          </div>
        )}
      </div>
    </ModalDialog>
  );
}
