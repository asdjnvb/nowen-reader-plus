"use client";

import { useMemo, useState, useEffect, useCallback } from "react";
import { createPortal } from "react-dom";
import {
  Library,
  Plus,
  Trash2,
  Edit,
  X,
  Check,
  AlertTriangle,
  RefreshCw,
  FolderOpen,
  BookOpen,
  Book,
  ToggleLeft,
  ToggleRight,
  ScanLine,
  MoreHorizontal,
  Search,
  Database,
  Activity,
  ShieldAlert,
  Copy,
  Layers,
  Lock,
} from "lucide-react";
import { useAuth } from "@/lib/auth-context";
import {
  fetchLibraries,
  updateLibrary,
  deleteLibrary,
  previewLibraryOwnership,
  reconcileLibraryOwnership,
  scanLibrary,
  type Library as LibraryType,
  type LibraryOwnershipPreview,
} from "@/api/libraries";
import { LibraryOrderCard } from "@/components/LibraryOrderCard";
import { LibraryFormDialog } from "@/components/library-form/LibraryFormDialog";

type NormalizedStatus = "scan-on" | "scan-off" | "access-public" | "access-private" | "last-scanned" | "last-unscanned" | "enabled" | "disabled";

const statusConfig: Record<NormalizedStatus, { label: string; className: string }> = {
  "scan-on": { label: "自动扫描", className: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-400 border border-emerald-500/20" },
  "scan-off": { label: "手动扫描", className: "bg-muted/30 text-muted border border-border/50" },
  "access-public": { label: "公开", className: "bg-sky-500/10 text-sky-600 dark:text-sky-400 border border-sky-500/20" },
  "access-private": { label: "私密", className: "bg-muted/30 text-muted border border-border/50" },
  "last-scanned": { label: "已扫描", className: "bg-accent/10 text-accent border border-accent/20" },
  "last-unscanned": { label: "未扫描", className: "bg-amber-500/10 text-amber-600 dark:text-amber-400 border border-amber-500/20" },
  enabled: { label: "启用", className: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-400 border border-emerald-500/20" },
  disabled: { label: "已禁用", className: "bg-rose-500/10 text-rose-600 dark:text-rose-400 border border-rose-500/20" },
};

function StatusChip({ status }: { status: NormalizedStatus }) {
  const config = statusConfig[status];
  return (
    <span className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-medium ${config.className}`}>
      {config.label}
    </span>
  );
}

function VaultCardShell({ active, disabled, className = "", children }: { active?: boolean; disabled?: boolean; className?: string; children: React.ReactNode }) {
  return (
    <div
      className={`group relative overflow-hidden rounded-[22px] border bg-card/80 shadow-sm transition-all hover:-translate-y-0.5 hover:shadow-lg ${
        active
          ? "border-accent/50 ring-1 ring-accent/20"
          : "border-border/70"
      } ${disabled ? "opacity-70" : ""} ${className}`}
    >
      <div className="pointer-events-none absolute inset-x-10 -top-24 h-44 rounded-full bg-accent/10 blur-3xl opacity-0 transition-opacity duration-300 group-hover:opacity-100" />
      {children}
    </div>
  );
}

function VaultMetric({ icon, label, value }: { icon: React.ReactNode; label: string; value: React.ReactNode }) {
  return (
    <div className="flex items-center gap-3 rounded-2xl border border-transparent bg-card/60 p-4">
      <div className="flex h-10 w-10 items-center justify-center rounded-xl bg-accent/10 text-accent">
        {icon}
      </div>
      <div>
        <div className="text-xs text-muted">{label}</div>
        <div className="text-xl font-semibold tracking-tight text-foreground">{value}</div>
      </div>
    </div>
  );
}

function InlineButton({ variant = "ghost", className = "", ...props }: React.ButtonHTMLAttributes<HTMLButtonElement> & { variant?: "ghost" | "soft" | "primary" | "danger" }) {
  const base = "inline-flex items-center gap-2 rounded-xl px-3 py-2 text-sm transition-colors disabled:opacity-50";
  const map = {
    ghost: "text-muted hover:bg-card-hover hover:text-foreground",
    soft: "bg-accent/10 text-accent hover:bg-accent/20",
    primary: "bg-accent text-white hover:bg-accent-hover",
    danger: "bg-rose-500/10 text-rose-600 dark:text-rose-400 hover:bg-rose-500/20",
  } as const;
  return <button className={`${base} ${map[variant]} ${className}`} {...props} />;
}

function MoreMenu({ children }: { children: React.ReactNode }) {
  return (
    <div className="absolute right-3 top-3 z-20">
      <div className="relative">
        {children}
      </div>
    </div>
  );
}

type LibraryTypeKey = "comic" | "novel" | "mixed" | "default";

const typePalette: Record<LibraryTypeKey, {
  iconWrap: string;
  accentText: string;
  tag: string;
  glow: string;
}> = {
  comic: {
    iconWrap: "bg-gradient-to-br from-indigo-500/10 to-violet-500/10 text-indigo-600 dark:text-indigo-400",
    accentText: "text-indigo-600 dark:text-indigo-400",
    tag: "bg-indigo-500/10 text-indigo-600 dark:text-indigo-400",
    glow: "group-hover:shadow-indigo-500/10",
  },
  novel: {
    iconWrap: "bg-gradient-to-br from-amber-500/10 to-stone-500/10 text-amber-600 dark:text-amber-400",
    accentText: "text-amber-600 dark:text-amber-400",
    tag: "bg-amber-500/10 text-amber-600 dark:text-amber-400",
    glow: "group-hover:shadow-amber-500/10",
  },
  mixed: {
    iconWrap: "bg-gradient-to-br from-muted/10 to-sky-500/10 text-muted",
    accentText: "text-foreground",
    tag: "bg-muted/20 text-muted",
    glow: "group-hover:shadow-muted/10",
  },
  default: {
    iconWrap: "bg-gradient-to-br from-muted/10 to-blue-500/10 text-muted",
    accentText: "text-foreground",
    tag: "bg-muted/20 text-muted",
    glow: "group-hover:shadow-muted/10",
  },
};

function useTypePalette(type: string) {
  const key: LibraryTypeKey = type in typePalette ? (type as LibraryTypeKey) : "default";
  return typePalette[key];
}

export function LibraryManagementPanel() {
  const { user: currentUser } = useAuth();
  const [libraries, setLibraries] = useState<LibraryType[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [success, setSuccess] = useState("");
  const [searchQuery, setSearchQuery] = useState("");

  const [formOpen, setFormOpen] = useState(false);
  const [formMode, setFormMode] = useState<"create" | "edit">("create");
  const [editingLib, setEditingLib] = useState<LibraryType | null>(null);

  const [scanningId, setScanningId] = useState<string | null>(null);
  const [deletingTarget, setDeletingTarget] = useState<LibraryType | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [openMenuId, setOpenMenuId] = useState<string | null>(null);
  const [ownershipPreview, setOwnershipPreview] = useState<LibraryOwnershipPreview | null>(null);
  const [reconcilingOwnership, setReconcilingOwnership] = useState(false);
  const [rootOwnerSelections, setRootOwnerSelections] = useState<Record<string, string>>({});

  const showMessage = useCallback((msg: string, isError = false) => {
    if (isError) {
      setError(msg);
      setSuccess("");
    } else {
      setSuccess(msg);
      setError("");
    }
    setTimeout(() => {
      setError("");
      setSuccess("");
    }, 4000);
  }, []);

  const fetchLibraryList = useCallback(async () => {
    try {
      setLoading(true);
      const data = await fetchLibraries();
      setLibraries(data);
    } catch {
      showMessage("获取书库列表失败", true);
    } finally {
      setLoading(false);
    }
  }, [showMessage]);

  const fetchOwnershipPreview = useCallback(async () => {
    try {
      setOwnershipPreview(await previewLibraryOwnership());
    } catch {
      setOwnershipPreview(null);
    }
  }, []);

  useEffect(() => {
    fetchLibraryList();
    fetchOwnershipPreview();
  }, [fetchLibraryList, fetchOwnershipPreview]);

  useEffect(() => {
    if (!openMenuId) return;
    const close = () => setOpenMenuId(null);
    window.addEventListener("click", close);
    return () => window.removeEventListener("click", close);
  }, [openMenuId]);

  const openCreateForm = () => {
    setEditingLib(null);
    setFormMode("create");
    setFormOpen(true);
  };

  const openEditForm = (lib: LibraryType) => {
    setOpenMenuId(null);
    setEditingLib(lib);
    setFormMode("edit");
    setFormOpen(true);
  };

  const filteredLibraries = useMemo(() => {
    if (!searchQuery.trim()) return libraries;
    const q = searchQuery.toLowerCase();
    return libraries.filter(
      (item) =>
        item.name.toLowerCase().includes(q) ||
        item.type.toLowerCase().includes(q) ||
        item.rootPath.toLowerCase().includes(q) ||
        (item.rootPaths && item.rootPaths.some(p => p.toLowerCase().includes(q)))
    );
  }, [libraries, searchQuery]);

  const summary = useMemo(() => {
    return {
      total: libraries.length,
      works: libraries.reduce((sum, item) => sum + (item.shelfCount ?? item.comicCount ?? 0), 0),
      content: libraries.reduce((sum, item) => sum + (item.comicCount ?? 0), 0),
      scanEnabledCount: libraries.filter((item) => item.scanEnabled).length,
      alerts: libraries.filter((item) => !item.enabled || !item.lastScanAt).length,
    };
  }, [libraries]);

  const rootConflictGroups = useMemo(() => {
    const grouped = new Map<string, Map<string, string>>();
    for (const conflict of ownershipPreview?.rootConflicts || []) {
      const options = grouped.get(conflict.path) || new Map<string, string>();
      options.set(conflict.libraryId, conflict.libraryName);
      options.set(conflict.otherLibraryId, conflict.otherLibraryName);
      grouped.set(conflict.path, options);
    }
    return Array.from(grouped, ([path, options]) => ({
      path,
      options: Array.from(options, ([id, name]) => ({ id, name })),
    }));
  }, [ownershipPreview]);

  const toggleEnabled = async (id: string, enabled: boolean) => {
    try {
      await updateLibrary(id, { enabled: !enabled });
      showMessage(enabled ? "书库已禁用" : "书库已启用");
      fetchLibraryList();
      fetchOwnershipPreview();
    } catch (err) {
      showMessage(err instanceof Error ? err.message : "更新失败", true);
    }
  };

  const handleScan = async (id: string) => {
    try {
      setScanningId(id);
      const result = await scanLibrary(id);
      showMessage(`扫描完成，新增 ${result.added} 个内容，清理 ${result.removed} 个旧记录`);
      fetchLibraryList();
      fetchOwnershipPreview();
    } catch (err) {
      showMessage(err instanceof Error ? err.message : "扫描失败", true);
    } finally {
      setScanningId(null);
    }
  };

  const handleDelete = async () => {
    if (!deletingTarget) return;
    try {
      setDeleting(true);
      await deleteLibrary(deletingTarget.id);
      showMessage("书库已从管理中心移除");
      setDeletingTarget(null);
      fetchLibraryList();
      fetchOwnershipPreview();
    } catch (err) {
      showMessage(err instanceof Error ? err.message : "删除失败", true);
    } finally {
      setDeleting(false);
    }
  };

  const handleReconcileOwnership = async () => {
    if (!ownershipPreview) return;
    const conflictPaths = rootConflictGroups.map((conflict) => conflict.path);
    const unresolvedPath = conflictPaths.find((path) => !rootOwnerSelections[path]);
    if (unresolvedPath) {
      showMessage("请先为每个重复根目录选择保留的书库", true);
      return;
    }
    if (!ownershipPreview.canReconcile && conflictPaths.length === 0) return;
    const confirmed = window.confirm(
      conflictPaths.length > 0
        ? `将按所选书库归属合并重复目录中的记录。完成后仍需修改其他书库的重复路径，原始文件不会被删除。是否继续？`
        : `将修复 ${ownershipPreview.issueCount} 个归属问题，并合并 ${ownershipPreview.duplicateRows} 条重复记录。原始文件不会被删除，是否继续？`
    );
    if (!confirmed) return;
    try {
      setReconcilingOwnership(true);
      const result = await reconcileLibraryOwnership(rootOwnerSelections);
      showMessage(
        conflictPaths.length > 0
          ? `记录合并完成，请继续修改重复书库路径；本次处理 ${result.reconciled} 项`
          : `归属修复完成：处理 ${result.reconciled} 项，合并 ${result.mergedRows} 条重复记录`
      );
      await Promise.all([fetchLibraryList(), fetchOwnershipPreview()]);
    } catch (err) {
      showMessage(err instanceof Error ? err.message : "归属修复失败", true);
    } finally {
      setReconcilingOwnership(false);
    }
  };

  const getTypeIcon = (type: string) => {
    switch (type) {
      case "comic":
        return <Book className="h-5 w-5" />;
      case "novel":
        return <BookOpen className="h-5 w-5" />;
      case "mixed":
        return <Library className="h-5 w-5" />;
      default:
        return <Library className="h-5 w-5" />;
    }
  };

  const formatDate = (date: string | null) => {
    if (!date) return "未扫描";
    try { return new Date(date).toLocaleString("zh-CN"); } catch { return date; }
  };

  const getTypeName = (type: string) => {
    switch (type) {
      case "comic":
        return "漫画";
      case "novel":
        return "小说";
      case "mixed":
        return "混合";
      default:
        return type;
    }
  };

  const getStatuses = (lib: LibraryType): NormalizedStatus[] => {
    const statuses: NormalizedStatus[] = [];
    statuses.push(lib.scanEnabled ? "scan-on" : "scan-off");
    statuses.push((lib.defaultAccess || "private") === "public" ? "access-public" : "access-private");
    statuses.push(lib.lastScanAt ? "last-scanned" : "last-unscanned");
    statuses.push(lib.enabled ? "enabled" : "disabled");
    return statuses;
  };

  if (!currentUser || currentUser.role !== "admin") {
    return (
      <div className="flex items-center justify-center h-64">
        <p className="text-muted">需要管理员权限</p>
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <VaultCardShell>
        <div className="relative rounded-[20px] bg-gradient-to-br from-accent/5 to-accent/10 p-5 sm:p-7">
          <div className="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
            <div>
              <div className="flex items-center gap-2 text-xs font-medium text-accent">
                <Library className="h-4 w-4" />
                Library Vault
              </div>
              <h2 className="mt-2 text-2xl font-bold text-foreground">书库管理</h2>
              <p className="mt-1 max-w-xl text-sm text-muted">
                管理你的私人藏书空间、扫描规则与访问权限，保持书库整洁有序。
              </p>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <div className="relative">
                <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted" />
                <input
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  placeholder="搜索书库名称、类型、路径"
                  className="w-56 rounded-xl border border-border bg-card/80 py-2 pl-9 pr-3 text-sm text-foreground shadow-sm placeholder:text-muted focus:border-accent/50 focus:outline-none focus:ring-2 focus:ring-accent/20"
                />
              </div>
              <InlineButton variant="ghost" onClick={() => { fetchLibraryList(); fetchOwnershipPreview(); }}>
                <RefreshCw className="h-4 w-4" /> 刷新
              </InlineButton>
              <InlineButton variant="soft" onClick={openCreateForm}>
                <Plus className="h-4 w-4" /> 创建书库
              </InlineButton>
            </div>
          </div>

          <div className="mt-5 grid grid-cols-2 gap-3 sm:grid-cols-4 lg:grid-cols-4">
            <VaultMetric icon={<Database className="h-4 w-4" />} label="书库数量" value={summary.total} />
            <VaultMetric icon={<BookOpen className="h-4 w-4" />} label="作品 / 文件" value={`${summary.works} / ${summary.content}`} />
            <VaultMetric icon={<Activity className="h-4 w-4" />} label="自动扫描" value={`${summary.scanEnabledCount} 个开启`} />
            <VaultMetric icon={<ShieldAlert className="h-4 w-4" />} label="待关注" value={`${summary.alerts} 项`} />
          </div>
        </div>
      </VaultCardShell>

      {error && (
        <div className="flex items-center gap-2 rounded-2xl border border-rose-500/20 bg-rose-500/10 p-4 text-rose-600 dark:text-rose-400">
          <AlertTriangle className="h-4 w-4" />
          {error}
        </div>
      )}
      {success && (
        <div className="flex items-center gap-2 rounded-2xl border border-emerald-500/20 bg-emerald-500/10 p-4 text-emerald-600 dark:text-emerald-400">
          <Check className="h-4 w-4" />
          {success}
        </div>
      )}

      {ownershipPreview && ownershipPreview.rootConflicts.length > 0 && (
        <div className="flex items-start gap-3 rounded-2xl border border-rose-500/20 bg-rose-500/10 p-4 text-rose-700 dark:text-rose-300">
          <ShieldAlert className="mt-0.5 h-4 w-4 flex-shrink-0" />
          <div className="min-w-0 flex-1 text-sm">
            <div className="font-medium">检测到重复书库根目录，相关目录已暂停扫描</div>
            {rootConflictGroups.map((conflict) => (
              <div key={conflict.path} className="mt-2 flex flex-col gap-2 sm:flex-row sm:items-center">
                <span className="min-w-0 flex-1 truncate text-xs opacity-80">{conflict.path}</span>
                <select
                  value={rootOwnerSelections[conflict.path] || ""}
                  onChange={(event) => setRootOwnerSelections((current) => ({
                    ...current,
                    [conflict.path]: event.target.value,
                  }))}
                  className="rounded-lg border border-rose-500/20 bg-card px-2 py-1.5 text-xs text-foreground"
                >
                  <option value="">选择保留书库</option>
                  {conflict.options.map((option) => (
                    <option key={option.id} value={option.id}>{option.name}</option>
                  ))}
                </select>
              </div>
            ))}
            <div className="mt-3">
              <InlineButton variant="danger" onClick={handleReconcileOwnership} disabled={reconcilingOwnership}>
                {reconcilingOwnership ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Check className="h-4 w-4" />}
                {reconcilingOwnership ? "合并中..." : "按所选书库合并记录"}
              </InlineButton>
            </div>
          </div>
        </div>
      )}

      {ownershipPreview && ownershipPreview.issueCount > 0 && (
        <div className="flex flex-col gap-3 rounded-2xl border border-amber-500/20 bg-amber-500/10 p-4 text-amber-800 dark:text-amber-300 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex min-w-0 items-start gap-3">
            <AlertTriangle className="mt-0.5 h-4 w-4 flex-shrink-0" />
            <div className="text-sm">
              <div className="font-medium">发现 {ownershipPreview.issueCount} 个文件归属问题</div>
              <div className="mt-0.5 text-xs opacity-80">其中 {ownershipPreview.duplicateRows} 条为同一物理文件的重复记录。</div>
            </div>
          </div>
          <InlineButton
            variant="soft"
            onClick={handleReconcileOwnership}
            disabled={!ownershipPreview.canReconcile || reconcilingOwnership || ownershipPreview.rootConflicts.length > 0}
          >
            {reconcilingOwnership ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Check className="h-4 w-4" />}
            {reconcilingOwnership ? "修复中..." : "修复归属"}
          </InlineButton>
        </div>
      )}

      <LibraryOrderCard
        libraries={libraries}
        onReordered={setLibraries}
        onError={(msg) => showMessage(msg, true)}
      />

      {loading ? (
        <div className="grid grid-cols-1 gap-4 xl:grid-cols-2">
          {Array.from({ length: 4 }).map((_, index) => (
            <div key={index} className="h-48 animate-pulse rounded-[20px] border border-border/70 bg-card/70" />
          ))}
        </div>
      ) : filteredLibraries.length === 0 ? (
        <VaultCardShell>
          <div className="flex flex-col items-center justify-center px-6 py-16 text-center">
            <div className="mb-4 flex h-14 w-14 items-center justify-center rounded-2xl bg-accent/10 text-accent">
              <Library className="h-6 w-6" />
            </div>
            <h3 className="text-lg font-semibold text-foreground">还没有书库</h3>
            <p className="mt-1 max-w-md text-sm text-muted">创建第一个书库，把漫画、小说或混合内容集中到专属藏书空间。</p>
            <div className="mt-5">
              <InlineButton variant="soft" onClick={openCreateForm}>
                <Plus className="h-4 w-4" /> 创建第一个书库
              </InlineButton>
            </div>
          </div>
        </VaultCardShell>
      ) : (
        <div className="grid grid-cols-1 gap-4 xl:grid-cols-2">
          {filteredLibraries.map((lib) => {
            const statuses = getStatuses(lib);
            return (
              <VaultCardShell key={lib.id} active={editingLib?.id === lib.id} disabled={!lib.enabled} className={useTypePalette(lib.type).glow}>
                <MoreMenu>
                  <button
                    type="button"
                    aria-label="更多选项"
                    title="更多选项"
                    className="flex h-9 w-9 items-center justify-center rounded-xl bg-card/90 text-muted shadow-sm ring-1 ring-border transition-colors hover:text-foreground"
                    onClick={(e) => {
                      e.stopPropagation();
                      setOpenMenuId((prev) => (prev === lib.id ? null : lib.id));
                    }}
                  >
                    <MoreHorizontal className="h-4 w-4" />
                  </button>
                  {openMenuId === lib.id && (
                    <div className="absolute right-0 top-11 z-30 w-48 overflow-hidden rounded-xl border border-border bg-card p-1 shadow-xl">
                      <button
                        className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-left text-sm text-muted hover:bg-card-hover hover:text-foreground"
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenMenuId(null);
                          handleScan(lib.id);
                        }}
                      >
                        <ScanLine className="h-4 w-4" /> 立即扫描
                      </button>
                      <button
                        className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-left text-sm text-muted hover:bg-card-hover hover:text-foreground"
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenMenuId(null);
                          const paths = lib.rootPaths && lib.rootPaths.length > 0 ? lib.rootPaths : [lib.rootPath];
                          navigator.clipboard.writeText(paths.join("\n"));
                          showMessage("已复制书库路径");
                        }}
                      >
                        <Copy className="h-4 w-4" /> 复制路径
                      </button>
                      <button
                        className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-left text-sm text-muted hover:bg-card-hover hover:text-foreground"
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenMenuId(null);
                          toggleEnabled(lib.id, lib.enabled);
                        }}
                      >
                        {lib.enabled ? <ToggleLeft className="h-4 w-4" /> : <ToggleRight className="h-4 w-4" />}
                        {lib.enabled ? "禁用书库" : "启用书库"}
                      </button>
                      <button
                        className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-left text-sm text-muted hover:bg-card-hover hover:text-foreground"
                        onClick={(e) => {
                          e.stopPropagation();
                          openEditForm(lib);
                        }}
                      >
                        <Edit className="h-4 w-4" /> 编辑书库
                      </button>
                      <div className="my-1 h-px bg-border" />
                      <button
                        className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-left text-sm text-rose-600 dark:text-rose-400 hover:bg-rose-500/10"
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenMenuId(null);
                          setDeletingTarget(lib);
                        }}
                      >
                        <Trash2 className="h-4 w-4" /> 删除书库
                      </button>
                    </div>
                  )}
                </MoreMenu>

                <div className="p-5 sm:p-6">
                  <div className="flex flex-wrap items-start gap-4 pr-10">
                    <div className={`flex h-12 w-12 items-center justify-center rounded-2xl ${useTypePalette(lib.type).iconWrap}`}>
                      {getTypeIcon(lib.type)}
                    </div>
                    <div className="min-w-0 flex-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <h3 className={`truncate text-lg font-semibold ${useTypePalette(lib.type).accentText}`}>{lib.name}</h3>
                        <span className={`rounded-full px-2.5 py-0.5 text-xs font-medium ${useTypePalette(lib.type).tag}`}>
                          {getTypeName(lib.type)}
                        </span>
                        {lib.type === "comic" && lib.layout !== "calibre" && (
                          <span className="inline-flex items-center gap-1 rounded-full border border-border/60 bg-background/70 px-2.5 py-0.5 text-xs font-medium text-muted">
                            <Layers className="h-3 w-3 text-accent" />
                            作品深度 {lib.seriesDepth ?? 1}
                          </span>
                        )}
                        {lib.layout === "calibre" && (
                          <span className="inline-flex items-center gap-1 rounded-full border border-indigo-500/30 bg-indigo-500/10 px-2.5 py-0.5 text-xs font-medium text-indigo-600 dark:text-indigo-400">
                            <Book className="h-3 w-3" />
                            Calibre 目录
                          </span>
                        )}
                        {lib.namingRule?.enabled && (
                          <span className="inline-flex items-center gap-1 rounded-full border border-accent/30 bg-accent/10 px-2.5 py-0.5 text-xs font-medium text-accent">
                            命名规则
                          </span>
                        )}
                        {lib.skipScrape && (
                          <span className="inline-flex items-center gap-1 rounded-full border border-border/60 bg-muted/20 px-2.5 py-0.5 text-xs font-medium text-muted">
                            跳过刮削
                          </span>
                        )}
                        {lib.locked && (
                          <span className="inline-flex items-center gap-1 rounded-full border border-amber-500/30 bg-amber-500/10 px-2.5 py-0.5 text-xs font-medium text-amber-600 dark:text-amber-400">
                            <Lock className="h-3 w-3" />
                            已锁定（只读）
                          </span>
                        )}
                      </div>
                      <div className="mt-1 text-sm text-slate-500">
                        {(lib.rootPaths && lib.rootPaths.length > 0 ? lib.rootPaths : [lib.rootPath]).map((path, index) => (
                          <div key={index} className="truncate">
                            <span className="inline-flex items-center gap-1">
                              <FolderOpen className="h-3.5 w-3.5 flex-shrink-0" />
                              <span className="truncate">{path}</span>
                            </span>
                          </div>
                        ))}
                      </div>
                    </div>
                  </div>

                  <div className="mt-4 flex flex-wrap gap-2">
                    {statuses.map((status) => (
                      <StatusChip key={status} status={status} />
                    ))}
                  </div>

                  <div className="mt-5 grid grid-cols-2 gap-x-6 gap-y-3 text-sm text-muted sm:grid-cols-4">
                    <div className="space-y-0.5">
                      <div className="text-[11px] uppercase tracking-wide text-muted/70">作品数</div>
                      <div className="text-base font-semibold text-foreground">{lib.shelfCount ?? lib.comicCount ?? 0}</div>
                    </div>
                    <div className="space-y-0.5">
                      <div className="text-[11px] uppercase tracking-wide text-muted/70">可读文件数</div>
                      <div className="text-base font-semibold text-foreground">{lib.comicCount ?? 0}</div>
                    </div>
                    <div className="space-y-0.5">
                      <div className="text-[11px] uppercase tracking-wide text-muted/70">上次扫描</div>
                      <div className="font-medium text-foreground">{formatDate(lib.lastScanAt)}</div>
                    </div>
                    <div className="space-y-0.5">
                      <div className="text-[11px] uppercase tracking-wide text-muted/70">上次新增</div>
                      <div className="text-base font-semibold text-foreground">{lib.lastScanAdded ?? 0}</div>
                    </div>
                  </div>

                  <div className="mt-5 flex flex-wrap items-center gap-2">
                    <InlineButton variant="primary" onClick={() => handleScan(lib.id)} disabled={scanningId === lib.id}>
                      {scanningId === lib.id ? <RefreshCw className="h-4 w-4 animate-spin" /> : <ScanLine className="h-4 w-4" />}
                      立即扫描
                    </InlineButton>
                    <InlineButton variant="ghost" onClick={() => openEditForm(lib)}>
                      <Edit className="h-4 w-4" /> 编辑
                    </InlineButton>
                  </div>
                </div>
              </VaultCardShell>
            );
          })}
        </div>
      )}

      <LibraryFormDialog
        open={formOpen}
        mode={formMode}
        library={editingLib}
        onClose={() => setFormOpen(false)}
        onSaved={(message, isError) => {
          showMessage(message, isError);
          fetchLibraryList();
          fetchOwnershipPreview();
        }}
      />

      {deletingTarget && createPortal(
        <div className="fixed inset-0 z-[80] flex items-center justify-center">
          <div className="absolute inset-0 bg-black/50 backdrop-blur-sm" onClick={() => { if (!deleting) setDeletingTarget(null); }} />
          <div className="relative mx-4 w-full max-w-md overflow-hidden rounded-2xl border border-border bg-card shadow-2xl">
            <div className="flex items-center justify-between border-b border-border px-5 py-4">
              <h3 className="text-base font-semibold text-foreground">删除书库？</h3>
              <button
                disabled={deleting}
                onClick={() => setDeletingTarget(null)}
                className="rounded-lg p-1.5 text-muted hover:text-foreground"
              >
                <X className="h-4 w-4" />
              </button>
            </div>
            <div className="space-y-3 px-5 py-4 text-sm text-muted">
              <p>
                即将从管理中心移除 <span className="font-semibold text-foreground">{deletingTarget.name}</span>。
              </p>
              <p>
                该操作仅移除书库记录，不会删除本地文件。若需彻底清理，请在服务器文件系统中手动处理。
              </p>
            </div>
            <div className="flex items-center justify-end gap-2 border-t border-border px-5 py-4">
              <InlineButton variant="ghost" disabled={deleting} onClick={() => setDeletingTarget(null)}>取消</InlineButton>
              <InlineButton variant="danger" disabled={deleting} onClick={handleDelete}>
                {deleting ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Trash2 className="h-4 w-4" />}
                确认删除
              </InlineButton>
            </div>
          </div>
        </div>,
        document.body
      )}
    </div>
  );
}
