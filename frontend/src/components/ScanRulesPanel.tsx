"use client";

import { apiPath } from "@/lib/base-path";
import { ScanExclusionsPanel } from "@/components/ScanExclusionsPanel";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";
import { useEffect, useState, useCallback, useRef } from "react";
import {
  Sparkles,
  FolderTree,
  Filter,
  Loader2,
  Check,
  AlertTriangle,
  Play,
  Eye,
  RefreshCw,
  History,
  Info,
  Activity,
  RotateCcw,
  Type,
  Languages,
} from "lucide-react";

// ============================================================
// 扫描规则面板：虚拟归类 + 可选目录整理
// ============================================================

type ApplyOn = "newOnly" | "all" | "manual";
type DirectoryOrganizeMode = "hardlink" | "move";
type DirectoryOrganizeStrategy = "smartDir" | "flat";

interface OrganizeRule {
  enabled: boolean;
  autoGroupByDir: boolean;
  inheritMeta: boolean;
}

interface NamingRuleConfig {
  enabled: boolean;
  stripPrefixRegex: string;
  stripSuffixRegex: string;
  translateTitle: boolean;
}

interface DirectoryOrganizeRule {
  enabled: boolean;
  mode: DirectoryOrganizeMode;
  strategy: DirectoryOrganizeStrategy;
  hardlinkTargetDir: string;
}

interface ScanRuleFilters {
  includeExt?: string[];
  excludeExt?: string[];
  includePathRegex?: string;
  excludePathRegex?: string;
}

interface ScanRulesConfig {
  enabled: boolean;
  applyOn: ApplyOn;
  concurrency: number;
  organize: OrganizeRule;
  naming: NamingRuleConfig;
  directoryOrganize: DirectoryOrganizeRule;
  filters: ScanRuleFilters;
}

type ScriptMode = "off" | "t2s" | "s2t";
/** 标签/书名繁简，与「元数据与翻译」页共用同一份 /api/site-settings 配置。 */
interface ScriptConfig {
  tagScript: ScriptMode;
  titleScript: ScriptMode;
}

const DEFAULT_SCRIPTS: ScriptConfig = { tagScript: "off", titleScript: "off" };

interface OpLog {
  id: number;
  batchId: string;
  comicId?: string;
  groupId?: number;
  action: string;
  status: string;
  fromValue?: string;
  toValue?: string;
  message?: string;
  createdAt: string;
}

interface RunResult {
  batchId: string;
  total: number;
  renamed: number;
  groupedNew: number;
  directoryOrganized: number;
  skipped: number;
  failed: number;
  dryRun: boolean;
  durationMs: number;
}

interface Progress {
  running: boolean;
  batchId?: string;
  stage: string;
  stageLabel?: string;
  current: number;
  total: number;
  renamed: number;
  groupedNew: number;
  directoryOrganized: number;
  skipped: number;
  failed: number;
  dryRun: boolean;
  currentDir?: string;
  startedAt?: number;
  updatedAt?: number;
  finishedAt?: number;
  manual: boolean;
  error?: string;
}

const STAGE_MAP: Record<string, { label: string; pct?: number }> = {
  collecting: { label: "收集目标文件", pct: 5 },
  filtering: { label: "应用过滤器", pct: 10 },
  naming: { label: "书名命名" },
  organize: { label: "虚拟归类", pct: 90 },
  directory_organize: { label: "目录整理" },
  done: { label: "已完成", pct: 100 },
};

const DEFAULTS: ScanRulesConfig = {
  enabled: false,
  applyOn: "newOnly",
  concurrency: 2,
  organize: {
    enabled: false,
    autoGroupByDir: true,
    inheritMeta: true,
  },
  naming: {
    enabled: false,
    stripPrefixRegex: String.raw`^\[[^\]]*\]\s*`,
    stripSuffixRegex: String.raw`\s*\[[^\]]+\].*$`,
    translateTitle: false,
  },
  directoryOrganize: {
    enabled: false,
    mode: "hardlink",
    strategy: "smartDir",
    hardlinkTargetDir: "",
  },
  filters: {},
};

function normalizeScriptMode(v: unknown): ScriptMode {
  return v === "t2s" || v === "s2t" ? v : "off";
}

function normalizeRules(input?: Partial<ScanRulesConfig>): ScanRulesConfig {
  return {
    ...DEFAULTS,
    ...(input || {}),
    organize: { ...DEFAULTS.organize, ...(input?.organize || {}) },
    naming: { ...DEFAULTS.naming, ...(input?.naming || {}) },
    directoryOrganize: {
      ...DEFAULTS.directoryOrganize,
      ...(input?.directoryOrganize || {}),
    },
    filters: { ...DEFAULTS.filters, ...(input?.filters || {}) },
  };
}

/** 分区：归类整理 / 入库排除 / 过滤条件 / 运行记录，一次只显示一块。 */
type ScanTab = "organize" | "exclude" | "filter" | "history";

const SCAN_TABS: { id: ScanTab; label: string; icon: typeof FolderTree }[] = [
  { id: "organize", label: "归类整理", icon: FolderTree },
  { id: "exclude", label: "入库排除", icon: AlertTriangle },
  { id: "filter", label: "过滤条件", icon: Filter },
  { id: "history", label: "运行记录", icon: History },
];

export function ScanRulesPanel() {
  const [rules, setRules] = useState<ScanRulesConfig>(DEFAULTS);
  const [scripts, setScripts] = useState<ScriptConfig>(DEFAULT_SCRIPTS);
  const [scriptsDirty, setScriptsDirty] = useState(false);
  const [scriptsSaving, setScriptsSaving] = useState(false);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [running, setRunning] = useState(false);
  const [message, setMessage] = useState<{ type: "success" | "error" | "info"; text: string } | null>(null);
  const [lastResult, setLastResult] = useState<RunResult | null>(null);
  const [logs, setLogs] = useState<OpLog[]>([]);
  const [showLogs, setShowLogs] = useState(false);
  const [progress, setProgress] = useState<Progress | null>(null);
  // 分区：一次只渲染一块，避免整页过长（与「元数据与翻译」页签同一套写法）。
  const [tab, setTab] = useState<ScanTab>("organize");
  const pollRef = useRef<ReturnType<typeof setInterval> | null>(null);
  // 还原标题交互状态
  const [restoring, setRestoring] = useState(false);
  const [restorePreview, setRestorePreview] = useState<{
    total: number;
    samples: Array<{ id: string; oldTitle: string; newTitle: string; filename: string }>;
  } | null>(null);

  const fetchRules = useCallback(async () => {
    try {
      const res = await fetch(apiPath("/api/scan-rules"), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      if (data?.rules) setRules(normalizeRules(data.rules));
      setRunning(!!data?.running);
    } catch (e) {
      setMessage({ type: "error", text: `加载失败: ${(e as Error).message}` });
    } finally {
      setLoading(false);
    }
  }, []);

  // 繁简配置来自站点配置，与「元数据与翻译」页共用同一份数据源。
  const fetchScripts = useCallback(async () => {
    try {
      const res = await fetch(apiPath("/api/site-settings"), { credentials: "include" });
      if (!res.ok) return;
      const data = await res.json();
      setScripts({
        tagScript: normalizeScriptMode(data?.tagScript),
        titleScript: normalizeScriptMode(data?.titleScript),
      });
      setScriptsDirty(false);
    } catch {
      /* ignore */
    }
  }, []);

  const saveScripts = async () => {
    setScriptsSaving(true);
    setMessage(null);
    try {
      const res = await fetch(apiPath("/api/site-settings"), {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        // 只提交繁简两项，避免覆盖站点配置里的其它字段。
        body: JSON.stringify({ tagScript: scripts.tagScript, titleScript: scripts.titleScript }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      setScriptsDirty(false);
      invalidateSiteSettings();
      setMessage({ type: "success", text: "繁简设置已保存（与「元数据与翻译」页同步）" });
      setTimeout(() => setMessage(null), 2000);
    } catch (e) {
      setMessage({ type: "error", text: `繁简设置保存失败: ${(e as Error).message}` });
    } finally {
      setScriptsSaving(false);
    }
  };

  const fetchLogs = useCallback(async (batchId?: string) => {
    try {
      const url = batchId
        ? `/api/scan-rules/logs?batchId=${encodeURIComponent(batchId)}&limit=200`
        : `/api/scan-rules/logs?limit=100`;
      const res = await fetch(apiPath(url), { credentials: "include" });
      if (!res.ok) return;
      const data = await res.json();
      setLogs(data?.logs || []);
    } catch {
      /* ignore */
    }
  }, []);

  // 轮询进度（1s/次），执行中或手动启动后才轮询。
  const fetchProgress = useCallback(async () => {
    try {
      const res = await fetch(apiPath("/api/scan-rules/progress"), { credentials: "include" });
      if (!res.ok) return null;
      const p = (await res.json()) as Progress;
      setProgress(p);
      if (!p.running) {
        // 已结束：停止轮询 + 刷新运行状态 + 拉取该批次日志
        setRunning(false);
        if (pollRef.current) {
          clearInterval(pollRef.current);
          pollRef.current = null;
        }
        if (p.batchId) fetchLogs(p.batchId);
      }
      return p;
    } catch {
      return null;
    }
  }, [fetchLogs]);

  const startPolling = useCallback(() => {
    if (pollRef.current) return;
    // 立即拉一次，随后 1s/次
    fetchProgress();
    pollRef.current = setInterval(fetchProgress, 1000);
  }, [fetchProgress]);

  useEffect(() => {
    return () => {
      if (pollRef.current) clearInterval(pollRef.current);
    };
  }, []);

  useEffect(() => {
    fetchRules();
    fetchScripts();
    // 页面加载时检查一次进度：若后台正有任务在跑，自动开启轮询。
    fetchProgress().then((p) => {
      if (p?.running) {
        setRunning(true);
        startPolling();
      }
    });
  }, [fetchRules, fetchScripts, fetchProgress, startPolling]);

  const applyRecommendedPreset = () => {
    setRules(
      normalizeRules({
        ...rules,
        enabled: true,
        applyOn: "newOnly",
        organize: {
          enabled: true,
          autoGroupByDir: true,
          inheritMeta: true,
        },
        directoryOrganize: {
          ...rules.directoryOrganize,
          enabled: true,
          mode: "hardlink",
          strategy: "smartDir",
        },
      })
    );
    setMessage({ type: "info", text: "已套用推荐配置：新增入库后自动识别、合集，并用硬链接生成整理目录。确认无误后点击保存。" });
  };

  const applyNamingPreset = () => {
    setRules((current) =>
      normalizeRules({
        ...current,
        naming: {
          ...current.naming,
          stripPrefixRegex: String.raw`^\[[^\]]*\]\s*`,
          stripSuffixRegex: String.raw`\s*\[[^\]]+\].*$`,
        },
      })
    );
    setMessage({ type: "info", text: "已套用本子命名模板：删除作者/社团前缀与翻译/修正后缀，确认后点击保存。" });
  };

  const save = async () => {
    setSaving(true);
    setMessage(null);
    // 先本地拦一遍非法正则：这类配置一旦存进去，跑规则时整库书名会被改坏。
    // 注意 JS 与 Go 的正则语法不完全一致，最终以后端校验为准。
    for (const [label, pattern] of [
      ["前缀正则", rules.naming.stripPrefixRegex],
      ["后缀正则", rules.naming.stripSuffixRegex],
    ] as [string, string][]) {
      if (!pattern || !pattern.trim()) continue;
      try {
        new RegExp(pattern);
      } catch (e) {
        setMessage({ type: "error", text: `${label}无效：${(e as Error).message}` });
        setSaving(false);
        return;
      }
    }
    try {
      const res = await fetch(apiPath("/api/scan-rules"), {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify(rules),
      });
      if (!res.ok) {
        // 后端会拦下非法的命名正则，直接把原因显示出来，避免用户以为"存上了其实没有"
        const data = await res.json().catch(() => null);
        throw new Error(data?.error || `HTTP ${res.status}`);
      }
      const data = await res.json();
      if (data?.rules) setRules(normalizeRules(data.rules));
      setMessage({ type: "success", text: "已保存" });
      setTimeout(() => setMessage(null), 2000);
    } catch (e) {
      setMessage({ type: "error", text: `保存失败: ${(e as Error).message}` });
    } finally {
      setSaving(false);
    }
  };

  const runEngine = async (dryRun: boolean, scope?: ApplyOn) => {
    setRunning(true);
    setMessage(null);
    setLastResult(null);
    // 先启动轮询，让进度条立刻展示
    startPolling();
    try {
      const url = dryRun ? "/api/scan-rules/preview" : "/api/scan-rules/apply";
      const body: Record<string, unknown> = {};
      if (scope) body.scope = scope;
      const res = await fetch(apiPath(url), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify(body),
      });
      if (!res.ok) {
        const errData = await res.json().catch(() => ({}));
        throw new Error(errData?.error || `HTTP ${res.status}`);
      }
      const data = await res.json();
      if (data?.result) {
        setLastResult(data.result as RunResult);
        await fetchLogs(data.result.batchId);
        await fetchProgress();
        setShowLogs(true);
        setMessage({
          type: "success",
          text: dryRun
            ? `预览完成（共 ${data.result.total} 项；预计处理 ${data.result.renamed + data.result.groupedNew + data.result.directoryOrganized} 项）`
            : `执行完成（书名改写 ${data.result.renamed}，新建合集 ${data.result.groupedNew}，目录整理 ${data.result.directoryOrganized}，失败 ${data.result.failed}）`,
        });
      }
    } catch (e) {
      setMessage({ type: "error", text: `执行失败: ${(e as Error).message}` });
    } finally {
      // 轮询会检测 running=false 后自动停止并都同步状态。
      // 此处不直接 setRunning(false)，有助于避免类似“后台还在跑”的误判。
      // 但同步 RunScanRules 返回后，progress.running 必为 false，上面 fetchProgress 会送走 spinner。
    }
  };

  // 紧急还原：把被错误覆盖的 Title 重新基于 Filename 派生。
  // 第一步：dryRun=true 拿预览。只处理"同标题被多本共用"的污染数据。
  const restoreTitlesPreview = async () => {
    setRestoring(true);
    setMessage(null);
    try {
      const payload = { dryRun: true, onlyDuplicates: true };
      const res = await fetch(apiPath("/api/scan-rules/restore-titles"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify(payload),
      });
      if (!res.ok) {
        const errData = await res.json().catch(() => ({}));
        throw new Error(errData?.error || `HTTP ${res.status}`);
      }
      const data = await res.json();
      const r = data?.result || {};
      setRestorePreview({
        total: Number(r.total || 0),
        samples: Array.isArray(r.samples) ? r.samples : [],
      });
      if (!r.total) {
        setMessage({ type: "info", text: "未检测到需要还原的污染标题" });
        setRestorePreview(null);
      }
    } catch (e) {
      setMessage({ type: "error", text: `预览失败: ${(e as Error).message}` });
    } finally {
      setRestoring(false);
    }
  };

  // 第二步：用户在弹窗里确认后真正写库。
  const restoreTitlesConfirm = async () => {
    if (!restorePreview) return;
    setRestoring(true);
    setMessage(null);
    try {
      const payload = { dryRun: false, onlyDuplicates: true };
      const res = await fetch(apiPath("/api/scan-rules/restore-titles"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify(payload),
      });
      if (!res.ok) {
        const errData = await res.json().catch(() => ({}));
        throw new Error(errData?.error || `HTTP ${res.status}`);
      }
      const data = await res.json();
      const r = data?.result || {};
      setMessage({
        type: "success",
        text: `已还原 ${r.restored || 0} 本（共检测 ${r.total || 0}，跳过 ${r.skipped || 0}）`,
      });
      setRestorePreview(null);
    } catch (e) {
      setMessage({ type: "error", text: `还原失败: ${(e as Error).message}` });
    } finally {
      setRestoring(false);
    }
  };

  if (loading) {
    return (
      <div className="space-y-3">
        <div className="h-32 animate-pulse rounded-2xl bg-card" />
        <div className="h-32 animate-pulse rounded-2xl bg-card" />
      </div>
    );
  }

  return (
    <div className="max-w-3xl space-y-4">
      {/* 页头：标题与推荐配置压成一行，把高度让给分区内容 */}
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="text-base font-semibold text-foreground">扫描自动化</h2>
          <p className="mt-1 text-sm text-muted">
            新文件入库后自动识别、多层目录归类、生成整理目录。推荐硬链接模式：不移动原文件，只在目标目录生成镜像。
          </p>
        </div>
        <button
          onClick={applyRecommendedPreset}
          className="shrink-0 rounded-lg border border-accent/40 bg-accent/10 px-3 py-2 text-xs font-medium text-accent hover:bg-accent/15"
        >
          套用推荐配置
        </button>
      </div>

      {/* 进度条：仅在有进度数据时展示 */}
      {progress && (progress.running || progress.stage === "done") && (
        <ProgressCard progress={progress} />
      )}

      {/* 分区切换：一次只渲染一块 */}
      <div role="tablist" aria-label="扫描自动化分区" className="flex gap-1 overflow-x-auto rounded-lg border border-border bg-card p-1">
        {SCAN_TABS.map((item) => {
          const Icon = item.icon;
          const active = tab === item.id;
          const badge =
            item.id === "organize"
              ? rules.enabled
                ? undefined
                : "已关闭"
              : item.id === "history" && logs.length > 0
                ? `${logs.length}`
                : undefined;
          return (
            <button
              key={item.id}
              type="button"
              role="tab"
              aria-selected={active}
              onClick={() => setTab(item.id)}
              className={`inline-flex min-h-9 flex-1 items-center justify-center gap-1.5 whitespace-nowrap rounded-md px-2 text-xs font-medium transition-colors ${
                active ? "bg-accent text-white shadow-sm" : "text-muted hover:bg-card-hover hover:text-foreground"
              }`}
            >
              <Icon className="h-3.5 w-3.5" />
              {item.label}
              {badge && (
                <span
                  className={`rounded px-1.5 py-0.5 text-[10px] font-normal ${
                    active ? "bg-white/20 text-white" : "bg-card-hover text-muted"
                  }`}
                >
                  {badge}
                </span>
              )}
            </button>
          );
        })}
      </div>

      {/* 排除面板常挂载、按分区隐藏：切走再切回不会丢掉未保存的输入 */}
      <div className={tab === "exclude" ? "" : "hidden"}>
        <ScanExclusionsPanel />
      </div>

      {tab === "organize" && (
        <>
      {/* 全局开关 */}
      <SectionCard title="总开关" icon={<Check className="h-4 w-4" />}>
        <Toggle
          label="启用扫描规则"
          desc="关闭后所有动作均不会执行"
          checked={rules.enabled}
          onChange={(v) => setRules({ ...rules, enabled: v })}
        />
        <FieldRow label="触发时机">
          <select
            className="w-full sm:w-auto rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
            value={rules.applyOn}
            onChange={(e) => setRules({ ...rules, applyOn: e.target.value as ApplyOn })}
          >
            <option value="newOnly">仅新增文件（推荐）</option>
            <option value="all">全库</option>
            <option value="manual">仅手动触发</option>
          </select>
        </FieldRow>
      </SectionCard>

      {/* 本子名字命名规则：①②③ 正则清洗 + ④ 翻译，统一在这里配置 */}
      <SectionCard title="本子名字命名规则" icon={<Type className="h-4 w-4" />}>
        <Toggle
          label="启用书名命名规则"
          desc="总开关。打开后，只有在书库里勾选了「启用本子名字命名规则」的漫画库才会改写书名。"
          checked={rules.naming.enabled}
          onChange={(v) => setRules({ ...rules, naming: { ...rules.naming, enabled: v } })}
        />
        <FieldRow label="删除前缀正则（①）">
          <input
            type="text"
            value={rules.naming.stripPrefixRegex || ""}
            onChange={(e) =>
              setRules({
                ...rules,
                naming: { ...rules.naming, stripPrefixRegex: e.target.value },
              })
            }
            placeholder={String.raw`^\[[^\]]*\]\s*`}
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm font-mono"
          />
        </FieldRow>
        <FieldRow label="删除后缀正则（③）">
          <input
            type="text"
            value={rules.naming.stripSuffixRegex || ""}
            onChange={(e) =>
              setRules({
                ...rules,
                naming: { ...rules.naming, stripSuffixRegex: e.target.value },
              })
            }
            placeholder={String.raw`\s*\[[^\]]+\].*$`}
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm font-mono"
          />
        </FieldRow>
        <div className="flex flex-wrap items-center justify-between gap-3">
          <Toggle
            label="书名翻译成中文（④）"
            desc="用现有在线翻译引擎把清洗后的书名译成中文；已是中文或翻译失败时保留原名。"
            checked={rules.naming.translateTitle}
            onChange={(v) => setRules({ ...rules, naming: { ...rules.naming, translateTitle: v } })}
          />
          <button
            type="button"
            onClick={applyNamingPreset}
            className="shrink-0 rounded-lg border border-border/50 px-3 py-1.5 text-xs text-muted transition-colors hover:border-accent/50 hover:text-foreground"
          >
            套用本子命名模板
          </button>
        </div>
        <p className="text-xs leading-5 text-muted">
          ①②③ 会先从文件名中删除作者/社团前缀与翻译/修正后缀，取中间作品名；④ 再按需翻译成中文。书库创建/编辑页只保留启用开关。
        </p>
      </SectionCard>

      {/* 语言与字形：与「元数据与翻译」页共用同一份站点配置，两处都能控制 */}
      <SectionCard title="语言与字形（与元数据页同步）" icon={<Languages className="h-4 w-4" />}>
        <FieldRow label="标签繁简">
          <select
            className="w-full sm:w-auto rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
            value={scripts.tagScript}
            onChange={(e) => {
              setScripts({ ...scripts, tagScript: e.target.value as ScriptMode });
              setScriptsDirty(true);
            }}
          >
            <option value="off">不转换（保留原字形）</option>
            <option value="t2s">繁体转简体（入库即转换）</option>
            <option value="s2t">简体转繁体（入库即转换）</option>
          </select>
        </FieldRow>
        <FieldRow label="书名繁简">
          <select
            className="w-full sm:w-auto rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
            value={scripts.titleScript}
            onChange={(e) => {
              setScripts({ ...scripts, titleScript: e.target.value as ScriptMode });
              setScriptsDirty(true);
            }}
          >
            <option value="off">不转换（保留原字形）</option>
            <option value="t2s">繁体转简体（入库即转换）</option>
            <option value="s2t">简体转繁体（入库即转换）</option>
          </select>
        </FieldRow>
        <div className="flex flex-wrap items-center justify-between gap-3">
          <p className="text-xs leading-5 text-muted">
            与「元数据与翻译 → 语言与标签」页是同一份配置，任一处修改另一处同步生效。标签繁简作用于入库标签与题材；书名繁简只作用于新入库书名（含本子命名改名后的标题），已入库数据不会被自动改写。
          </p>
          <button
            type="button"
            onClick={saveScripts}
            disabled={!scriptsDirty || scriptsSaving}
            className="shrink-0 rounded-lg border border-accent/40 bg-accent/5 px-3 py-1.5 text-xs font-medium text-accent hover:bg-accent/10 disabled:opacity-40"
          >
            {scriptsSaving ? <Loader2 className="inline h-3.5 w-3.5 animate-spin" /> : <Check className="inline h-3.5 w-3.5" />}
            保存繁简设置
          </button>
        </div>
      </SectionCard>

      {/* 虚拟归类 */}
      <SectionCard title="虚拟归类（自动合集）" icon={<FolderTree className="h-4 w-4" />}>
        <Toggle
          label="启用"
          desc="扫描后按目录结构自动创建/合并 ComicGroup（不会移动磁盘文件）"
          checked={rules.organize.enabled}
          onChange={(v) => setRules({ ...rules, organize: { ...rules.organize, enabled: v } })}
        />
        <Toggle
          label="按文件夹自动合集"
          desc="同目录文件归为同一合集，多级目录智能命名"
          checked={rules.organize.autoGroupByDir}
          onChange={(v) => setRules({ ...rules, organize: { ...rules.organize, autoGroupByDir: v } })}
        />
        <Toggle
          label="从首卷继承元数据"
          desc="新创建合集时把首卷的作者/封面等同步到合集"
          checked={rules.organize.inheritMeta}
          onChange={(v) => setRules({ ...rules, organize: { ...rules.organize, inheritMeta: v } })}
        />
      </SectionCard>

      {/* 物理目录整理 */}
      <SectionCard title="目录整理（硬链接 / 移动）" icon={<FolderTree className="h-4 w-4" />}>
        <Toggle
          label="启用目录整理"
          desc="自动识别多层目录结构，生成更清晰的作品目录；推荐使用硬链接，不改动原始扫描目录"
          checked={rules.directoryOrganize.enabled}
          onChange={(v) =>
            setRules({
              ...rules,
              directoryOrganize: { ...rules.directoryOrganize, enabled: v },
            })
          }
        />
        <FieldRow label="处理方式">
          <div className="grid gap-2 sm:grid-cols-2">
            <button
              type="button"
              onClick={() =>
                setRules({
                  ...rules,
                  directoryOrganize: { ...rules.directoryOrganize, mode: "hardlink" },
                })
              }
              className={`rounded-lg border px-3 py-2 text-left text-xs transition-colors ${
                rules.directoryOrganize.mode === "hardlink"
                  ? "border-accent/60 bg-accent/10 text-accent"
                  : "border-border/50 hover:bg-card-hover"
              }`}
            >
              <div className="font-medium">创建硬链接（推荐）</div>
              <div className="mt-0.5 text-muted">原文件不动，目标目录生成整理镜像</div>
            </button>
            <button
              type="button"
              onClick={() =>
                setRules({
                  ...rules,
                  directoryOrganize: { ...rules.directoryOrganize, mode: "move" },
                })
              }
              className={`rounded-lg border px-3 py-2 text-left text-xs transition-colors ${
                rules.directoryOrganize.mode === "move"
                  ? "border-amber-400/60 bg-amber-400/10 text-amber-600 dark:text-amber-400"
                  : "border-border/50 hover:bg-card-hover"
              }`}
            >
              <div className="font-medium">改变当前目录</div>
              <div className="mt-0.5 text-muted">直接移动/重命名扫描目录内文件</div>
            </button>
          </div>
        </FieldRow>
        <FieldRow label="整理规则">
          <select
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
            value={rules.directoryOrganize.strategy}
            onChange={(e) =>
              setRules({
                ...rules,
                directoryOrganize: {
                  ...rules.directoryOrganize,
                  strategy: e.target.value as DirectoryOrganizeStrategy,
                },
              })
            }
          >
            <option value="smartDir">智能保留多层目录（推荐）</option>
            <option value="flat">仅按作品名生成一级目录</option>
          </select>
        </FieldRow>
        {rules.directoryOrganize.mode === "hardlink" && (
          <FieldRow label="硬链接目标目录">
            <div className="space-y-1">
              <input
                type="text"
                placeholder="留空使用默认整理目录，也可填 D:\\Library\\Nowen-Organized"
                value={rules.directoryOrganize.hardlinkTargetDir || ""}
                onChange={(e) =>
                  setRules({
                    ...rules,
                    directoryOrganize: {
                      ...rules.directoryOrganize,
                      hardlinkTargetDir: e.target.value,
                    },
                  })
                }
                className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm font-mono"
              />
              <p className="text-[11px] text-muted/70">
                目标目录不要放在任何扫描目录内部，避免下次扫描重复入库。
              </p>
            </div>
          </FieldRow>
        )}
        {rules.directoryOrganize.mode === "move" && (
          <div className="rounded-lg border border-amber-400/30 bg-amber-400/5 p-3 text-xs text-amber-600 dark:text-amber-400">
            会直接修改当前扫描目录里的文件/文件夹路径，并同步更新数据库引用。建议先点“预览（试运行）”确认整理结果。
          </div>
        )}
      </SectionCard>

        </>
      )}

      {tab === "filter" && (
        <SectionCard title="入库后自动化过滤（高级）" icon={<Filter className="h-4 w-4" />}>
        <FieldRow label="包含扩展名（逗号分隔）">
          <input
            type="text"
            placeholder="例: .cbz,.zip,.pdf"
            value={(rules.filters.includeExt || []).join(",")}
            onChange={(e) =>
              setRules({
                ...rules,
                filters: {
                  ...rules.filters,
                  includeExt: parseList(e.target.value),
                },
              })
            }
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
          />
        </FieldRow>
        <FieldRow label="排除扩展名">
          <input
            type="text"
            placeholder="例: .epub,.txt"
            value={(rules.filters.excludeExt || []).join(",")}
            onChange={(e) =>
              setRules({
                ...rules,
                filters: {
                  ...rules.filters,
                  excludeExt: parseList(e.target.value),
                },
              })
            }
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm"
          />
        </FieldRow>
        <FieldRow label="路径包含正则">
          <input
            type="text"
            value={rules.filters.includePathRegex || ""}
            onChange={(e) =>
              setRules({ ...rules, filters: { ...rules.filters, includePathRegex: e.target.value } })
            }
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm font-mono"
          />
        </FieldRow>
        <FieldRow label="自动化处理排除路径正则">
          <input
            type="text"
            value={rules.filters.excludePathRegex || ""}
            onChange={(e) =>
              setRules({ ...rules, filters: { ...rules.filters, excludePathRegex: e.target.value } })
            }
            className="w-full rounded-lg border border-border/50 bg-card px-3 py-1.5 text-sm font-mono"
          />
        </FieldRow>
        <p className="text-xs text-muted">这里仅影响虚拟归类与目录整理。阻止文件入库请使用「入库排除」分区。</p>
      </SectionCard>
      )}

      {/* 状态消息：放在操作栏上方，切到任何分区都能看到执行结果 */}
      {message && (
        <div
          className={`flex items-start gap-3 rounded-lg border px-3 py-2 text-sm ${
            message.type === "error"
              ? "border-rose-500/30 bg-rose-500/10 text-rose-600 dark:text-rose-400"
              : message.type === "info"
                ? "border-sky-500/30 bg-sky-500/10 text-sky-600 dark:text-sky-400"
                : "border-emerald-500/30 bg-emerald-500/10 text-emerald-600 dark:text-emerald-400"
          }`}
        >
          {message.type === "error" ? (
            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" />
          ) : (
            <Check className="mt-0.5 h-4 w-4 shrink-0" />
          )}
          <span>{message.text}</span>
        </div>
      )}

      {/* 操作栏：固定在底部，切分区时始终可达 */}
      <div className="sticky bottom-3 z-10 flex flex-wrap items-center gap-2 rounded-lg border border-border bg-card/95 p-2.5 backdrop-blur">
        <div className="flex flex-wrap items-center gap-2">
          {tab !== "exclude" && (
          <button
            onClick={save}
            disabled={saving}
            className="flex items-center gap-2 rounded-lg bg-accent px-4 py-2 text-sm font-medium text-white shadow-sm shadow-accent/25 hover:opacity-90 disabled:opacity-50"
          >
            {saving ? <Loader2 className="h-4 w-4 animate-spin" /> : <Check className="h-4 w-4" />}
            保存
          </button>
          )}
          <button
            onClick={() => runEngine(true)}
            disabled={running}
            title="试运行：仅生成日志，不真正写库"
            className="flex items-center gap-2 rounded-lg border border-border/50 px-4 py-2 text-sm font-medium hover:bg-card-hover disabled:opacity-50"
          >
            {running ? <Loader2 className="h-4 w-4 animate-spin" /> : <Eye className="h-4 w-4" />}
            预览（试运行）
          </button>
          <button
            onClick={() => runEngine(false, "newOnly")}
            disabled={running || !rules.enabled}
            className="flex items-center gap-2 rounded-lg border border-accent/40 bg-accent/5 px-4 py-2 text-sm font-medium text-accent hover:bg-accent/10 disabled:opacity-50"
          >
            <Play className="h-4 w-4" />
            执行（仅新增）
          </button>
          <button
            onClick={() => runEngine(false, "all")}
            disabled={running || !rules.enabled}
            title="对全库重新应用规则（耗时较长）"
            className="flex items-center gap-2 rounded-lg border border-border/50 px-4 py-2 text-sm font-medium hover:bg-card-hover disabled:opacity-50"
          >
            <RefreshCw className="h-4 w-4" />
            执行（全库）
          </button>
          <div className="ml-auto flex items-center gap-2">
            <button
              onClick={() => restoreTitlesPreview()}
              disabled={restoring || running}
              title="基于文件名重新派生标题（修复被错误覆盖的标题）"
              className="flex items-center gap-2 rounded-lg border border-red-500/40 bg-red-500/5 px-3 py-2 text-xs font-medium text-red-500 hover:bg-red-500/10 disabled:opacity-50"
            >
              {restoring ? (
                <Loader2 className="h-3.5 w-3.5 animate-spin" />
              ) : (
                <RotateCcw className="h-3.5 w-3.5" />
              )}
              还原标题
            </button>
            <button
              onClick={() => {
                fetchLogs();
                setTab("history");
                setShowLogs(true);
              }}
              className="flex items-center gap-2 rounded-lg border border-border/50 px-3 py-2 text-xs text-muted hover:text-foreground hover:bg-card-hover"
            >
              <History className="h-3.5 w-3.5" />
              查看日志
            </button>
          </div>
        </div>
      </div>

      {/* 上次执行结果 */}
      {tab === "history" && lastResult && (
        <div className="rounded-lg border border-border bg-card p-4">
          <div className="flex items-center gap-2 mb-3">
            <Info className="h-4 w-4 text-accent" />
            <h3 className="text-sm font-semibold text-foreground">
              {lastResult.dryRun ? "预览结果" : "执行结果"}
              <span className="ml-2 text-xs text-muted font-normal">
                批次 {lastResult.batchId.slice(0, 16)}...
              </span>
            </h3>
          </div>
          <div className="grid grid-cols-2 sm:grid-cols-6 gap-3 text-center">
            <Stat label="目标总数" value={lastResult.total} />
            <Stat label="书名改写" value={lastResult.renamed} accent />
            <Stat label="新建合集" value={lastResult.groupedNew} accent />
            <Stat label="目录整理" value={lastResult.directoryOrganized} accent />
            <Stat label="跳过" value={lastResult.skipped} dim />
            <Stat label="失败" value={lastResult.failed} error />
          </div>
          <p className="mt-3 text-xs text-muted">用时 {lastResult.durationMs} ms</p>
        </div>
      )}

      {/* 还原标题预览弹窗 */}
      {restorePreview && (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 backdrop-blur-sm p-4"
          onClick={() => setRestorePreview(null)}
        >
          <div
            className="w-full max-w-2xl max-h-[80vh] overflow-hidden rounded-2xl border border-border/40 bg-card shadow-2xl flex flex-col"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="px-5 py-4 border-b border-border/30 flex items-center gap-3">
              <div className="flex h-10 w-10 items-center justify-center rounded-lg bg-red-500/10 text-red-500 shrink-0">
                <RotateCcw className="h-5 w-5" />
              </div>
              <div className="flex-1 min-w-0">
                <h3 className="text-base font-semibold text-foreground">
                  还原标题预览（共 {restorePreview.total} 本待还原）
                </h3>
                <p className="text-xs text-muted mt-0.5">
                  以下为前 {restorePreview.samples.length} 条 old → new 示例。仅处理"同一标题被多本共用"的污染数据。
                </p>
              </div>
            </div>
            <div className="flex-1 overflow-y-auto divide-y divide-border/20 text-xs">
              {restorePreview.samples.length === 0 && (
                <div className="p-5 text-center text-muted">无样本</div>
              )}
              {restorePreview.samples.map((s) => (
                <div key={s.id} className="px-5 py-2.5">
                  <div className="text-muted truncate" title={s.filename}>
                    {s.filename}
                  </div>
                  <div className="mt-1 flex items-center gap-2">
                    <span className="line-through text-red-500/80 truncate" title={s.oldTitle}>
                      {s.oldTitle || "(空)"}
                    </span>
                    <span className="text-muted">→</span>
                    <span className="text-emerald-500 font-medium truncate" title={s.newTitle}>
                      {s.newTitle}
                    </span>
                  </div>
                </div>
              ))}
            </div>
            <div className="px-5 py-3 border-t border-border/30 flex items-center justify-end gap-2">
              <button
                onClick={() => setRestorePreview(null)}
                className="rounded-lg border border-border/50 px-4 py-2 text-sm font-medium hover:bg-card-hover"
              >
                取消
              </button>
              <button
                onClick={restoreTitlesConfirm}
                disabled={restoring || restorePreview.total === 0}
                className="flex items-center gap-2 rounded-lg bg-red-500 px-4 py-2 text-sm font-medium text-white hover:bg-red-600 disabled:opacity-50"
              >
                {restoring ? (
                  <Loader2 className="h-4 w-4 animate-spin" />
                ) : (
                  <Check className="h-4 w-4" />
                )}
                确认还原 {restorePreview.total} 本
              </button>
            </div>
          </div>
        </div>
      )}

      {/* 操作日志 */}
      {tab === "history" && showLogs && (
        <div className="overflow-hidden rounded-lg border border-border bg-card">
          <div className="flex items-center justify-between px-4 py-3 border-b border-border/30">
            <h3 className="text-sm font-semibold text-foreground flex items-center gap-2">
              <History className="h-4 w-4" />
              操作日志（最近 {logs.length} 条）
            </h3>
            <button
              onClick={() => setShowLogs(false)}
              className="text-xs text-muted hover:text-foreground"
            >
              收起
            </button>
          </div>
          <div className="max-h-[400px] overflow-y-auto divide-y divide-border/20">
            {logs.length === 0 && (
              <div className="px-4 py-8 text-center text-sm text-muted">暂无日志</div>
            )}
            {logs.map((l) => (
              <div key={l.id} className="px-4 py-2.5 hover:bg-card-hover/50 text-xs">
                <div className="flex items-center gap-2 flex-wrap">
                  <span className={`rounded px-1.5 py-0.5 font-medium ${statusClass(l.status)}`}>
                    {l.status}
                  </span>
                  <span className="text-foreground font-medium">{l.action}</span>
                  {l.comicId && (
                    <span className="text-muted/70 font-mono truncate max-w-[200px]">
                      {l.comicId.slice(0, 12)}…
                    </span>
                  )}
                  <span className="text-muted/50 ml-auto">
                    {new Date(l.createdAt).toLocaleString()}
                  </span>
                </div>
                {l.message && <div className="text-muted mt-0.5 line-clamp-2">{l.message}</div>}
                {l.toValue && (
                  <div className="text-muted/70 mt-0.5 font-mono text-[10px] truncate">
                    → {l.toValue}
                  </div>
                )}
              </div>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}

/* ── 子组件 ── */
function SectionCard({
  title,
  icon,
  children,
}: {
  title: string;
  icon?: React.ReactNode;
  children: React.ReactNode;
}) {
  return (
    <section className="rounded-lg border border-border bg-card p-5">
      <div className="mb-4 flex items-center gap-2">
        <span className="flex h-4 w-4 items-center justify-center text-accent">{icon}</span>
        <h3 className="text-sm font-semibold text-foreground">{title}</h3>
      </div>
      <div className="space-y-3">{children}</div>
    </section>
  );
}

function Toggle({
  label,
  desc,
  checked,
  onChange,
}: {
  label: string;
  desc?: string;
  checked: boolean;
  onChange: (v: boolean) => void;
}) {
  return (
    <label className="flex items-start justify-between gap-4 cursor-pointer py-1">
      <div className="min-w-0">
        <div className="text-sm font-medium text-foreground">{label}</div>
        {desc && <div className="text-xs text-muted/70 mt-0.5">{desc}</div>}
      </div>
      <button
        type="button"
        onClick={() => onChange(!checked)}
        className={`relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition-colors ${
          checked ? "bg-accent" : "bg-muted/40"
        }`}
      >
        <span
          className={`inline-block h-4 w-4 transform rounded-full bg-white transition-transform ${
            checked ? "translate-x-6" : "translate-x-1"
          }`}
        />
      </button>
    </label>
  );
}

function FieldRow({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-2 py-1">
      <span className="text-sm text-muted">{label}</span>
      <div className="sm:max-w-[60%]">{children}</div>
    </div>
  );
}

function Stat({
  label,
  value,
  accent,
  dim,
  error,
}: {
  label: string;
  value: number;
  accent?: boolean;
  dim?: boolean;
  error?: boolean;
}) {
  const color = error
    ? "text-rose-600 dark:text-rose-400"
    : accent
    ? "text-accent"
    : dim
    ? "text-muted"
    : "text-foreground";
  return (
    <div className="rounded-xl bg-background/40 border border-border/30 py-2">
      <div className={`text-xl font-bold ${color}`}>{value}</div>
      <div className="text-[10px] text-muted/70 mt-0.5">{label}</div>
    </div>
  );
}

function statusClass(status: string): string {
  switch (status) {
    case "success":
      return "bg-emerald-400/10 text-emerald-600 dark:text-emerald-400";
    case "failed":
      return "bg-rose-400/10 text-rose-600 dark:text-rose-400";
    case "skipped":
      return "bg-amber-400/10 text-amber-600 dark:text-amber-400";
    case "dryRun":
      return "bg-sky-400/10 text-sky-600 dark:text-sky-400";
    default:
      return "bg-muted/10 text-muted";
  }
}

function parseList(v: string): string[] {
  return v
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

/* 进度卡片 */
function ProgressCard({ progress }: { progress: Progress }) {
  const stage = STAGE_MAP[progress.stage] || { label: progress.stageLabel || progress.stage };
  // 计算百分比：按阶段映射表推算
  let pct = 0;
  if (progress.stage === "done") {
    pct = 100;
  } else if (progress.stage === "collecting" || progress.stage === "filtering") {
    pct = stage.pct ?? 0;
  } else if (progress.stage === "directory_organize" && progress.total > 0) {
    // 目录整理阶段占总进度 90% ~ 99%
    pct = 90 + Math.floor((progress.current / progress.total) * 9);
  } else if (stage.pct !== undefined) {
    pct = stage.pct;
  }
  if (pct < 0) pct = 0;
  if (pct > 100) pct = 100;

  const isDone = !progress.running && progress.stage === "done";
  const elapsedMs =
    progress.startedAt && progress.updatedAt
      ? (progress.finishedAt || progress.updatedAt) - progress.startedAt
      : 0;
  const elapsedText =
    elapsedMs > 60000
      ? `${Math.floor(elapsedMs / 60000)}分${Math.floor((elapsedMs % 60000) / 1000)}秒`
      : `${Math.max(0, Math.floor(elapsedMs / 1000))}秒`;

  return (
    <div
      className={`rounded-2xl border p-4 sm:p-5 ${
        isDone
          ? "border-emerald-400/30 bg-emerald-400/5"
          : progress.error
          ? "border-rose-400/30 bg-rose-400/5"
          : "border-accent/30 bg-accent/5"
      }`}
    >
      <div className="flex items-center gap-3 mb-3">
        {progress.running ? (
          <Loader2 className="h-5 w-5 animate-spin text-accent shrink-0" />
        ) : isDone ? (
          <Check className="h-5 w-5 text-emerald-600 dark:text-emerald-400 shrink-0" />
        ) : (
          <Activity className="h-5 w-5 text-accent shrink-0" />
        )}
        <div className="flex-1 min-w-0">
          <div className="flex flex-wrap items-baseline gap-2">
            <span className="text-sm font-semibold text-foreground">
              {isDone ? "本轮已完成" : `正在执行 · ${stage.label}`}
            </span>
            {progress.dryRun && (
              <span className="rounded bg-sky-400/10 text-sky-600 dark:text-sky-400 px-1.5 py-0.5 text-[10px] font-medium">
                预览模式
              </span>
            )}
            {!progress.manual && (
              <span className="rounded bg-amber-400/10 text-amber-600 dark:text-amber-400 px-1.5 py-0.5 text-[10px] font-medium">
                扫描自动触发
              </span>
            )}
          </div>
          {progress.currentDir && progress.running && (
            <div className="text-xs text-muted truncate mt-0.5">
              处理中：<span className="font-mono text-foreground/80">{progress.currentDir}</span>
            </div>
          )}
        </div>
        <span className="text-sm font-bold text-foreground tabular-nums">{pct}%</span>
      </div>

      {/* 进度条 */}
      <div className="h-2 rounded-full bg-background/60 overflow-hidden">
        <div
          className={`h-full rounded-full transition-all duration-500 ${
            isDone ? "bg-emerald-400" : progress.error ? "bg-rose-400" : "bg-accent"
          }`}
          style={{ width: `${pct}%` }}
        />
      </div>

      {/* 统计 */}
      <div className="mt-3 grid grid-cols-3 sm:grid-cols-6 gap-2 text-center text-xs">
        <MiniStat label="总项" value={progress.total} />
        <MiniStat label="已处理" value={progress.current} accent />
        <MiniStat label="目录整理" value={progress.directoryOrganized} accent />
        <MiniStat label="跳过" value={progress.skipped} dim />
        <MiniStat label="失败" value={progress.failed} error />
      </div>

      <div className="mt-2 text-[11px] text-muted/70 flex items-center gap-3">
        {progress.batchId && <span className="font-mono">{progress.batchId.slice(0, 16)}…</span>}
        <span>耗时 {elapsedText}</span>
        {progress.error && <span className="text-rose-600 dark:text-rose-400">· {progress.error}</span>}
      </div>
    </div>
  );
}

function MiniStat({
  label,
  value,
  accent,
  dim,
  error,
}: {
  label: string;
  value: number;
  accent?: boolean;
  dim?: boolean;
  error?: boolean;
}) {
  const color = error
    ? "text-rose-600 dark:text-rose-400"
    : accent
    ? "text-accent"
    : dim
    ? "text-muted"
    : "text-foreground";
  return (
    <div className="rounded-lg bg-background/40 border border-border/30 py-1.5">
      <div className={`text-base font-bold tabular-nums ${color}`}>{value}</div>
      <div className="text-[10px] text-muted/70 mt-0.5">{label}</div>
    </div>
  );
}
