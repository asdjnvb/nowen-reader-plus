"use client";

import { useCallback, useEffect, useState } from "react";
import {
  Check,
  Clock,
  Copy,
  Download,
  ExternalLink,
  Eye,
  Link2,
  Loader2,
  Share2,
  ShieldCheck,
  Trash2,
  X,
} from "lucide-react";
import ModalDialog from "@/components/ModalDialog";
import { useToast } from "@/components/Toast";
import {
  buildShareUrl,
  copyToClipboard,
  createComicShare,
  createSeriesShare,
  fetchComicShares,
  fetchSeriesShares,
  getShareState,
  revokeComicShare,
  revokeSeriesShare,
  updateShare,
  type ComicShare,
  type ShareState,
} from "@/api/shares";

interface ComicShareDialogProps {
  open: boolean;
  onClose: () => void;
  /** 单本作品分享传 comicId；系列分享传 seriesId（二者只传一个） */
  comicId?: string;
  seriesId?: string;
  comicTitle?: string;
}

const EXPIRY_OPTIONS = [
  { value: 0, label: "永久有效" },
  { value: 1, label: "1 天" },
  { value: 7, label: "7 天" },
  { value: 30, label: "30 天" },
];

function formatTime(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleString("zh-CN", {
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  });
}

const STATE_META: Record<ShareState, { label: string; className: string }> = {
  active: { label: "有效", className: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-400" },
  expired: { label: "已过期", className: "bg-amber-500/10 text-amber-600 dark:text-amber-400" },
  disabled: { label: "已停用", className: "bg-zinc-500/15 text-muted" },
  missing: { label: "内容已删除", className: "bg-red-500/10 text-red-500" },
};

export default function ComicShareDialog({ open, onClose, comicId, seriesId, comicTitle }: ComicShareDialogProps) {
  const toast = useToast();
  const isSeries = Boolean(seriesId);
  const targetId = (isSeries ? seriesId : comicId) || "";
  const [shares, setShares] = useState<ComicShare[]>([]);
  const [loading, setLoading] = useState(false);
  const [creating, setCreating] = useState(false);
  const [expiryDays, setExpiryDays] = useState(7);
  const [allowDownload, setAllowDownload] = useState(false);
  const [loadError, setLoadError] = useState("");
  const [copiedId, setCopiedId] = useState<string | null>(null);
  const [revokingId, setRevokingId] = useState<string | null>(null);
  const [togglingDownloadId, setTogglingDownloadId] = useState<string | null>(null);

  useEffect(() => {
    if (!open || !targetId) return;
    let cancelled = false;
    setLoading(true);
    setLoadError("");
    setShares([]);
    const loader = isSeries ? fetchSeriesShares(targetId) : fetchComicShares(targetId);
    loader
      .then((list) => {
        if (!cancelled) setShares(list);
      })
      .catch((err) => {
        if (!cancelled) setLoadError(err instanceof Error ? err.message : "读取分享列表失败");
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [open, targetId, isSeries]);

  const handleCreate = useCallback(async () => {
    if (creating || !targetId) return;
    setCreating(true);
    try {
      const share = isSeries
        ? await createSeriesShare(targetId, expiryDays, allowDownload)
        : await createComicShare(targetId, expiryDays, allowDownload);
      setShares((prev) => [share, ...prev]);
      toast.success("分享链接已创建");
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "创建分享失败");
    } finally {
      setCreating(false);
    }
  }, [allowDownload, creating, expiryDays, isSeries, targetId, toast]);

  const handleToggleDownload = useCallback(
    async (share: ComicShare) => {
      if (togglingDownloadId) return;
      setTogglingDownloadId(share.id);
      try {
        const next = !share.allowDownload;
        const updated = await updateShare(share.id, { allowDownload: next });
        setShares((prev) => prev.map((s) => (s.id === share.id ? { ...s, allowDownload: updated.allowDownload } : s)));
        toast.success(next ? "该链接已允许下载原文件" : "该链接已关闭下载");
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "更新下载权限失败");
      } finally {
        setTogglingDownloadId(null);
      }
    },
    [togglingDownloadId, toast]
  );

  const handleCopy = useCallback(
    async (share: ComicShare) => {
      try {
        await copyToClipboard(buildShareUrl(share.id));
        setCopiedId(share.id);
        toast.success("已复制分享链接");
        window.setTimeout(() => {
          setCopiedId((cur) => (cur === share.id ? null : cur));
        }, 2000);
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "复制失败");
      }
    },
    [toast]
  );

  const handleRevoke = useCallback(
    async (share: ComicShare) => {
      if (revokingId || !targetId) return;
      const ok = window.confirm("撤销后该分享链接会立即失效，确定撤销吗？");
      if (!ok) return;
      setRevokingId(share.id);
      try {
        if (isSeries) await revokeSeriesShare(targetId, share.id);
        else await revokeComicShare(targetId, share.id);
        setShares((prev) => prev.filter((s) => s.id !== share.id));
        toast.success("已撤销分享链接");
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "撤销分享失败");
      } finally {
        setRevokingId(null);
      }
    },
    [isSeries, revokingId, targetId, toast]
  );

  return (
    <ModalDialog
      open={open}
      onClose={onClose}
      ariaLabelledBy="comic-share-dialog-title"
      className="w-[min(560px,calc(100vw-1.5rem))]"
    >
      <div className="flex max-h-[calc(100dvh-2rem)] flex-col overflow-hidden rounded-2xl border border-border bg-card text-foreground shadow-2xl animate-modal-in">
        {/* Header */}
        <div className="flex items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
          <div className="flex min-w-0 items-center gap-3">
            <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
              <Share2 className="h-5 w-5" />
            </span>
            <div className="min-w-0">
              <h2 id="comic-share-dialog-title" className="text-base font-semibold text-foreground">
                {isSeries ? "分享系列" : "分享作品"}
              </h2>
              <p className="mt-0.5 truncate text-xs text-muted">{comicTitle || "只读分享链接"}</p>
            </div>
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

        {/* Body */}
        <div className="min-h-0 flex-1 space-y-4 overflow-y-auto px-5 py-4">
          <div className="flex items-start gap-2.5 rounded-xl border border-border/70 bg-background/50 p-3.5 text-xs leading-relaxed text-muted">
            <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-accent" />
            <p>
              拿到链接的人<strong className="font-medium text-foreground">无需登录</strong>，只能
              <strong className="font-medium text-foreground">
                {isSeries ? "只读阅读该系列的全部卷" : "只读阅读这本作品"}
              </strong>
              ，无法访问站内其他内容，也不能修改信息或使用书库里的其他功能。
              {allowDownload
                ? isSeries
                  ? "当前允许下载各卷原文件，拿到链接的人可以直接下载该系列每一卷。"
                  : "当前允许下载原文件，拿到链接的人可以直接下载这本作品。"
                : "当前不允许下载原文件，对方只能在线阅读。"}
            </p>
          </div>

          {/* Create row */}
          <div className="flex flex-wrap items-end gap-2.5">
            <label className="min-w-[140px] flex-1">
              <span className="mb-1.5 flex items-center gap-1 text-xs text-muted">
                <Clock className="h-3.5 w-3.5" />
                新链接有效期
              </span>
              <select
                value={expiryDays}
                onChange={(e) => setExpiryDays(Number(e.target.value))}
                className="w-full rounded-xl border border-border bg-background px-3 py-2.5 text-sm text-foreground outline-none transition-colors focus:border-accent/60 focus:ring-2 focus:ring-accent/15"
              >
                {EXPIRY_OPTIONS.map((opt) => (
                  <option key={opt.value} value={opt.value}>
                    {opt.label}
                  </option>
                ))}
              </select>
            </label>
            <button
              type="button"
              role="switch"
              aria-checked={allowDownload}
              aria-label="允许下载原文件"
              title={allowDownload ? "点击关闭下载" : "点击允许下载"}
              onClick={() => setAllowDownload((v) => !v)}
              className={`inline-flex h-[42px] shrink-0 items-center gap-1.5 rounded-xl border px-3 text-xs font-medium transition-colors ${
                allowDownload
                  ? "border-accent/60 bg-accent/10 text-accent"
                  : "border-border bg-background text-muted hover:border-accent/60 hover:text-foreground"
              }`}
            >
              <Download className="h-3.5 w-3.5" />
              允许下载
              <span
                className={`relative ml-0.5 h-4 w-7 rounded-full transition-colors ${
                  allowDownload ? "bg-accent" : "bg-muted/30"
                }`}
              >
                <span
                  className={`absolute left-0.5 top-0.5 h-3 w-3 rounded-full bg-white shadow transition-transform ${
                    allowDownload ? "translate-x-3" : "translate-x-0"
                  }`}
                />
              </span>
            </button>
            <button
              type="button"
              onClick={() => void handleCreate()}
              disabled={creating || loading}
              className="inline-flex h-[42px] shrink-0 items-center justify-center gap-1.5 rounded-xl bg-accent px-4 text-sm font-medium text-white transition-all hover:bg-accent-hover disabled:cursor-not-allowed disabled:opacity-50 btn-press"
            >
              {creating ? <Loader2 className="h-4 w-4 animate-spin" /> : <Link2 className="h-4 w-4" />}
              创建分享链接
            </button>
          </div>

          {/* Existing shares */}
          <div>
            <div className="mb-2 flex items-center justify-between">
              <h3 className="text-xs font-medium text-muted">
                已有分享链接
                {shares.length > 0 && <span className="ml-1 text-foreground/70">({shares.length})</span>}
              </h3>
            </div>

            {loading ? (
              <div className="flex items-center justify-center gap-2 rounded-xl border border-dashed border-border px-4 py-8 text-xs text-muted">
                <Loader2 className="h-4 w-4 animate-spin" />
                正在读取分享列表…
              </div>
            ) : loadError ? (
              <div className="rounded-xl border border-red-500/25 bg-red-500/5 px-4 py-3 text-xs text-red-500">
                {loadError}
              </div>
            ) : shares.length === 0 ? (
              <div className="rounded-xl border border-dashed border-border px-4 py-8 text-center text-xs text-muted">
                还没有分享链接。选择有效期后点「创建分享链接」即可生成。
              </div>
            ) : (
              <ul className="space-y-2.5">
                {shares.map((share) => {
                  const state = getShareState(share);
                  const meta = STATE_META[state];
                  const url = buildShareUrl(share.id);
                  const inactive = state !== "active";
                  return (
                    <li
                      key={share.id}
                      className="rounded-xl border border-border/70 bg-background/40 p-3"
                    >
                      <div className="flex items-center gap-2">
                        <input
                          type="text"
                          readOnly
                          value={url}
                          onFocus={(e) => e.currentTarget.select()}
                          aria-label="分享链接"
                          className={`min-w-0 flex-1 rounded-lg border border-border bg-card px-2.5 py-2 font-mono text-[11px] text-foreground outline-none focus:border-accent/60 ${inactive ? "text-muted line-through decoration-muted/50" : ""}`}
                        />
                        <button
                          type="button"
                          onClick={() => void handleCopy(share)}
                          aria-label="复制链接"
                          title="复制链接"
                          className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-border text-muted transition-colors hover:border-accent hover:text-accent"
                        >
                          {copiedId === share.id ? (
                            <Check className="h-3.5 w-3.5 text-emerald-500" />
                          ) : (
                            <Copy className="h-3.5 w-3.5" />
                          )}
                        </button>
                        <a
                          href={url}
                          target="_blank"
                          rel="noopener noreferrer"
                          aria-label="打开分享页"
                          title="打开分享页"
                          className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-border text-muted transition-colors hover:border-accent hover:text-accent"
                        >
                          <ExternalLink className="h-3.5 w-3.5" />
                        </a>
                        <button
                          type="button"
                          onClick={() => void handleRevoke(share)}
                          disabled={revokingId === share.id}
                          aria-label="撤销分享"
                          title="撤销分享"
                          className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-border text-muted transition-colors hover:border-red-400 hover:text-red-500 disabled:opacity-50"
                        >
                          {revokingId === share.id ? (
                            <Loader2 className="h-3.5 w-3.5 animate-spin" />
                          ) : (
                            <Trash2 className="h-3.5 w-3.5" />
                          )}
                        </button>
                      </div>
                      <div className="mt-2 flex flex-wrap items-center gap-x-3 gap-y-1 text-[11px] text-muted">
                        <span className={`inline-flex items-center rounded-full px-2 py-0.5 font-medium ${meta.className}`}>
                          {meta.label}
                        </span>
                        <span className="inline-flex items-center gap-1">
                          <Clock className="h-3 w-3" />
                          {share.expiresAt ? `${state === "expired" ? "已于 " : ""}${formatTime(share.expiresAt)} 到期` : "永久有效"}
                        </span>
                        <span className="inline-flex items-center gap-1">
                          <Eye className="h-3 w-3" />
                          {share.viewCount} 次浏览
                        </span>
                        <span>创建于 {formatTime(share.createdAt)}</span>
                        <button
                          type="button"
                          role="switch"
                          aria-checked={share.allowDownload}
                          aria-label={share.allowDownload ? "关闭该链接的下载" : "允许该链接下载"}
                          title={share.allowDownload ? "已允许下载，点击关闭" : "已禁止下载，点击允许"}
                          disabled={togglingDownloadId === share.id}
                          onClick={() => void handleToggleDownload(share)}
                          className={`ml-auto inline-flex items-center gap-1 rounded-md border px-1.5 py-0.5 text-[11px] transition-colors disabled:opacity-50 ${
                            share.allowDownload
                              ? "border-accent/50 bg-accent/10 text-accent"
                              : "border-border text-muted hover:border-accent/50 hover:text-foreground"
                          }`}
                        >
                          {togglingDownloadId === share.id ? (
                            <Loader2 className="h-3 w-3 animate-spin" />
                          ) : (
                            <Download className="h-3 w-3" />
                          )}
                          {share.allowDownload ? "允许下载" : "禁止下载"}
                        </button>
                      </div>
                    </li>
                  );
                })}
              </ul>
            )}
          </div>
        </div>

        {/* Footer */}
        <div className="flex items-center justify-between gap-3 border-t border-border/70 bg-background/30 px-5 py-3">
          <span className="text-[11px] text-muted">
            可随时在这里或「设置 → 分享管理」里停用 / 删除链接。
          </span>
          <button
            type="button"
            onClick={onClose}
            className="shrink-0 rounded-lg border border-border px-3 py-1.5 text-xs font-medium text-foreground transition-colors hover:bg-card-hover"
          >
            关闭
          </button>
        </div>
      </div>
    </ModalDialog>
  );
}
