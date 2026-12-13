"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import {
  AlertTriangle,
  Book,
  BookOpen,
  Check,
  FolderOpen,
  Globe,
  Layers,
  Library,
  Lock,
  Plus,
  RefreshCw,
  Save,
  ScanLine,
  SearchX,
  Sparkles,
  X,
} from "lucide-react";
import ModalDialog from "@/components/ModalDialog";
import { FolderBrowser } from "@/components/FolderBrowser";
import {
  createLibrary,
  previewLibrarySeriesLayout,
  scanLibrary,
  updateLibrary,
  LibraryApiError,
  type Library as LibraryType,
  type LibraryNamingRule,
  type SeriesLayoutLockConflict,
  type SeriesLayoutPreview,
} from "@/api/libraries";
import {
  SERIES_DEPTH_OPTIONS,
  SeriesLayoutPreviewCard,
  getSeriesDepthExample,
  getSeriesDepthOptionLabel,
} from "./SeriesLayoutPreview";

type FormMode = "create" | "edit";
type LibraryTypeValue = "comic" | "novel" | "mixed";

const EMPTY_NAMING_RULE: LibraryNamingRule = {
  enabled: false,
  stripPrefixRegex: "",
  stripSuffixRegex: "",
  translateTitle: false,
};

const TYPE_OPTIONS: {
  value: LibraryTypeValue;
  label: string;
  desc: string;
  icon: typeof Book;
}[] = [
  { value: "comic", label: "漫画", desc: "压缩包 / 图片目录，按作品聚合", icon: Book },
  { value: "novel", label: "小说", desc: "epub / txt，单文件即作品", icon: BookOpen },
  { value: "mixed", label: "混合", desc: "漫画与小说混放在同一书库", icon: Library },
];

function InlineBtn({
  variant = "ghost",
  className = "",
  ...props
}: React.ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: "ghost" | "soft" | "primary" | "danger";
}) {
  const base =
    "inline-flex items-center justify-center gap-2 rounded-xl px-3 py-2 text-sm transition-colors disabled:pointer-events-none disabled:opacity-50";
  const map = {
    ghost: "text-muted hover:bg-card-hover hover:text-foreground",
    soft: "bg-accent/10 text-accent hover:bg-accent/20",
    primary: "bg-accent text-white hover:bg-accent-hover",
    danger: "bg-rose-500/10 text-rose-600 dark:text-rose-400 hover:bg-rose-500/20",
  } as const;
  return <button className={`${base} ${map[variant]} ${className}`} {...props} />;
}

function Section({
  title,
  desc,
  icon,
  children,
}: {
  title: string;
  desc?: string;
  icon: React.ReactNode;
  children: React.ReactNode;
}) {
  return (
    <section className="rounded-2xl border border-border/70 bg-background/40 p-4 sm:p-5">
      <div className="flex items-start gap-3">
        <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
          {icon}
        </div>
        <div className="min-w-0">
          <h4 className="text-sm font-semibold text-foreground">{title}</h4>
          {desc && <p className="mt-0.5 text-xs leading-relaxed text-muted">{desc}</p>}
        </div>
      </div>
      <div className="mt-4 space-y-4">{children}</div>
    </section>
  );
}

function SwitchRow({
  label,
  desc,
  checked,
  onChange,
  icon,
}: {
  label: string;
  desc: string;
  checked: boolean;
  onChange: (next: boolean) => void;
  icon?: React.ReactNode;
}) {
  return (
    <div className="flex items-center justify-between gap-4 rounded-xl border border-border/60 bg-card/60 px-3.5 py-3">
      <div className="flex min-w-0 items-start gap-2.5">
        {icon && <span className="mt-0.5 text-muted">{icon}</span>}
        <div className="min-w-0">
          <div className="text-sm font-medium text-foreground">{label}</div>
          <p className="mt-0.5 text-xs leading-relaxed text-muted">{desc}</p>
        </div>
      </div>
      <button
        type="button"
        role="switch"
        aria-checked={checked}
        aria-label={label}
        onClick={() => onChange(!checked)}
        className={`relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition-colors ${
          checked ? "bg-accent" : "bg-border"
        }`}
      >
        <span
          className={`inline-block h-4.5 w-4.5 transform rounded-full bg-white shadow transition-transform ${
            checked ? "translate-x-[22px]" : "translate-x-[3px]"
          }`}
          style={{ height: 18, width: 18 }}
        />
      </button>
    </div>
  );
}

function PathEditor({
  paths,
  onChange,
  onBrowse,
}: {
  paths: string[];
  onChange: (paths: string[]) => void;
  onBrowse: () => void;
}) {
  const update = (index: number, value: string) => {
    const next = [...paths];
    next[index] = value;
    onChange(next);
  };

  return (
    <div className="space-y-2.5">
      <div className="flex flex-wrap items-center gap-2">
        <InlineBtn variant="soft" type="button" onClick={onBrowse}>
          <FolderOpen className="h-4 w-4" /> 浏览目录
        </InlineBtn>
        <InlineBtn type="button" onClick={() => onChange([...paths, ""])}>
          <Plus className="h-4 w-4" /> 手动添加
        </InlineBtn>
        <span className="text-xs text-muted">可以添加多个根目录，书库会合并扫描</span>
      </div>

      {paths.length === 0 ? (
        <div className="rounded-xl border border-dashed border-border/80 bg-card/40 px-4 py-6 text-center text-xs text-muted">
          还没有目录。点击“浏览目录”选择，或手动输入路径。
        </div>
      ) : (
        <div className="space-y-2">
          {paths.map((path, index) => (
            <div key={index} className="flex items-center gap-2">
              <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-lg bg-muted/30 text-[11px] font-medium text-muted">
                {index + 1}
              </span>
              <input
                type="text"
                value={path}
                onChange={(e) => update(index, e.target.value)}
                placeholder="例如：/mnt/comics 或 D:\\Comics"
                className="min-w-0 flex-1 rounded-xl border border-border bg-card px-3 py-2.5 text-sm text-foreground shadow-sm placeholder:text-muted focus:border-accent/50 focus:outline-none focus:ring-2 focus:ring-accent/20"
              />
              <InlineBtn
                type="button"
                aria-label="移除目录"
                onClick={() => onChange(paths.filter((_, i) => i !== index))}
              >
                <X className="h-4 w-4" />
              </InlineBtn>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

function TypePicker({
  value,
  onChange,
}: {
  value: LibraryTypeValue;
  onChange: (next: LibraryTypeValue) => void;
}) {
  return (
    <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-3">
      {TYPE_OPTIONS.map((option) => {
        const active = option.value === value;
        const Icon = option.icon;
        return (
          <button
            key={option.value}
            type="button"
            onClick={() => onChange(option.value)}
            aria-pressed={active}
            className={`flex items-start gap-2.5 rounded-xl border p-3 text-left transition-all ${
              active
                ? "border-accent/60 bg-accent/10 ring-1 ring-accent/30"
                : "border-border/70 bg-card/60 hover:border-accent/30 hover:bg-card"
            }`}
          >
            <span
              className={`mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-lg ${
                active ? "bg-accent/15 text-accent" : "bg-muted/20 text-muted"
              }`}
            >
              <Icon className="h-4 w-4" />
            </span>
            <span className="min-w-0">
              <span className="flex items-center gap-1.5 text-sm font-medium text-foreground">
                {option.label}
                {active && <Check className="h-3.5 w-3.5 text-accent" />}
              </span>
              <span className="mt-0.5 block text-[11px] leading-relaxed text-muted">{option.desc}</span>
            </span>
          </button>
        );
      })}
    </div>
  );
}

function AccessPicker({
  value,
  onChange,
}: {
  value: "public" | "private";
  onChange: (next: "public" | "private") => void;
}) {
  const options: { value: "public" | "private"; label: string; desc: string; icon: React.ReactNode }[] = [
    {
      value: "private",
      label: "私密",
      desc: "仅管理员与单独授权的用户可查看",
      icon: <Lock className="h-4 w-4" />,
    },
    {
      value: "public",
      label: "公开",
      desc: "所有已登录用户都可查看，无需单独勾选权限",
      icon: <Globe className="h-4 w-4" />,
    },
  ];
  return (
    <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2">
      {options.map((option) => {
        const active = option.value === value;
        return (
          <button
            key={option.value}
            type="button"
            onClick={() => onChange(option.value)}
            aria-pressed={active}
            className={`flex items-start gap-2.5 rounded-xl border p-3 text-left transition-all ${
              active
                ? "border-accent/60 bg-accent/10 ring-1 ring-accent/30"
                : "border-border/70 bg-card/60 hover:border-accent/30 hover:bg-card"
            }`}
          >
            <span
              className={`mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-lg ${
                active ? "bg-accent/15 text-accent" : "bg-muted/20 text-muted"
              }`}
            >
              {option.icon}
            </span>
            <span className="min-w-0">
              <span className="flex items-center gap-1.5 text-sm font-medium text-foreground">
                {option.label}
                {active && <Check className="h-3.5 w-3.5 text-accent" />}
              </span>
              <span className="mt-0.5 block text-[11px] leading-relaxed text-muted">{option.desc}</span>
            </span>
          </button>
        );
      })}
    </div>
  );
}

export function LibraryFormDialog({
  open,
  mode,
  library,
  onClose,
  onSaved,
}: {
  open: boolean;
  mode: FormMode;
  library?: LibraryType | null;
  onClose: () => void;
  /** 保存成功后由父组件弹出提示并刷新列表；isError 用于「已保存但扫描失败」这类提醒。 */
  onSaved: (message: string, isError?: boolean) => void;
}) {
  const isEdit = mode === "edit" && Boolean(library);
  const legacyCalibre = isEdit && library?.layout === "calibre";

  const [name, setName] = useState("");
  const [type, setType] = useState<LibraryTypeValue>("comic");
  const [rootPaths, setRootPaths] = useState<string[]>([]);
  const [locked, setLocked] = useState(false);
  const [scanEnabled, setScanEnabled] = useState(true);
  const [enabled, setEnabled] = useState(true);
  const [seriesDepth, setSeriesDepth] = useState<number>(1);
  const [defaultAccess, setDefaultAccess] = useState<"public" | "private">("private");
  const [namingEnabled, setNamingEnabled] = useState(false);
  const [skipScrape, setSkipScrape] = useState(false);

  const [error, setError] = useState("");
  const [busy, setBusy] = useState<"" | "saving" | "scanning">("");
  const [browseOpen, setBrowseOpen] = useState(false);
  const [portalHost, setPortalHost] = useState<HTMLDivElement | null>(null);

  const [preview, setPreview] = useState<SeriesLayoutPreview | null>(null);
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState("");
  const [saveLockConflicts, setSaveLockConflicts] = useState<SeriesLayoutLockConflict[]>([]);
  const [previewNonce, setPreviewNonce] = useState(0);

  // 每次打开时按模式重置表单
  useEffect(() => {
    if (!open) return;
    setError("");
    setBusy("");
    setBrowseOpen(false);
    setPreview(null);
    setPreviewError("");
    setSaveLockConflicts([]);
    if (isEdit && library) {
      setName(library.name);
      setType(library.type);
      setRootPaths(library.rootPaths && library.rootPaths.length > 0 ? [...library.rootPaths] : [library.rootPath]);
      setLocked(library.locked ?? false);
      setScanEnabled(library.scanEnabled);
      setEnabled(library.enabled);
      setSeriesDepth(library.type === "comic" ? library.seriesDepth ?? 1 : 1);
      setDefaultAccess(library.defaultAccess || "private");
      setNamingEnabled(Boolean(library.namingRule?.enabled));
      setSkipScrape(Boolean(library.skipScrape));
    } else {
      setName("");
      setType("comic");
      setRootPaths([]);
      setLocked(false);
      setScanEnabled(true);
      setEnabled(true);
      setSeriesDepth(1);
      setDefaultAccess("private");
      setNamingEnabled(false);
      setSkipScrape(false);
    }
    // 只在弹窗打开或目标书库切换时重置
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, isEdit, library?.id]);

  const currentDepth = library?.seriesDepth ?? 1;
  const depthChanged = isEdit && !legacyCalibre && type === "comic" && seriesDepth !== currentDepth;

  useEffect(() => {
    if (!open || !depthChanged || !library) {
      setPreview(null);
      setPreviewLoading(false);
      setPreviewError("");
      return;
    }
    const controller = new AbortController();
    setPreviewLoading(true);
    setPreviewError("");
    previewLibrarySeriesLayout(library.id, seriesDepth, controller.signal)
      .then((result) => {
        if (controller.signal.aborted) return;
        setPreview(result);
      })
      .catch((err) => {
        if (controller.signal.aborted) return;
        if (err instanceof Error && err.name === "AbortError") return;
        setPreview(null);
        setPreviewError(err instanceof Error ? err.message : "预览请求失败");
      })
      .finally(() => {
        if (!controller.signal.aborted) setPreviewLoading(false);
      });
    return () => controller.abort();
  }, [open, depthChanged, seriesDepth, library, previewNonce]);

  const depthExample = useMemo(() => getSeriesDepthExample(seriesDepth), [seriesDepth]);

  const namingRule: LibraryNamingRule = useMemo(
    () => ({
      ...(library?.namingRule ?? EMPTY_NAMING_RULE),
      enabled: namingEnabled,
    }),
    [library?.namingRule, namingEnabled]
  );

  const handleTypeChange = (next: LibraryTypeValue) => {
    setType(next);
    if (next !== "comic") setSeriesDepth(1);
  };

  const handleSubmit = useCallback(async () => {
    const trimmedName = name.trim();
    const validPaths = rootPaths.map((p) => p.trim()).filter(Boolean);
    if (!trimmedName) {
      setError("请填写书库名称");
      return;
    }
    if (validPaths.length === 0) {
      setError("请至少添加一个根目录路径");
      return;
    }
    if (depthChanged && (preview?.hasLockConflicts || saveLockConflicts.length > 0)) {
      setError("存在人工结构锁冲突，请先解锁对应作品或分季后再保存");
      return;
    }

    setError("");
    setBusy("saving");
    try {
      if (!isEdit || !library) {
        const created = await createLibrary({
          name: trimmedName,
          type,
          layout: "standard",
          locked,
          seriesDepth: type === "comic" ? seriesDepth : 1,
          rootPaths: validPaths,
          defaultAccess,
          scanEnabled,
          skipScrape,
          namingRule,
        });
        if (scanEnabled && created?.id) {
          setBusy("scanning");
          try {
            const result = await scanLibrary(created.id);
            onSaved(`书库「${trimmedName}」已创建，扫描完成：新增 ${result.added} 个内容，清理 ${result.removed} 个旧记录`);
          } catch (scanErr) {
            onSaved(
              scanErr instanceof Error ? `书库已创建，但自动扫描失败：${scanErr.message}` : "书库已创建，但自动扫描失败，请手动重试",
              true
            );
          }
        } else {
          onSaved(`书库「${trimmedName}」已创建`);
        }
        onClose();
        return;
      }

      const targetDepth = legacyCalibre ? 1 : type === "comic" ? seriesDepth : 1;
      await updateLibrary(library.id, {
        name: trimmedName,
        type,
        locked,
        seriesDepth: targetDepth,
        expectedSourceRevision: depthChanged ? preview?.sourceRevision : undefined,
        rootPaths: validPaths,
        scanEnabled,
        skipScrape,
        defaultAccess,
        enabled,
        namingRule,
      });
      onSaved(depthChanged ? "书库及作品结构已更新，旧结构快照已归档" : "书库设置已保存");
      onClose();
    } catch (err) {
      if (err instanceof LibraryApiError && err.status === 409) {
        if (err.code === "SOURCE_REVISION_CONFLICT") {
          setPreviewNonce((n) => n + 1);
          setError("书库内容在预览后发生了变化，已自动刷新预览，请确认后再次保存");
          return;
        }
        if (err.code === "MANUAL_LOCK_CONFLICT") {
          if (err.lockConflicts?.length) setSaveLockConflicts(err.lockConflicts);
          setError(err.message || "存在人工结构锁冲突，未修改原书库结构与深度");
          return;
        }
      }
      setError(err instanceof Error ? err.message : "保存失败");
    } finally {
      setBusy("");
    }
  }, [
    name,
    rootPaths,
    type,
    locked,
    seriesDepth,
    defaultAccess,
    scanEnabled,
    skipScrape,
    namingRule,
    enabled,
    isEdit,
    library,
    legacyCalibre,
    depthChanged,
    preview?.hasLockConflicts,
    preview?.sourceRevision,
    saveLockConflicts.length,
    onSaved,
    onClose,
  ]);

  const submitDisabled =
    busy !== "" ||
    (depthChanged &&
      (previewLoading || Boolean(preview?.hasLockConflicts) || saveLockConflicts.length > 0));

  return (
    <ModalDialog
      open={open}
      onClose={() => {
        if (busy === "") onClose();
      }}
      dismissible={busy === ""}
      ariaLabel={isEdit ? "编辑书库" : "创建书库"}
      className="w-[min(960px,calc(100vw-1.5rem))]"
    >
      <div
        key={`${mode}-${library?.id ?? "new"}-${open ? "open" : "closed"}`}
        ref={setPortalHost}
        className="flex max-h-[calc(100dvh-2rem)] flex-col overflow-hidden rounded-2xl border border-border bg-card"
      >
        {/* 头部 */}
        <div className="flex items-start justify-between gap-4 border-b border-border/70 bg-gradient-to-r from-accent/10 via-accent/5 to-transparent px-5 py-4">
          <div className="flex items-start gap-3">
            <div className="flex h-10 w-10 items-center justify-center rounded-xl bg-accent/15 text-accent">
              {isEdit ? <Layers className="h-5 w-5" /> : <Plus className="h-5 w-5" />}
            </div>
            <div>
              <h3 className="text-base font-semibold text-foreground">
                {isEdit ? `编辑书库 · ${library?.name ?? ""}` : "创建新书库"}
              </h3>
              <p className="mt-0.5 text-xs text-muted">
                {isEdit ? "调整目录、扫描方式与访问范围，保存后立即生效。" : "按步骤填写，创建后可随时在书库卡片上调整。"}
              </p>
            </div>
          </div>
          <button
            type="button"
            aria-label="关闭"
            onClick={onClose}
            disabled={busy !== ""}
            className="rounded-lg p-1.5 text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-50"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        {/* 内容 */}
        <div className="flex-1 space-y-3.5 overflow-y-auto overscroll-contain px-5 py-4">
          {error && (
            <div className="flex items-start gap-2 rounded-xl border border-rose-500/25 bg-rose-500/10 px-3.5 py-2.5 text-xs text-rose-600 dark:text-rose-400">
              <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
              <span>{error}</span>
            </div>
          )}

          <Section title="基本信息" desc="书库名称与内容类型；类型决定扫描方式和可用选项。" icon={<Library className="h-4 w-4" />}>
            <div>
              <label className="block text-xs font-medium text-muted">
                书库名称 <span className="text-rose-500">*</span>
              </label>
              <input
                type="text"
                value={name}
                autoFocus
                onChange={(e) => setName(e.target.value)}
                placeholder="例如：家庭漫画"
                className="mt-1.5 w-full rounded-xl border border-border bg-card px-3 py-2.5 text-sm text-foreground shadow-sm placeholder:text-muted focus:border-accent/50 focus:outline-none focus:ring-2 focus:ring-accent/20"
              />
            </div>
            <div>
              <label className="mb-1.5 block text-xs font-medium text-muted">内容类型</label>
              <TypePicker value={type} onChange={handleTypeChange} />
            </div>
          </Section>

          <Section
            title="目录"
            desc="书库会递归扫描这些根目录；同一目录下的 metadata.opf / cover.jpg 会自动作为元数据与封面。"
            icon={<FolderOpen className="h-4 w-4" />}
          >
            <PathEditor
              paths={rootPaths}
              onChange={setRootPaths}
              onBrowse={() => setBrowseOpen(true)}
            />
          </Section>

          <Section
            title="扫描与整理"
            desc={type === "comic" ? "作品如何聚合、是否自动扫描，以及入库命名规则。" : "扫描方式与只读保护。"}
            icon={<ScanLine className="h-4 w-4" />}
          >
            {legacyCalibre && (
              <div className="flex items-start gap-2 rounded-xl border border-indigo-500/25 bg-indigo-500/5 px-3 py-2.5 text-[11px] leading-relaxed text-indigo-600 dark:text-indigo-300">
                <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                <span>
                  该库沿用旧版 Calibre 目录布局（作者 / 作品 / 文件）扫描，并读取同目录 metadata.opf 与封面。
                  新建书库已统一为标准目录，此设置仅对历史书库保留。
                </span>
              </div>
            )}

            {type === "comic" && !legacyCalibre && (
              <div>
                <label className="block text-xs font-medium text-muted">作品目录深度</label>
                <select
                  value={seriesDepth}
                  onChange={(e) => setSeriesDepth(Number(e.target.value))}
                  className="mt-1.5 w-full rounded-xl border border-border bg-card px-3 py-2.5 text-sm text-foreground shadow-sm focus:border-accent/50 focus:outline-none focus:ring-2 focus:ring-accent/20"
                >
                  {SERIES_DEPTH_OPTIONS.map((depth) => (
                    <option key={depth} value={depth}>
                      {getSeriesDepthOptionLabel(depth)}
                    </option>
                  ))}
                </select>
                <p className="mt-1.5 text-[11px] leading-relaxed text-muted">
                  示例 <span className="font-mono text-foreground/80">{depthExample.path}</span>
                  <br />
                  {depthExample.hint}
                </p>
              </div>
            )}

            <div className="space-y-2">
              <SwitchRow
                label={isEdit ? "启用自动扫描" : "创建后自动扫描"}
                desc="目录有变化时自动重新扫描并入库新内容"
                checked={scanEnabled}
                onChange={setScanEnabled}
                icon={<ScanLine className="h-4 w-4" />}
              />
              <SwitchRow
                label="锁定书库（只读）"
                desc="锁定后系统不会写回、移动或删除原文件"
                checked={locked}
                onChange={setLocked}
                icon={<Lock className="h-4 w-4" />}
              />
              {isEdit && (
                <SwitchRow
                  label="启用书库"
                  desc="禁用后书库对普通用户隐藏，也不会被扫描"
                  checked={enabled}
                  onChange={setEnabled}
                  icon={<Check className="h-4 w-4" />}
                />
              )}
              <SwitchRow
                label="跳过元数据刮削"
                desc="批量与自动刮削会忽略该库内容；已入库条目保持原样，仍可手动单本刮削"
                checked={skipScrape}
                onChange={setSkipScrape}
                icon={<SearchX className="h-4 w-4" />}
              />
              {type === "comic" && (
                <SwitchRow
                  label="启用本子名字命名规则"
                  desc="入库后按正则清洗书名并可选翻译；具体规则在「设置 → 自动化扫描规则」中配置"
                  checked={namingEnabled}
                  onChange={setNamingEnabled}
                  icon={<Sparkles className="h-4 w-4" />}
                />
              )}
            </div>
          </Section>

          <Section
            title="访问权限"
            desc="决定默认谁能看到这个书库，之后可在用户权限中单独调整。"
            icon={<Globe className="h-4 w-4" />}
          >
            <AccessPicker value={defaultAccess} onChange={setDefaultAccess} />
          </Section>

          {depthChanged && (
            <SeriesLayoutPreviewCard
              preview={preview}
              loading={previewLoading}
              error={previewError}
              overrideLockConflicts={saveLockConflicts}
              onRetry={() => setPreviewNonce((n) => n + 1)}
            />
          )}
        </div>

        {/* 底部 */}
        <div className="flex flex-wrap items-center justify-between gap-3 border-t border-border/70 bg-card/95 px-5 py-3.5">
          <p className="text-[11px] text-muted">
            {busy === "scanning"
              ? "正在扫描目录，请稍候..."
              : isEdit
                ? "仅修改路径或深度时可能触发重新扫描。"
                : "创建后会立即入库目录内已有内容。"}
          </p>
          <div className="flex items-center gap-2">
            <InlineBtn type="button" onClick={onClose} disabled={busy !== ""}>
              取消
            </InlineBtn>
            <InlineBtn variant="primary" type="button" onClick={handleSubmit} disabled={submitDisabled}>
              {busy !== "" ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Save className="h-4 w-4" />}
              {busy === "scanning" ? "扫描中..." : busy === "saving" ? "保存中..." : isEdit ? "保存修改" : "创建书库"}
            </InlineBtn>
          </div>
        </div>
      </div>

      <FolderBrowser
        open={browseOpen}
        container={portalHost}
        onClose={() => setBrowseOpen(false)}
        onSelect={(path) => {
          setRootPaths((prev) => {
            const emptyIndex = prev.findIndex((p) => !p.trim());
            if (emptyIndex !== -1) {
              const next = [...prev];
              next[emptyIndex] = path;
              return next;
            }
            return [...prev, path];
          });
        }}
      />
    </ModalDialog>
  );
}
