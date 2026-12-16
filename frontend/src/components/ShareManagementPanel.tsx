"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import {
  Check,
  Clock,
  Copy,
  Download,
  ExternalLink,
  Eye,
  Link2,
  Loader2,
  RefreshCw,
  Search,
  Share2,
  Trash2,
  User,
} from "lucide-react";
import { useToast } from "@/components/Toast";
import ShareQualityCard from "@/components/ShareQualityCard";
import {
  buildShareUrl,
  copyToClipboard,
  deleteShareAdmin,
  fetchAllShares,
  getShareState,
  updateShare,
  type ComicShare,
  type ShareState,
} from "@/api/shares";

type StatusFilter = "all" | "active" | "inactive";

const STATE_META: Record<ShareState, { label: string; className: string }> = {
  active: { label: "有效", className: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-400" },
  expired: { label: "已过期", className: "bg-amber-500/10 text-amber-600 dark:text-amber-400" },
  disabled: { label: "已停用", className: "bg-zinc-500/15 text-muted" },
  missing: { label: "内容已删除", className: "bg-red-500/10 text-red-500" },
};

function formatTime(iso: string | null): string {
  if (!iso) return "—";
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

export function ShareManagementPanel() {
  const toast = useToast();
  const [shares, setShares] = useState<ComicShare[]>([]);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState("");
  const [statusFilter, setStatusFilter] = useState<StatusFilter>("all");
  const [search, setSearch] = useState("");
  const [busyId, setBusyId] = useState<string | null>(null);
  const [copiedId, setCopiedId] = useState<string | null>(null);

  const load = useCallback(async (silent = false) => {
    if (silent) setRefreshing(true);
    else setLoading(true);
    try {
      const list = await fetchAllShares();
      setShares(list);
      setError("");
    } catch (err) {
      const message = err instanceof Error ? err.message : "读取分享列表失败";
      setError(message);
      if (silent) toast.error(message);
    } finally {
      setLoading(false);
      setRefreshing(false);
    }
  }, [toast]);

  useEffect(() => {
    void load();
  }, [load]);

  const counts = useMemo(() => {
    let active = 0;
    let inactive = 0;
    for (const s of shares) {
      if (getShareState(s) === "active") active += 1;
      else inactive += 1;
    }
    return { all: shares.length, active, inactive };
  }, [shares]);

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return shares.filter((s) => {
      const state = getShareState(s);
      if (statusFilter === "active" && state !== "active") return false;
      if (statusFilter === "inactive" && state === "active") return false;
      if (!q) return true;
      const haystack = [
        s.comicTitle || "",
        s.comicAuthor || "",
        s.id,
        s.comicId,
        s.seriesId || "",
        s.createdByName || "",
        s.createdBy || "",
      ]
        .join(" ")
        .toLowerCase();
      return haystack.includes(q);
    });
  }, [shares, statusFilter, search]);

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

  const handleToggle = useCallback(
    async (share: ComicShare) => {
      if (busyId) return;
      setBusyId(share.id);
      try {
        const updated = await updateShare(share.id, { enabled: !share.enabled });
        setShares((prev) =>
          prev.map((s) => (s.id === share.id ? { ...s, enabled: updated.enabled, expiresAt: updated.expiresAt, viewCount: updated.viewCount, lastViewedAt: updated.lastViewedAt } : s))
        );
        toast.success(updated.enabled ? "已启用该分享链接" : "已停用该分享链接");
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "更新分享失败");
      } finally {
        setBusyId(null);
      }
    },
    [busyId, toast]
  );

  const handleToggleDownload = useCallback(
    async (share: ComicShare) => {
      if (busyId) return;
      setBusyId(share.id);
      try {
        const next = !share.allowDownload;
        const updated = await updateShare(share.id, { allowDownload: next });
        setShares((prev) =>
          prev.map((s) => (s.id === share.id ? { ...s, allowDownload: updated.allowDownload } : s))
        );
        toast.success(next ? "已允许下载原文件" : "已关闭下载");
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "更新下载权限失败");
      } finally {
        setBusyId(null);
      }
    },
    [busyId, toast]
  );

  const handleExpiry = useCallback(
    async (share: ComicShare, expiresInDays: number) => {
      if (busyId) return;
      setBusyId(share.id);
      try {
        const updated = await updateShare(share.id, { expiresInDays });
        setShares((prev) =>
          prev.map((s) => (s.id === share.id ? { ...s, enabled: updated.enabled, expiresAt: updated.expiresAt, viewCount: updated.viewCount, lastViewedAt: updated.lastViewedAt } : s))
        );
        toast.success(expiresInDays === 0 ? "已设为永久有效" : `有效期已调整为 ${expiresInDays} 天`);
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "更新有效期失败");
      } finally {
        setBusyId(null);
      }
    },
    [busyId, toast]
  );

  const handleDelete = useCallback(
    async (share: ComicShare) => {
      if (busyId) return;
      const label = share.comicTitle || share.id;
      const targetLabel = share.targetType === "series" || share.seriesId ? "系列" : "作品";
      const ok = window.confirm(`确定删除${targetLabel}「${label}」的这条分享链接吗？删除后无法恢复，原链接立即失效。`);
      if (!ok) return;
      setBusyId(share.id);
      try {
        await deleteShareAdmin(share.id);
        setShares((prev) => prev.filter((s) => s.id !== share.id));
        toast.success("已删除分享链接");
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "删除分享失败");
      } finally {
        setBusyId(null);
      }
    },
    [busyId, toast]
  );

  if (loading) {
    return (
      <div className="flex items-center justify-center gap-2 py-16 text-sm text-muted">
        <Loader2 className="h-4 w-4 animate-spin" />
        正在读取分享列表…
      </div>
    );
  }

  return (
    <div className="space-y-4">
      {/* Header */}
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-start gap-3">
          <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
            <Share2 className="h-5 w-5" />
          </span>
          <div>
            <h3 className="text-base font-semibold text-foreground">分享管理</h3>
            <p className="mt-0.5 text-xs leading-relaxed text-muted">
              集中查看和撤销站内生成的只读分享链接。分享链接无需登录即可打开，但只能阅读对应的那一本作品或一个系列，无法访问站内其他内容；是否允许下载原文件可按每条链接单独控制。
            </p>
          </div>
        </div>
        <button
          type="button"
          onClick={() => void load(true)}
          disabled={refreshing}
          className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs font-medium text-foreground transition-colors hover:border-accent hover:text-accent disabled:opacity-50"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${refreshing ? "animate-spin" : ""}`} />
          刷新
        </button>
      </div>

      {/* 分享页画质（独立于阅读器设置，下载始终原文件） */}
      <ShareQualityCard />

      {/* Stats */}
      <div className="grid grid-cols-3 gap-2.5">
        {[
          { key: "all" as const, label: "全部分享", value: counts.all, icon: <Link2 className="h-4 w-4" /> },
          { key: "active" as const, label: "有效中", value: counts.active, icon: <Eye className="h-4 w-4" /> },
          { key: "inactive" as const, label: "已失效", value: counts.inactive, icon: <Clock className="h-4 w-4" /> },
        ].map((item) => (
          <button
            key={item.key}
            type="button"
            onClick={() => setStatusFilter(item.key)}
            className={`flex items-center justify-between rounded-xl border px-3 py-2.5 text-left transition-colors ${
              statusFilter === item.key
                ? "border-accent/50 bg-accent/10"
                : "border-border bg-card hover:border-border"
            }`}
          >
            <div className="min-w-0">
              <div className="text-[11px] text-muted">{item.label}</div>
              <div className="mt-0.5 text-lg font-semibold tabular-nums text-foreground">{item.value}</div>
            </div>
            <span className="text-accent">{item.icon}</span>
          </button>
        ))}
      </div>

      {/* Search */}
      <div className="relative">
        <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted" />
        <input
          type="text"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder="搜索作品名、作者、链接或创建人…"
          className="w-full rounded-xl border border-border bg-card py-2.5 pl-9 pr-3 text-sm text-foreground placeholder:text-muted focus:border-accent/60 focus:outline-none focus:ring-2 focus:ring-accent/15"
        />
      </div>

      {error && (
        <div className="rounded-xl border border-red-500/25 bg-red-500/5 px-4 py-3 text-xs text-red-500">{error}</div>
      )}

      {/* List */}
      {filtered.length === 0 ? (
        <div className="rounded-2xl border border-dashed border-border px-6 py-14 text-center">
          <p className="text-sm text-muted">
            {shares.length === 0
              ? "还没有任何分享链接。可以在作品详情页的下载按钮旁点分享图标创建，也可以在系列页点「分享系列」创建。"
              : "没有符合当前筛选条件的分享链接。"}
          </p>
          {shares.length > 0 && (search || statusFilter !== "all") && (
            <button
              type="button"
              onClick={() => {
                setSearch("");
                setStatusFilter("all");
              }}
              className="mt-3 text-xs text-accent hover:underline"
            >
              清除筛选条件
            </button>
          )}
        </div>
      ) : (
        <ul className="space-y-3">
          {filtered.map((share) => {
            const state = getShareState(share);
            const meta = STATE_META[state];
            const url = buildShareUrl(share.id);
            const active = state === "active";
            const busy = busyId === share.id;
            return (
              <li key={share.id} className="rounded-2xl border border-border bg-card p-4">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0 flex-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <h4 className="truncate text-sm font-semibold text-foreground">
                        {share.comicTitle || (share.comicAvailable ? "（未命名作品）" : "内容已不存在")}
                      </h4>
                      {(share.targetType === "series" || share.seriesId) && (
                        <span className="inline-flex items-center rounded-full bg-accent/10 px-2 py-0.5 text-[11px] font-medium text-accent">
                          系列
                        </span>
                      )}
                      <span className={`inline-flex items-center rounded-full px-2 py-0.5 text-[11px] font-medium ${meta.className}`}>
                        {meta.label}
                      </span>
                    </div>
                    <div className="mt-1 flex flex-wrap items-center gap-x-3 gap-y-1 text-[11px] text-muted">
                      {share.comicAuthor && <span>{share.comicAuthor}</span>}
                      <span className="inline-flex items-center gap-1">
                        <User className="h-3 w-3" />
                        {share.createdByName || share.createdBy || "未知创建人"}
                      </span>
                      <span>创建于 {formatTime(share.createdAt)}</span>
                    </div>
                  </div>

                  {/* Toggle + delete */}
                  <div className="flex shrink-0 items-center gap-2">
                    <button
                      type="button"
                      role="switch"
                      aria-checked={share.enabled}
                      aria-label={share.enabled ? "停用分享" : "启用分享"}
                      title={share.enabled ? "点击停用该链接" : "点击重新启用该链接"}
                      disabled={busy}
                      onClick={() => void handleToggle(share)}
                      className={`relative h-5 w-9 rounded-full transition-colors disabled:opacity-50 ${
                        share.enabled ? "bg-accent" : "bg-muted/30"
                      }`}
                    >
                      <span
                        className={`absolute left-0.5 top-0.5 h-4 w-4 rounded-full bg-white shadow transition-transform ${
                          share.enabled ? "translate-x-4" : "translate-x-0"
                        }`}
                      />
                    </button>
                    <button
                      type="button"
                      onClick={() => void handleDelete(share)}
                      disabled={busy}
                      aria-label="删除分享"
                      title="删除分享"
                      className="flex h-8 w-8 items-center justify-center rounded-lg border border-border text-muted transition-colors hover:border-red-400 hover:text-red-500 disabled:opacity-50"
                    >
                      {busy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Trash2 className="h-3.5 w-3.5" />}
                    </button>
                  </div>
                </div>

                {/* Link row */}
                <div className="mt-3 flex items-center gap-2">
                  <input
                    type="text"
                    readOnly
                    value={url}
                    onFocus={(e) => e.currentTarget.select()}
                    aria-label="分享链接"
                    className={`min-w-0 flex-1 rounded-lg border border-border bg-background px-2.5 py-1.5 font-mono text-[11px] text-foreground outline-none focus:border-accent/60 ${
                      active ? "" : "text-muted line-through decoration-muted/50"
                    }`}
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
                  {active && (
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
                  )}
                </div>

                {/* Meta row */}
                <div className="mt-2.5 flex flex-wrap items-center gap-x-3 gap-y-1.5 text-[11px] text-muted">
                  <span className="inline-flex items-center gap-1">
                    <Clock className="h-3 w-3" />
                    {share.expiresAt
                      ? `${state === "expired" ? "已于 " : ""}${formatTime(share.expiresAt)} 到期`
                      : "永久有效"}
                  </span>
                  <span className="inline-flex items-center gap-1">
                    <Eye className="h-3 w-3" />
                    {share.viewCount} 次浏览
                    {share.lastViewedAt ? ` · 最近 ${formatTime(share.lastViewedAt)}` : ""}
                  </span>
                  <button
                    type="button"
                    role="switch"
                    aria-checked={share.allowDownload}
                    aria-label={share.allowDownload ? "关闭该分享的下载" : "允许该分享下载"}
                    title={share.allowDownload ? "已允许下载，点击关闭" : "已禁止下载，点击允许"}
                    disabled={busy}
                    onClick={() => void handleToggleDownload(share)}
                    className={`inline-flex items-center gap-1 rounded-md border px-1.5 py-0.5 text-[11px] transition-colors disabled:opacity-50 ${
                      share.allowDownload
                        ? "border-accent/50 bg-accent/10 text-accent"
                        : "border-border text-muted hover:border-accent/50 hover:text-foreground"
                    }`}
                  >
                    <Download className="h-3 w-3" />
                    {share.allowDownload ? "允许下载" : "禁止下载"}
                  </button>
                  <label className="ml-auto inline-flex items-center gap-1.5">
                    <span className="sr-only">修改有效期</span>
                    <select
                      value=""
                      disabled={busy}
                      onChange={(e) => {
                        const raw = e.target.value;
                        if (raw === "") return;
                        void handleExpiry(share, Number(raw));
                      }}
                      className="rounded-lg border border-border bg-background px-2 py-1 text-[11px] text-muted outline-none transition-colors hover:border-accent hover:text-foreground focus:border-accent/60"
                    >
                      <option value="">调整有效期…</option>
                      <option value="0">设为永久有效</option>
                      <option value="1">延长为 1 天</option>
                      <option value="7">延长为 7 天</option>
                      <option value="30">延长为 30 天</option>
                    </select>
                  </label>
                </div>
              </li>
            );
          })}
        </ul>
      )}

      <p className="text-[11px] leading-relaxed text-muted">
        提示：删除或停用后，已经发出去的链接会立刻失效（打开显示「无法访问该分享」）；重新启用可恢复访问。
      </p>
    </div>
  );
}

export default ShareManagementPanel;
