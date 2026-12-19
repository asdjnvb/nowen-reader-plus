"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import {
  Activity,
  AlertTriangle,
  BookOpen,
  Check,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  Database,
  ExternalLink,
  FileDown,
  FileUp,
  Globe2,
  Layers3,
  Loader2,
  MinusCircle,
  Pencil,
  PlayCircle,
  Plus,
  PowerOff,
  RefreshCw,
  Search,
  ShieldAlert,
  ShieldCheck,
  Trash2,
  X,
  XCircle,
} from "lucide-react";
import {
  clearSourceCache,
  createSourceInstance,
  deleteSourceInstance,
  clearSourceGroup,
  createSourceGroup,
  downloadJSON,
  exportLegadoSources,
  fetchSourceCacheStats,
  fetchSourceCatalog,
  fetchSourceGroups,
  fetchSourceHealth,
  fetchSourceInstances,
  importLegadoFile,
  importLegadoJSON,
  importLegadoSubscription,
  renameSourceGroup,
  resetSourceHealth,
  searchSource,
  setGroupEnabled,
  setOnlineLibrary,
  setSourceEnabled,
  setSourceGroup,
  updateSourceInstance,
  verifySource,
  verifySources,
  type SourceBook,
  type SourceCacheStats,
  type SourceDescriptor,
  type SourceGroupInfo,
  type SourceHealthInfo,
  type SourceInstance,
  type SourceInstancePayload,
  type VerifyResult,
} from "@/api/sources";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import { loadSourceCatalogCache, saveSourceCatalogCache } from "@/lib/source-catalog-cache";
import { groupBuckets } from "@/lib/source-groups";
import { loadVerifySnapshot, saveVerifySnapshot } from "@/lib/source-verify-cache";
import { useSiteSettings } from "@/hooks/useSiteSettings";

interface FormState {
  name: string;
  baseUrl: string;
  enabled: boolean;
  adult: boolean;
  group: string;
  sourceJson: string;
  cookieStore: boolean;
}

const EMPTY_FORM: FormState = {
  name: "",
  baseUrl: "",
  enabled: true,
  adult: false,
  group: "",
  sourceJson: "",
  cookieStore: false,
};

/** 书源列表的「只看某个分组」筛选值。 */
const ALL_GROUPS = "__all__";

/**
 * 设置页「在线书源」的三个区块。
 * 早先用的是滚动锚点：页面十几屏长，点菜单只是滚一下，视觉上像没反应。
 * 现在改成真正的分区切换，一次只显示一块，点哪块就只有哪块。
 */
const TABS = [
  { id: "import", label: "导入书源", icon: FileUp },
  { id: "list", label: "书源列表", icon: Layers3 },
  { id: "health", label: "搜索健康", icon: Activity },
] as const;

type TabId = (typeof TABS)[number]["id"];

type RowStatus = "failed" | "warning" | "ok" | "unchecked";

const STATUS_ORDER: Record<RowStatus, number> = { failed: 0, warning: 1, unchecked: 2, ok: 3 };

const STATUS_META: Record<RowStatus, { label: string; className: string }> = {
  failed: { label: "未通过", className: "bg-rose-500/10 text-rose-600 dark:text-rose-400" },
  warning: { label: "通过（有警告）", className: "bg-amber-500/10 text-amber-600 dark:text-amber-300" },
  ok: { label: "通过", className: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-300" },
  unchecked: { label: "未校验", className: "bg-background text-muted" },
};

const HEALTH_FILTERS = [
  { id: "all", label: "全部" },
  { id: "failed", label: "未通过" },
  { id: "warning", label: "有警告" },
  { id: "ok", label: "通过" },
  { id: "unchecked", label: "未校验" },
] as const;

type HealthFilter = (typeof HEALTH_FILTERS)[number]["id"];

const CAPABILITY_LABELS: Record<string, string> = {
  search: "搜索",
  detail: "详情",
  manifest: "目录",
  content: "正文",
  image: "图片代理",
  explore: "发现",
};

function formatBytes(bytes: number): string {
  if (!bytes) return "0 B";
  const units = ["B", "KB", "MB", "GB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${value.toFixed(unit === 0 ? 0 : 1)} ${units[unit]}`;
}

function formatStamp(iso?: string): string {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return iso;
  return date.toLocaleString("zh-CN", {
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
  });
}

/**
 * 从书源的 baseUrl 得到可以安全在浏览器打开的站点首页。
 * 导入书源里常见「没写协议」「末尾带 #🎃 这类书源标记」的情况，这里统一补全并去掉 fragment。
 */
function sourceHomepage(baseUrl?: string): string | null {
  const raw = (baseUrl || "").trim();
  if (!raw) return null;
  const candidates = /^https?:\/\//i.test(raw) ? [raw] : [`https://${raw}`, `http://${raw}`];
  for (const candidate of candidates) {
    try {
      const url = new URL(candidate);
      if (url.protocol !== "http:" && url.protocol !== "https:") continue;
      url.hash = "";
      return url.toString();
    } catch {
      // 尝试下一个候选协议
    }
  }
  return null;
}

function Toggle({
  checked,
  onChange,
  label,
  description,
}: {
  checked: boolean;
  onChange: (value: boolean) => void;
  label: string;
  description?: string;
}) {
  return (
    <div className="flex items-center justify-between gap-4">
      <div>
        <div className="text-sm font-medium text-foreground">{label}</div>
        {description && <p className="mt-0.5 text-xs leading-5 text-muted">{description}</p>}
      </div>
      <button
        type="button"
        role="switch"
        aria-label={label}
        aria-checked={checked}
        onClick={() => onChange(!checked)}
        className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${checked ? "bg-accent" : "bg-muted/40"}`}
      >
        <span
          className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${checked ? "translate-x-5" : "translate-x-0"}`}
        />
      </button>
    </div>
  );
}

/**
 * 根据失败步骤推断错误类型，给出处置建议。
 * 站点/配置类问题通常无法靠改规则救回，建议停用或删除；
 * 搜索/详情/目录/正文类问题是规则失效，建议编辑修复。
 */
function diagnoseVerify(result: VerifyResult): { label: string; hint: string; action: "disable" | "edit" | "delete" } | null {
  if (result.ok) return null;
  const failed = result.steps.find((step) => !step.ok && !step.skipped);
  const message = (failed?.message || result.error || "").toLowerCase();
  switch (failed?.key) {
    case "config":
      return { label: "配置错误", hint: "书源规则无法解析，建议编辑修正或删除重建", action: "edit" };
    case "site":
      if (/404|410|域名|不存在|not found/.test(message)) {
        return { label: "站点失效", hint: "站点疑似已下线，建议删除", action: "delete" };
      }
      return { label: "站点不可达", hint: "站点临时无响应，建议先停用，稍后再校验", action: "disable" };
    case "search":
      return { label: "搜索规则失效", hint: "站点可达但搜索没匹配到，建议编辑搜索规则", action: "edit" };
    case "detail":
      return { label: "详情规则失效", hint: "搜索可用但详情解析失败，建议编辑详情规则", action: "edit" };
    case "manifest":
      return { label: "目录规则失效", hint: "目录解析失败，建议编辑目录规则", action: "edit" };
    case "content":
      return { label: "正文规则失效", hint: "正文解析失败，建议编辑正文规则", action: "edit" };
    default:
      return { label: "校验未通过", hint: "建议编辑规则或停用该书源", action: "disable" };
  }
}

interface VerifyReportProps {
  result: VerifyResult;
  instance: SourceInstance;
  onToggle: (instance: SourceInstance) => void;
  onDelete: (id: string) => void;
  onEdit: (instance: SourceInstance) => void;
  toggleBusy: boolean;
  saving: boolean;
}

/** 校验报告：逐项显示结果，并按错误类型给出一键停用/删除/启用/编辑。 */
function VerifyReport({ result, instance, onToggle, onDelete, onEdit, toggleBusy, saving }: VerifyReportProps) {
  const [confirmDelete, setConfirmDelete] = useState(false);
  const diagnosis = diagnoseVerify(result);
  return (
    <div className="mt-2 rounded-lg border border-border/60 bg-background p-3">
      <div className="flex flex-wrap items-center gap-2 text-xs">
        <span
          className={`inline-flex items-center gap-1 rounded px-2 py-0.5 ${
            result.ok
              ? "bg-emerald-500/10 text-emerald-600 dark:text-emerald-300"
              : "bg-rose-500/10 text-rose-600 dark:text-rose-400"
          }`}
        >
          {result.ok ? <CheckCircle2 className="h-3 w-3" /> : <XCircle className="h-3 w-3" />}
          {result.ok ? "校验通过" : "校验未通过"}
        </span>
        <span className="text-muted">评分 {result.score}</span>
        {result.checkedAt && <span className="text-muted/70">{formatStamp(result.checkedAt)}</span>}
        {result.error && <span className="text-rose-600 dark:text-rose-300">{result.error}</span>}
      </div>
      <ul className="mt-2 space-y-1.5">
        {result.steps.map((step) => (
          <li key={step.key} className="flex items-start gap-2 text-xs">
            {step.skipped ? (
              <MinusCircle className="mt-0.5 h-3.5 w-3.5 shrink-0 text-muted/60" />
            ) : step.warning ? (
              <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0 text-amber-500" />
            ) : step.ok ? (
              <CheckCircle2 className="mt-0.5 h-3.5 w-3.5 shrink-0 text-emerald-500" />
            ) : (
              <XCircle className="mt-0.5 h-3.5 w-3.5 shrink-0 text-rose-500" />
            )}
            <div className="min-w-0 flex-1">
              <span className="text-foreground">{step.name}</span>
              {step.message && <span className="ml-2 break-words text-muted">{step.message}</span>}
              {step.samples && step.samples.length > 0 && (
                <p className="mt-0.5 truncate text-[11px] text-muted/70">{step.samples.join(" / ")}</p>
              )}
            </div>
            <span className="shrink-0 text-[11px] text-muted/60">{step.durationMs}ms</span>
          </li>
        ))}
      </ul>

      {/* 按错误类型给一键处置；校验通过且已启用的源不显示。 */}
      {(diagnosis || !instance.enabled) && (
        <div className="mt-3 border-t border-border/60 pt-3">
          <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-[11px]">
            {diagnosis ? (
              <>
                <span className="font-medium text-rose-600 dark:text-rose-300">{diagnosis.label}</span>
                <span className="text-muted/80">{diagnosis.hint}</span>
              </>
            ) : (
              <span className="text-muted/80">校验通过，可启用该书源</span>
            )}
          </div>
          <div className="mt-2 flex flex-wrap items-center gap-1.5">
            <button
              type="button"
              disabled={toggleBusy}
              onClick={() => onToggle(instance)}
              className={`inline-flex items-center gap-1 rounded border px-2 py-1 text-[11px] transition disabled:opacity-40 ${
                (!instance.enabled) || (diagnosis && diagnosis.action === "disable")
                  ? "border-accent text-accent hover:bg-accent/10"
                  : "border-border text-muted hover:border-accent hover:text-accent"
              }`}
              title={instance.enabled ? "停用该书源" : "启用该书源"}
            >
              {toggleBusy ? <RefreshCw className="h-3.5 w-3.5 animate-spin" /> : instance.enabled ? <PowerOff className="h-3.5 w-3.5" /> : <PlayCircle className="h-3.5 w-3.5" />}
              {instance.enabled ? "停用" : "启用"}
            </button>
            <button
              type="button"
              onClick={() => onEdit(instance)}
              className={`inline-flex items-center gap-1 rounded border px-2 py-1 text-[11px] transition ${
                diagnosis?.action === "edit"
                  ? "border-accent text-accent hover:bg-accent/10"
                  : "border-border text-muted hover:border-accent hover:text-accent"
              }`}
              title="编辑书源规则"
            >
              <Pencil className="h-3.5 w-3.5" />
              编辑规则
            </button>
            {confirmDelete ? (
              <span className="inline-flex items-center gap-1">
                <button
                  type="button"
                  disabled={saving}
                  onClick={() => onDelete(instance.id)}
                  className={`inline-flex items-center gap-1 rounded px-2 py-1 text-[11px] font-medium text-white transition disabled:opacity-40 ${
                    diagnosis?.action === "delete" ? "bg-rose-600 hover:bg-rose-600/90" : "bg-rose-600/80 hover:bg-rose-600"
                  }`}
                >
                  <Trash2 className="h-3.5 w-3.5" />
                  确认删除
                </button>
                <button
                  type="button"
                  onClick={() => setConfirmDelete(false)}
                  className="flex h-6 w-6 items-center justify-center rounded text-muted hover:bg-card-hover hover:text-foreground"
                  title="取消"
                >
                  <X className="h-3.5 w-3.5" />
                </button>
              </span>
            ) : (
              <button
                type="button"
                onClick={() => setConfirmDelete(true)}
                className={`inline-flex items-center gap-1 rounded border px-2 py-1 text-[11px] transition ${
                  diagnosis?.action === "delete"
                    ? "border-rose-500 text-rose-600 hover:bg-rose-500/10"
                    : "border-border text-muted hover:border-rose-500 hover:text-rose-600"
                }`}
                title="删除这个书源"
              >
                <Trash2 className="h-3.5 w-3.5" />
                删除
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}

interface SourceEditorSectionProps {
  /** 空串表示新增，非空是正在编辑的书源 id。 */
  editingId: string;
  initial: FormState;
  saving: boolean;
  onSubmit: (form: FormState) => void;
  onCancel: () => void;
}

/**
 * 书源编辑表单。
 *
 * form 状态刻意留在组件内部：书源 JSON 动辄几百 KB，受控 textarea 每敲一个字都会
 * 重渲染。以前这份状态挂在面板上，连带 100 多个书源的分组列表一起重算，输入明显卡；
 * 状态下沉之后按键只重渲染这一个表单。
 */
function SourceEditorSection({ editingId, initial, saving, onSubmit, onCancel }: SourceEditorSectionProps) {
  const [form, setForm] = useState<FormState>(initial);
  const rootRef = useRef<HTMLElement>(null);

  // 列表很长，点「编辑」后表单可能落在视口外；挂载时滚到最近的位置。
  useEffect(() => {
    rootRef.current?.scrollIntoView({ block: "nearest", behavior: "smooth" });
  }, []);

  const updateForm = <K extends keyof FormState>(key: K, value: FormState[K]) => {
    setForm((current) => ({ ...current, [key]: value }));
  };

  return (
    <section ref={rootRef} className="rounded-lg border border-accent/50 bg-card p-5">
      <div className="flex items-center justify-between gap-3">
        <h3 className="text-sm font-semibold text-foreground">{editingId ? "编辑书源" : "新增书源"}</h3>
        <button
          type="button"
          onClick={onCancel}
          aria-label="关闭编辑"
          className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
        >
          <X className="h-4 w-4" />
        </button>
      </div>

      <div className="mt-4 grid gap-4 sm:grid-cols-2">
        <label className="text-sm text-foreground">
          名称
          <input
            value={form.name}
            onChange={(event) => updateForm("name", event.target.value)}
            placeholder="例如：我的书源"
            className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
          />
        </label>
        <label className="text-sm text-foreground">
          书源地址（bookSourceUrl）
          <input
            value={form.baseUrl}
            onChange={(event) => updateForm("baseUrl", event.target.value)}
            placeholder="https://example.com"
            className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
          />
        </label>
      </div>

      <div className="mt-5 grid gap-5 sm:grid-cols-2">
        <Toggle
          checked={form.enabled}
          onChange={(value) => updateForm("enabled", value)}
          label="启用"
          description="停用后普通用户无法搜索或阅读该书源。"
        />
        <Toggle
          checked={form.adult}
          onChange={(value) => updateForm("adult", value)}
          label="成人向书源"
          description="需要同时在「元数据与翻译」里开启成人向来源开关。"
        />
      </div>

      <div className="mt-4 rounded-lg border border-border/60 bg-background/50 p-3">
        <Toggle
          checked={form.cookieStore}
          onChange={(value) => updateForm("cookieStore", value)}
          label="Cookie 存储"
          description="开启后，本站下发的会话 Cookie 会被记住，用于应对频率风控。"
        />
        <p className="mt-2 text-xs leading-5 text-muted">
          使用提示：站点触发频率风控时会下发一次会话 Cookie 挑战（首个请求返回 403 并设置 Cookie，携带该 Cookie 后即可恢复）。
          在阅读 App 中如果遇到，可稍等约 30 秒重试，或开启该来源的 Cookie 存储。
        </p>
      </div>

      <label className="mt-5 block text-sm text-foreground">
        分组
        <input
          value={form.group}
          onChange={(event) => updateForm("group", event.target.value)}
          placeholder="例如：玄幻、都市；留空表示未分组"
          list="source-group-options"
          className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
        />
        <span className="mt-1 block text-xs text-muted">
          搜索和发现页可按分组筛选书源；校验只报告结果，不会自动停用书源或改动分组。
        </span>
      </label>

      <div className="mt-5 border-t border-border/50 pt-4">
        <h4 className="text-sm font-medium text-foreground">书源 JSON</h4>
        <p className="mt-1 text-xs leading-5 text-muted">
          粘贴开源阅读 3.0 书源 JSON（含 searchUrl、ruleSearch、ruleToc、ruleContent 等字段）。
        </p>
        <textarea
          value={form.sourceJson}
          onChange={(event) => updateForm("sourceJson", event.target.value)}
          placeholder={'{"bookSourceName":"...","bookSourceUrl":"...","bookSourceType":0,"enabled":true,"searchUrl":"...","ruleSearch":{...},"ruleToc":{...},"ruleContent":{...}}'}
          rows={8}
          spellCheck={false}
          autoComplete="off"
          className="mt-3 w-full rounded-lg border border-border bg-background px-3 py-2 font-mono text-xs text-foreground outline-none focus:border-accent"
        />
      </div>

      <div className="mt-5 flex justify-end gap-2">
        <button
          type="button"
          onClick={onCancel}
          className="inline-flex min-h-10 items-center rounded-lg px-4 text-sm text-muted transition-colors hover:bg-card-hover hover:text-foreground"
        >
          取消
        </button>
        <button
          type="button"
          disabled={saving}
          onClick={() => onSubmit(form)}
          className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
        >
          {saving ? <RefreshCw className="h-4 w-4 animate-spin" /> : <CheckCircle2 className="h-4 w-4" />}
          保存书源
        </button>
      </div>
    </section>
  );
}

export function SourceManagementPanel() {
  const toast = useToast();
  const siteSettings = useSiteSettings();
  const [tab, setTab] = useState<TabId>("import");
  const [loading, setLoading] = useState(true);
  const [instances, setInstances] = useState<SourceInstance[]>([]);
  const [providers, setProviders] = useState<SourceDescriptor[]>([]);
  const [cacheStats, setCacheStats] = useState<SourceCacheStats | null>(null);
  const [cacheBusy, setCacheBusy] = useState(false);
  /** 正在编辑的书源：id 为空串表示新增。表单状态放在 SourceEditorSection 里，
   *  这里只保留「打开哪一份」，避免按键时整页重渲染。 */
  const [editor, setEditor] = useState<{
    id: string;
    initial: FormState;
    options?: Record<string, string>;
  } | null>(null);
  const [saving, setSaving] = useState(false);
  const [deleteId, setDeleteId] = useState<string | null>(null);
  const [testId, setTestId] = useState<string | null>(null);
  const [testQuery, setTestQuery] = useState("");
  const [testResults, setTestResults] = useState<SourceBook[]>([]);
  const [tested, setTested] = useState(false);
  const [testBusy, setTestBusy] = useState(false);
  /** 测试搜索结果：本地维护书库状态与正在加入的书，避免每次都回源查询。 */
  const [testLibraryIds, setTestLibraryIds] = useState<Set<string>>(() => new Set());
  const [testPendingIds, setTestPendingIds] = useState<Set<string>>(() => new Set());
  const [testError, setTestError] = useState("");
  const [importTab, setImportTab] = useState<"json" | "url" | "file">("json");
  const [importJSON, setImportJSON] = useState("");
  const [importURL, setImportURL] = useState("");
  const [importFile, setImportFile] = useState<File | null>(null);
  const [importBusy, setImportBusy] = useState(false);
  /** 导出书源：选中的分组 key，"" 表示全部，buckets 里空 key 表示未分组。 */
  const [exportGroup, setExportGroup] = useState<string>(ALL_GROUPS);
  const [exportBusy, setExportBusy] = useState(false);
  const [verifyResults, setVerifyResults] = useState<Record<string, VerifyResult>>({});
  const [verifyRunAt, setVerifyRunAt] = useState("");
  const [verifyBusyId, setVerifyBusyId] = useState<string | null>(null);
  const [verifyAllBusy, setVerifyAllBusy] = useState(false);
  /** 批量校验的进度；一百多个源要跑几分钟，没有进度条会以为卡死了。 */
  const [verifyProgress, setVerifyProgress] = useState<{ done: number; total: number } | null>(null);
  const [verifyOpenId, setVerifyOpenId] = useState<string | null>(null);
  const [groups, setGroups] = useState<SourceGroupInfo[]>([]);
  const [health, setHealth] = useState<SourceHealthInfo[]>([]);
  const [groupBusy, setGroupBusy] = useState<string | null>(null);
  const [toggleBusyId, setToggleBusyId] = useState<string | null>(null);
  /** 校验报告「按错误类型批量处置」：当前正在处理的类型 key，null 表示空闲。 */
  const [batchDiagnosisBusy, setBatchDiagnosisBusy] = useState<string | null>(null);
  /** 批量删除的二次确认：记录正在确认的错误类型 key。 */
  const [batchDeleteConfirm, setBatchDeleteConfirm] = useState<string | null>(null);
  /** 书源列表当前选中的分组；ALL_GROUPS 表示看全部。 */
  const [groupTab, setGroupTab] = useState<string>(ALL_GROUPS);
  /** 折叠状态：默认全收起，27 个分组 × 108 个源一次铺开太长。 */
  const [openGroups, setOpenGroups] = useState<Set<string>>(new Set());
  /** 单个书源点开才显示地址与能力，行本身只留名字和按钮。 */
  const [openSourceId, setOpenSourceId] = useState<string | null>(null);
  /** 搜索健康页的筛选与关键词。 */
  const [healthFilter, setHealthFilter] = useState<HealthFilter>("all");
  const [healthQuery, setHealthQuery] = useState("");

  const load = useCallback(async () => {
    // 有快照就先画出来：只有真正的空列表才值得显示「加载中…」，否则每次
    // 改个分组、校验一个源，整页都闪一次转圈。
    const cached = loadSourceCatalogCache();
    if (cached && cached.instances.length > 0) {
      setProviders((current) => (current.length > 0 ? current : cached.providers));
      setInstances(cached.instances);
      if (cached.stats) setCacheStats(cached.stats);
      setLoading(false);
    } else {
      setLoading(true);
    }
    try {
      const [catalog, allInstances, stats] = await Promise.all([
        fetchSourceCatalog(),
        fetchSourceInstances(),
        fetchSourceCacheStats(),
      ]);
      setProviders(catalog.providers || []);
      setInstances(allInstances || []);
      setCacheStats(stats);
      // 实例里带着每个源完整的 legado JSON（近 900KB），塞进 localStorage
      // 又慢又占配额；快照只留渲染要用的字段。
      saveSourceCatalogCache({
        instances: (allInstances || []).map((item) => ({ ...item, options: undefined })),
        providers: catalog.providers || [],
        stats,
      });
      // 分组与健康度是附加信息：拿不到也不该让整个面板报错。
      const [groupResult, healthResult] = await Promise.allSettled([fetchSourceGroups(), fetchSourceHealth()]);
      if (groupResult.status === "fulfilled") setGroups(groupResult.value.groups || []);
      if (healthResult.status === "fulfilled") setHealth(healthResult.value);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "加载书源失败");
    } finally {
      setLoading(false);
    }
  }, [toast]);

  /**
   * 局部改一条书源。
   *
   * 分组、启停这类操作以前是「改完再 load()」：一次要重新拉上百个源的完整
   * legado JSON（近 1MB）、再整页重渲染，鼠标都能卡住。其实服务器已经改好了，
   * 只把内存里那一条改掉就够。
   */
  const patchInstance = useCallback((id: string, mutate: (item: SourceInstance) => SourceInstance) => {
    setInstances((current) => current.map((item) => (item.id === id ? mutate(item) : item)));
  }, []);

  /** 整组改（整组启停 / 整组移出）：按分组名批量改本地状态。 */
  const patchInstancesByGroup = useCallback((group: string, mutate: (item: SourceInstance) => SourceInstance) => {
    setInstances((current) => current.map((item) => ((item.group || "") === group ? mutate(item) : item)));
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  // 上次校验的结果跨刷新保留：跑一遍要几分钟，刷新就清零太亏。
  useEffect(() => {
    const snapshot = loadVerifySnapshot();
    if (!snapshot) return;
    const merged: Record<string, VerifyResult> = {};
    snapshot.results.forEach((result) => {
      merged[result.instanceId] = result;
    });
    setVerifyResults(merged);
    setVerifyRunAt(snapshot.at);
  }, []);

  const rememberVerify = useCallback(
    (next: Record<string, VerifyResult>, at: string) => {
      setVerifyResults(next);
      setVerifyRunAt(at);
      saveVerifySnapshot({ at, results: Object.values(next) });
    },
    [],
  );

  const toggleGroup = async (name: string, enabledCount: number) => {
    const nextEnabled = enabledCount === 0;
    setGroupBusy(name);
    try {
      const result = await setGroupEnabled(name, nextEnabled);
      patchInstancesByGroup(name, (item) => ({ ...item, enabled: nextEnabled }));
      toast.success(`分组「${name}」已${nextEnabled ? "启用" : "停用"} ${result.updated} 个书源`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "操作失败");
    } finally {
      setGroupBusy(null);
    }
  };

  const renameGroup = async (name: string) => {
    const next = window.prompt(`把分组「${name}」改名为：`, name);
    const trimmed = (next || "").trim();
    if (!trimmed || trimmed === name) return;
    setGroupBusy(name);
    try {
      const result = await renameSourceGroup(name, trimmed);
      toast.success(`已把 ${result.updated} 个书源改到「${trimmed}」`);
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "重命名失败");
    } finally {
      setGroupBusy(null);
    }
  };

  const dropGroup = async (name: string, total: number) => {
    if (!window.confirm(`删除分组「${name}」？组内 ${total} 个书源会保留，只是变成未分组。`)) {
      return;
    }
    setGroupBusy(name);
    try {
      const result = await clearSourceGroup(name);
      toast.success(`已清空分组，${result.updated} 个书源变为未分组`);
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "清空分组失败");
    } finally {
      setGroupBusy(null);
    }
  };

  /** 把历史遗留「校验失败」分组里的源一步恢复（启用 + 移出分组）。校验本身不再自动停用。 */
  const restoreFailedGroup = async (name: string, total: number) => {
    if (!window.confirm(`把「${name}」里的 ${total} 个书源重新启用，并移回未分组？`)) return;
    setGroupBusy(name);
    try {
      await setGroupEnabled(name, true);
      const result = await clearSourceGroup(name);
      patchInstancesByGroup(name, (item) => ({ ...item, enabled: true, group: "" }));
      toast.success(`已恢复 ${result.updated} 个书源`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "恢复失败");
    } finally {
      setGroupBusy(null);
    }
  };

  const reviveSource = async (row: SourceHealthInfo) => {
    setGroupBusy(row.instanceId);
    try {
      await resetSourceHealth(row.instanceId);
      toast.success(`已重置「${row.name}」的健康记录，下次搜索会重新尝试`);
      setHealth(await fetchSourceHealth().catch(() => health));
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "重置失败");
    } finally {
      setGroupBusy(null);
    }
  };

  /** 单个书源启停：校验报告里按错误类型由管理员决定是否启用/停用。 */
  const toggleSource = async (instance: SourceInstance) => {
    setToggleBusyId(instance.id);
    try {
      await setSourceEnabled(instance.id, !instance.enabled);
      patchInstance(instance.id, (item) => ({ ...item, enabled: !instance.enabled }));
      toast.success(`「${instance.name}」已${instance.enabled ? "停用" : "启用"}`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "操作失败");
    } finally {
      setToggleBusyId(null);
    }
  };

  // 书源按分组分桶：菜单、折叠区、行内下拉都读这一份，口径一致。
  // 手动建的空分组也要占一个位置，否则「新建分组」之后页面上什么都没变。
  const buckets = useMemo(() => {
    const base = groupBuckets(instances);
    const known = new Set(base.map((bucket) => bucket.key));
    const declared = groups
      .filter((group) => !known.has(group.name))
      .map((group) => ({ key: group.name, label: group.name, items: [] as SourceInstance[] }));
    if (declared.length === 0) return base;
    return [...base, ...declared].sort((a, b) => {
      if (!a.key) return 1;
      if (!b.key) return -1;
      return a.label.localeCompare(b.label, "zh-Hans-CN");
    });
  }, [instances, groups]);
  const visibleBuckets = useMemo(
    () => (groupTab === ALL_GROUPS ? buckets : buckets.filter((bucket) => bucket.key === groupTab)),
    [buckets, groupTab],
  );
  const groupNames = useMemo(() => {
    const names = new Set(groups.map((group) => group.name));
    buckets.forEach((bucket) => {
      if (bucket.key) names.add(bucket.key);
    });
    return Array.from(names).sort((a, b) => a.localeCompare(b, "zh-Hans-CN"));
  }, [groups, buckets]);

  const toggleBucket = (key: string) => {
    setOpenGroups((prev) => {
      const next = new Set(prev);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  };

  const assignGroup = async (instance: SourceInstance, value: string) => {
    let target = value;
    if (target === "__new__") {
      const input = window.prompt("新分组的名称（例如「小说」「漫画」「稳定源」）：", "");
      target = (input || "").trim();
      if (!target) return;
    }
    try {
      await setSourceGroup(instance.id, target);
      patchInstance(instance.id, (item) => ({ ...item, group: target }));
      toast.success(target ? `「${instance.name}」已归入分组「${target}」` : `「${instance.name}」已取消分组`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "设置分组失败");
    }
  };

  const createGroup = async () => {
    const input = window.prompt("新分组的名称（例如「小说」「漫画」「备用源」）：", "");
    const name = (input || "").trim();
    if (!name) return;
    try {
      await createSourceGroup(name);
      toast.success(`已创建分组「${name}」，在书源行右侧的下拉里就能把源放进去`);
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "创建分组失败");
    }
  };

  const providerMap = useMemo(() => {
    const map = new Map<string, SourceDescriptor>();
    providers.forEach((provider) => map.set(provider.id, provider));
    return map;
  }, [providers]);

  const openNew = () => {
    setTab("list");
    setEditor({ id: "", initial: { ...EMPTY_FORM } });
    setDeleteId(null);
    setTestId(null);
  };

  const openEdit = (instance: SourceInstance) => {
    setTab("list");
    setEditor({
      id: instance.id,
      initial: {
        name: instance.name,
        baseUrl: instance.baseUrl,
        enabled: instance.enabled,
        adult: Boolean(instance.adult),
        group: instance.group || "",
        sourceJson: instance.options?.legadoJson || "",
        cookieStore: instance.options?.cookieStore === "1",
      },
      options: instance.options,
    });
    setDeleteId(null);
    setTestId(null);
  };

  const closeEditor = () => {
    setEditor(null);
  };

  const handleSave = async (form: FormState) => {
    if (!form.name.trim() || !form.baseUrl.trim()) {
      toast.error("请填写书源名称和地址");
      return;
    }
    if (!/^https?:\/\//i.test(form.baseUrl.trim())) {
      toast.error("地址必须以 http:// 或 https:// 开头");
      return;
    }
    if (!form.sourceJson.trim()) {
      toast.error("请粘贴开源阅读 3.0 书源 JSON");
      return;
    }
    try {
      JSON.parse(form.sourceJson);
    } catch {
      toast.error("书源 JSON 格式不正确");
      return;
    }
    // Preserve adapter options we do not expose in this form (e.g. allowedHosts)
    // instead of replacing the whole map on every save.
    const nextOptions: Record<string, string> = { ...(editor?.options || {}) };
    nextOptions.legadoJson = form.sourceJson.trim();
    if (form.cookieStore) {
      nextOptions.cookieStore = "1";
    } else {
      delete nextOptions.cookieStore;
    }
    const payload: SourceInstancePayload = {
      provider: "legado",
      name: form.name.trim(),
      baseUrl: form.baseUrl.trim(),
      enabled: form.enabled,
      adult: form.adult,
      group: form.group.trim(),
      options: nextOptions,
    };
    setSaving(true);
    try {
      if (editor && editor.id) {
        await updateSourceInstance(editor.id, payload);
        toast.success("书源已更新");
      } else {
        await createSourceInstance(payload);
        toast.success("书源已添加");
      }
      closeEditor();
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "保存书源失败");
    } finally {
      setSaving(false);
    }
  };

  const handleDelete = async (id: string) => {
    setSaving(true);
    try {
      await deleteSourceInstance(id);
      toast.success("书源已删除");
      setDeleteId(null);
      if (testId === id) setTestId(null);
      if (editor?.id === id) closeEditor();
      if (verifyOpenId === id) setVerifyOpenId(null);
      if (verifyResults[id]) {
        const next = { ...verifyResults };
        delete next[id];
        rememberVerify(next, verifyRunAt || new Date().toISOString());
      }
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "删除书源失败");
    } finally {
      setSaving(false);
    }
  };

  const handleClearCache = async () => {
    setCacheBusy(true);
    try {
      await clearSourceCache();
      setCacheStats(await fetchSourceCacheStats());
      toast.success("在线书源缓存已清空");
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "清空缓存失败");
    } finally {
      setCacheBusy(false);
    }
  };

  const handleImport = async () => {
    setImportBusy(true);
    try {
      const result = importTab === "url"
        ? await importLegadoSubscription(importURL.trim())
        : importTab === "file"
          ? await importLegadoFile(importFile as File)
          : await importLegadoJSON(importJSON.trim());
      const added = result.imported?.length || 0;
      const skipped = result.skipped?.length || 0;
      const failed = result.errors?.length || 0;
      toast.success(`导入完成：新增 ${added}，跳过重复 ${skipped}，失败 ${failed}`);
      setImportJSON("");
      setImportURL("");
      setImportFile(null);
      await load();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "导入失败");
    } finally {
      setImportBusy(false);
    }
  };

  const handleExport = async () => {
    setExportBusy(true);
    try {
      // ALL_GROUPS 哨兵不传给后端（省略=全部）；真实分组的空 key 表示未分组，
      // 用后端约定的 __ungrouped__ 哨兵。
      const group = exportGroup === ALL_GROUPS ? undefined : (exportGroup || "__ungrouped__");
      const result = await exportLegadoSources(group);
      if (!result.count) {
        toast.error("该分组下没有可导出的书源");
        return;
      }
      const label = exportGroup === ALL_GROUPS ? "全部" : (exportGroup || "未分组");
      const safe = label.replace(/[\\/:*?"<>|]/g, "_");
      const stamp = new Date().toISOString().slice(0, 10);
      downloadJSON(`书源-${safe}-${stamp}.json`, result.sources);
      toast.success(`已导出 ${result.count} 个书源（${label}）`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "导出失败");
    } finally {
      setExportBusy(false);
    }
  };

  const runTest = async () => {
    if (!testId || !testQuery.trim()) {
      toast.error("请输入搜索关键词");
      return;
    }
    setTestBusy(true);
    setTestError("");
    try {
      const books = await searchSource(testId, testQuery.trim(), 1);
      setTestResults(books);
      setTestLibraryIds(
        new Set(books.filter((book) => book.inLibrary).map((book) => onlineComicId(testId, book.id))),
      );
      setTested(true);
    } catch (err) {
      setTestResults([]);
      setTested(true);
      setTestError(err instanceof Error ? err.message : "搜索失败");
    } finally {
      setTestBusy(false);
    }
  };

  const openTest = (instance: SourceInstance) => {
    setTab("list");
    setTestId(instance.id);
    // 测试搜索框现在内嵌在该书源行里，展开它才能看到。
    setOpenSourceId(instance.id);
    setTestQuery("");
    setTestResults([]);
    setTestLibraryIds(new Set());
    setTestPendingIds(new Set());
    setTestError("");
    setTested(false);
    setEditor(null);
  };

  /** 测试搜索结果一键加入 / 移出书库（在线书库）。 */
  const handleTestToggleLibrary = async (instanceId: string, book: SourceBook) => {
    const virtualId = onlineComicId(instanceId, book.id);
    if (testPendingIds.has(virtualId)) return;
    setTestPendingIds((prev) => new Set(prev).add(virtualId));
    try {
      const inLibrary = testLibraryIds.has(virtualId);
      const response = await setOnlineLibrary(virtualId, {
        inLibrary: !inLibrary,
        title: book.title,
        author: book.author,
        description: book.description,
        coverUrl: book.coverUrl,
        type: book.type,
      });
      const nowIn = response.inLibrary;
      setTestLibraryIds((prev) => {
        const next = new Set(prev);
        if (nowIn) next.add(virtualId);
        else next.delete(virtualId);
        return next;
      });
      toast.success(nowIn ? "已加入书库" : "已从书库移除");
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "操作失败，请重试");
    } finally {
      setTestPendingIds((prev) => {
        const next = new Set(prev);
        next.delete(virtualId);
        return next;
      });
    }
  };

  const handleVerify = async (instance: SourceInstance) => {
    setVerifyBusyId(instance.id);
    try {
      const result = await verifySource(instance.id);
      const next = { ...verifyResults, [instance.id]: result };
      rememberVerify(next, new Date().toISOString());
      setVerifyOpenId(instance.id);
      if (result.ok) {
        toast.success(`${instance.name} 校验通过（${result.score} 分）`);
      } else {
        const failed = result.steps.find((step) => !step.ok && !step.skipped);
        toast.error(`${instance.name} 校验未通过：${failed?.name || "未知步骤"} ${failed?.message || ""}`);
      }
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "校验失败");
    } finally {
      setVerifyBusyId(null);
    }
  };

  /**
   * 校验全部：分批发请求。服务端一次跑完全部书源会超过请求超时，
   * 分 12 个一批既能显示进度，也能让完成的结果立刻落进表里。
   */
  const handleVerifyAll = async () => {
    if (instances.length === 0) return;
    const ids = instances.map((instance) => instance.id);
    const batchSize = 12;
    setVerifyAllBusy(true);
    setVerifyProgress({ done: 0, total: ids.length });
    let collected: Record<string, VerifyResult> = { ...verifyResults };
    let done = 0;
    try {
      for (let start = 0; start < ids.length; start += batchSize) {
        const slice = ids.slice(start, start + batchSize);
        const results = await verifySources(slice);
        results.forEach((result) => {
          collected[result.instanceId] = result;
        });
        done = Math.min(start + slice.length, ids.length);
        const at = new Date().toISOString();
        collected = { ...collected };
        rememberVerify(collected, at);
        setVerifyProgress({ done, total: ids.length });
      }
      const values = Object.values(collected);
      const passed = values.filter((result) => result.ok).length;
      const failed = values.filter((result) => !result.ok).length;
      toast.success(`已校验 ${values.length} 个书源：${passed} 个通过，${failed} 个未通过`);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "批量校验失败");
    } finally {
      setVerifyAllBusy(false);
      setVerifyProgress(null);
    }
  };

  // 搜索健康页的行：实例 + 本次校验结果 + 搜索健康度，合成一份渲染数据。
  const healthRows = useMemo(() => {
    const healthMap = new Map<string, SourceHealthInfo>();
    health.forEach((row) => healthMap.set(row.instanceId, row));
    return instances.map((instance) => {
      const result = verifyResults[instance.id];
      const record = healthMap.get(instance.id);
      let status: RowStatus = "unchecked";
      if (result) {
        if (!result.ok) status = "failed";
        else if (result.steps.some((step) => step.warning)) status = "warning";
        else status = "ok";
      }
      return { instance, result, record, status };
    });
  }, [instances, verifyResults, health]);

  const healthCounts = useMemo(() => {
    const counts: Record<HealthFilter, number> = {
      all: healthRows.length,
      failed: 0,
      warning: 0,
      ok: 0,
      unchecked: 0,
    };
    healthRows.forEach((row) => {
      counts[row.status] += 1;
    });
    return counts;
  }, [healthRows]);

  const visibleHealthRows = useMemo(() => {
    const keyword = healthQuery.trim().toLowerCase();
    return healthRows
      .filter((row) => {
        if (healthFilter !== "all" && row.status !== healthFilter) return false;
        return true;
      })
      .filter((row) => {
        if (!keyword) return true;
        const haystack = `${row.instance.name} ${row.instance.group || ""} ${row.instance.baseUrl}`.toLowerCase();
        return haystack.includes(keyword);
      })
      .sort((a, b) => {
        const delta = STATUS_ORDER[a.status] - STATUS_ORDER[b.status];
        if (delta !== 0) return delta;
        return a.instance.name.localeCompare(b.instance.name, "zh-Hans-CN");
      });
  }, [healthRows, healthFilter, healthQuery]);

  const summary = useMemo(() => {
    const results = Object.values(verifyResults);
    const failed = results.filter((result) => !result.ok).length;
    const warned = results.filter((result) => result.ok && result.steps.some((step) => step.warning)).length;
    return {
      total: results.length,
      failed,
      warned,
      passed: results.length - failed - warned,
    };
  }, [verifyResults]);

  /**
   * 校验汇总：把未通过的书源按错误类型归并，供「按错误类型批量处置」使用。
   * 每组记下诊断标签、建议动作、涉及的书源及其当前启用状态——批量停用只
   * 作用于仍启用的，批量启用只作用于已停用的，避免无意义的重复请求。
   */
  const diagnosisBuckets = useMemo(() => {
    const byLabel = new Map<string, {
      label: string;
      hint: string;
      action: "disable" | "edit" | "delete";
      enabled: SourceInstance[];
      disabled: SourceInstance[];
    }>();
    instances.forEach((instance) => {
      const result = verifyResults[instance.id];
      if (!result) return;
      const diagnosis = diagnoseVerify(result);
      if (!diagnosis) return;
      let bucket = byLabel.get(diagnosis.label);
      if (!bucket) {
        bucket = {
          label: diagnosis.label,
          hint: diagnosis.hint,
          action: diagnosis.action,
          enabled: [],
          disabled: [],
        };
        byLabel.set(diagnosis.label, bucket);
      }
      (instance.enabled ? bucket.enabled : bucket.disabled).push(instance);
    });
    return Array.from(byLabel.values()).sort((a, b) => {
      const aTotal = a.enabled.length + a.disabled.length;
      const bTotal = b.enabled.length + b.disabled.length;
      return bTotal - aTotal || a.label.localeCompare(b.label, "zh");
    });
  }, [instances, verifyResults]);

  /** 按错误类型批量启停：只处理该类型下需要改变状态的书源。 */
  const batchToggleDiagnosis = async (bucket: (typeof diagnosisBuckets)[number], enabled: boolean) => {
    const targets = enabled ? bucket.disabled : bucket.enabled;
    if (targets.length === 0) return;
    setBatchDiagnosisBusy(bucket.label);
    let changed = 0;
    try {
      for (const instance of targets) {
        try {
          await setSourceEnabled(instance.id, enabled);
          patchInstance(instance.id, (item) => ({ ...item, enabled }));
          changed += 1;
        } catch (err) {
          toast.error(`「${instance.name}」操作失败：${err instanceof Error ? err.message : "未知错误"}`);
        }
      }
      if (changed > 0) {
        toast.success(`已${enabled ? "启用" : "停用"} ${changed} 个「${bucket.label}」书源`);
        setHealth(await fetchSourceHealth().catch(() => health));
      }
    } finally {
      setBatchDiagnosisBusy(null);
    }
  };

  /** 按错误类型批量删除：逐个删，失败的不影响已成功的，最后统一刷新列表。 */
  const batchDeleteDiagnosis = async (bucket: (typeof diagnosisBuckets)[number]) => {
    const targets = [...bucket.enabled, ...bucket.disabled];
    if (targets.length === 0) return;
    setBatchDiagnosisBusy(bucket.label);
    setBatchDeleteConfirm(null);
    let deleted = 0;
    const removedIds: string[] = [];
    try {
      for (const instance of targets) {
        try {
          await deleteSourceInstance(instance.id);
          removedIds.push(instance.id);
          deleted += 1;
        } catch (err) {
          toast.error(`「${instance.name}」删除失败：${err instanceof Error ? err.message : "未知错误"}`);
        }
      }
      if (removedIds.length > 0) {
        const next = { ...verifyResults };
        let removedAt = verifyRunAt;
        removedIds.forEach((id) => {
          delete next[id];
          if (testId === id) setTestId(null);
          if (editor?.id === id) closeEditor();
          if (verifyOpenId === id) setVerifyOpenId(null);
        });
        rememberVerify(next, removedAt || new Date().toISOString());
        await load();
        toast.success(`已删除 ${deleted} 个「${bucket.label}」书源`);
      }
    } finally {
      setBatchDiagnosisBusy(null);
    }
  };

  const hasAdultInstance = instances.some((instance) => instance.adult);
  const failedCount = summary.failed;

  return (
    <div className="space-y-4">
      <div>
        <h2 className="text-base font-semibold text-foreground">在线书源</h2>
        <p className="mt-1 text-sm text-muted">
          用开源阅读 / Legado 的规则书源直接从书站搜索、翻目录、读正文，内容按需缓存，不进书库也能先试读。
          书源描述的是「怎么从网页里取数据」，支持 CSS / XPath / JSONPath 与正则；不执行 JavaScript，动态渲染的站点用不了。
          出站请求受私网拦截与体积上限保护，配置了网络代理时同样走代理。
        </p>
      </div>

      {/* 区块切换：三块内容互斥显示，点哪块就只有哪块，不再靠滚动定位。 */}
      <div
        role="tablist"
        aria-label="在线书源区块"
        className="flex gap-1 rounded-lg border border-border bg-card p-1"
      >
          {TABS.map((item) => {
            const Icon = item.icon;
            const active = tab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                role="tab"
                aria-selected={active}
                onClick={() => setTab(item.id)}
                className={`inline-flex min-h-9 flex-1 items-center justify-center gap-1.5 whitespace-nowrap rounded-md px-2 text-xs font-medium transition-colors ${
                  active
                    ? "bg-accent text-white shadow-sm"
                    : "text-muted hover:bg-card-hover hover:text-foreground"
                }`}
              >
                <Icon className="h-3.5 w-3.5" />
                {item.label}
                {item.id === "list" && instances.length > 0 && (
                  <span
                    className={`rounded px-1.5 py-0.5 text-[10px] font-normal ${
                      active ? "bg-white/20 text-white" : "bg-card-hover text-muted"
                    }`}
                  >
                    {instances.length}
                  </span>
                )}
                {item.id === "health" && failedCount > 0 && (
                  <span
                    className={`rounded px-1.5 py-0.5 text-[10px] font-normal ${
                      active ? "bg-white/20 text-white" : "bg-rose-500/10 text-rose-600 dark:text-rose-400"
                    }`}
                  >
                    {failedCount}
                  </span>
                )}
              </button>
            );
          })}
      </div>

      {tab === "import" && (
        <section className="rounded-lg border border-border bg-card p-5">
          <div className="mb-4 flex items-center gap-2">
            <Globe2 className="h-4 w-4 text-accent" />
            <h3 className="text-sm font-semibold text-foreground">导入书源</h3>
          </div>
          <p className="mb-4 text-xs leading-5 text-muted">
            粘贴单个书源对象或整个书源数组，也可以填订阅地址、上传 JSON 文件。导入后在「书源列表」里启用，搜索页就能选它。
          </p>
          {hasAdultInstance && !siteSettings.adultSourcesEnabled && (
            <div className="mt-4 flex items-start gap-2 rounded-lg border border-amber-500/30 bg-amber-500/10 p-3 text-xs leading-5 text-amber-700 dark:text-amber-300">
              <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>已配置成人向书源，但「元数据与翻译」里的「启用成人向刮削源」尚未开启，这些书源目前无法访问。</span>
            </div>
          )}

          <div className="mt-5 flex gap-2 border-b border-border/60">
            {([
              ["json", "粘贴 JSON"],
              ["url", "订阅地址"],
              ["file", "上传文件"],
            ] as const).map(([item, label]) => (
              <button
                key={item}
                type="button"
                onClick={() => setImportTab(item)}
                className={`border-b-2 px-3 py-2 text-xs transition-colors ${
                  importTab === item
                    ? "border-accent text-accent"
                    : "border-transparent text-muted hover:text-foreground"
                }`}
              >
                {label}
              </button>
            ))}
          </div>
          <div className="mt-4">
            {importTab === "json" && (
              <textarea
                value={importJSON}
                onChange={(event) => setImportJSON(event.target.value)}
                placeholder={'粘贴单个书源对象或书源数组 JSON，例如 {"bookSourceName":"...","bookSourceUrl":"...","searchUrl":"...", ...}'}
                rows={5}
                className="w-full rounded-lg border border-border bg-background px-3 py-2 font-mono text-xs text-foreground outline-none focus:border-accent"
              />
            )}
            {importTab === "url" && (
              <input
                value={importURL}
                onChange={(event) => setImportURL(event.target.value)}
                placeholder="书源订阅地址（返回书源 JSON 列表）"
                className="h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
              />
            )}
            {importTab === "file" && (
              <input
                type="file"
                accept=".json,application/json"
                onChange={(event) => setImportFile(event.target.files?.[0] || null)}
                className="w-full text-xs text-foreground file:mr-3 file:rounded-lg file:border-0 file:bg-accent file:px-3 file:py-2 file:text-white"
              />
            )}
            <div className="mt-3 flex justify-end">
              <button
                type="button"
                disabled={importBusy || (importTab === "json" ? !importJSON.trim() : importTab === "url" ? !importURL.trim() : !importFile)}
                onClick={() => void handleImport()}
                className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
              >
                {importBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <FileUp className="h-4 w-4" />}
                导入书源
              </button>
            </div>
          </div>

          {/* 导出书源：导入的逆操作，按分组导出为开源阅读 3.0 兼容 JSON。 */}
          <div className="mt-5 border-t border-border/60 pt-4">
            <div className="mb-3 flex items-center gap-2">
              <FileDown className="h-4 w-4 text-accent" />
              <h4 className="text-sm font-semibold text-foreground">导出书源</h4>
            </div>
            <p className="mb-3 text-xs leading-5 text-muted">
              导出为开源阅读 3.0 书源 JSON，可重新导入本系统或阅读 App。按分组分别备份，规则与当前启用状态一并保留。
            </p>
            <div className="flex flex-wrap items-center gap-2">
              <select
                value={exportGroup}
                onChange={(event) => setExportGroup(event.target.value)}
                className="h-10 min-w-40 rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
              >
                <option value={ALL_GROUPS}>全部分组（{instances.length}）</option>
                {buckets
                  .filter((bucket) => bucket.key !== ALL_GROUPS)
                  .map((bucket) => (
                    <option key={bucket.key} value={bucket.key}>
                      {bucket.key ? bucket.label : "未分组"}（{bucket.items.length}）
                    </option>
                  ))}
              </select>
              <button
                type="button"
                disabled={exportBusy || instances.length === 0}
                onClick={() => void handleExport()}
                className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-border px-4 text-sm font-medium text-foreground transition-colors hover:bg-card-hover disabled:opacity-40"
              >
                {exportBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <FileDown className="h-4 w-4" />}
                导出书源
              </button>
            </div>
          </div>

          {/* 内容缓存并入本区块：它只是导入之后顺带要维护的一件事。 */}
          <div className="mt-5 border-t border-border/60 pt-4">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div className="flex items-center gap-2">
                <Database className="h-4 w-4 text-accent" />
                <h4 className="text-sm font-semibold text-foreground">内容缓存</h4>
                <span className="text-[11px] text-muted">目录、正文、图片按需缓存，清空后下次阅读会重新抓取</span>
              </div>
              <button
                type="button"
                disabled={cacheBusy}
                onClick={handleClearCache}
                className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-border px-3 text-xs text-foreground transition-colors hover:bg-card-hover disabled:opacity-40"
              >
                {cacheBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Trash2 className="h-4 w-4" />}
                清空缓存
              </button>
            </div>
            <div className="mt-3 grid gap-3 sm:grid-cols-3">
              {([
                ["章节目录", cacheStats?.manifests],
                ["正文", cacheStats?.contents],
                ["图片", cacheStats?.images],
              ] as const).map(([label, stat]) => (
                <div key={label} className="rounded-lg border border-border/60 bg-background p-3">
                  <div className="text-xs text-muted">{label}</div>
                  <div className="mt-1 text-sm font-medium text-foreground">
                    {stat ? `${stat.entries} 项 · ${formatBytes(stat.bytes)}` : "—"}
                  </div>
                </div>
              ))}
            </div>
          </div>
        </section>
      )}

      {tab === "list" && (
        <>
          {editor !== null && (
            <SourceEditorSection
              key={editor.id || "new"}
              editingId={editor.id}
              initial={editor.initial}
              saving={saving}
              onSubmit={handleSave}
              onCancel={closeEditor}
            />
          )}

          {editor === null && (
          <section className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <h3 className="text-sm font-semibold text-foreground">已配置书源（{instances.length}）</h3>
              <div className="flex flex-wrap items-center gap-2">
                {buckets.length > 1 && (
                  <select
                    value={groupTab}
                    onChange={(event) => setGroupTab(event.target.value)}
                    aria-label="只看某个分组"
                    className="h-10 rounded-lg border border-border bg-background px-2 text-xs text-foreground outline-none"
                  >
                    <option value={ALL_GROUPS}>全部分组（{instances.length}）</option>
                    {buckets.map((bucket) => (
                      <option key={bucket.key || "__ungrouped"} value={bucket.key}>
                        {bucket.label}（{bucket.items.length}）
                      </option>
                    ))}
                  </select>
                )}
                <button
                  type="button"
                  onClick={() => void createGroup()}
                  className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-border px-3 text-sm text-foreground transition-colors hover:bg-card-hover"
                >
                  <Layers3 className="h-4 w-4" />
                  新建分组
                </button>
                <button
                  type="button"
                  disabled={verifyAllBusy || instances.length === 0}
                  onClick={() => void handleVerifyAll()}
                  className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-border px-4 text-sm text-foreground transition-colors hover:bg-card-hover disabled:opacity-40"
                >
                  {verifyAllBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <ShieldCheck className="h-4 w-4" />}
                  {verifyAllBusy
                    ? `校验中 ${verifyProgress?.done ?? 0}/${verifyProgress?.total ?? 0}`
                    : "校验全部"}
                </button>
                <button
                  type="button"
                  onClick={openNew}
                  className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90"
                >
                  <Plus className="h-4 w-4" />
                  新增书源
                </button>
              </div>
            </div>

            {!loading && groups.length === 0 && instances.length > 0 && (
              <div className="rounded-lg border border-dashed border-border px-4 py-3 text-[11px] leading-5 text-muted">
                还没有分组。在下面任意书源右侧的分组下拉里选「+ 新建分组…」就能建一个；搜索页和发现页可以各自选一个分组，
                选择会记在本地。校验只报告结果，不会自动停用书源或改动分组。
              </div>
            )}

            {loading && instances.length === 0 ? (
              <div className="rounded-lg border border-border bg-card p-6 text-center text-sm text-muted">加载中…</div>
            ) : instances.length === 0 ? (
              <div className="rounded-lg border border-dashed border-border px-6 py-12 text-center">
                <Globe2 className="mx-auto h-8 w-8 text-muted" />
                <p className="mt-3 text-sm text-foreground">还没有配置书源</p>
                <p className="mt-1 text-xs text-muted">用「导入书源」批量导入，或点击「新增书源」粘贴单个开源阅读 3.0 书源。</p>
              </div>
            ) : (
              <div className="space-y-2">
                {visibleBuckets.map((bucket) => {
                  const enabledCount = bucket.items.filter((item) => item.enabled).length;
                  // 「看某一组」时那一组总是展开的；「全部」时按点击的折叠状态。
                  const open = groupTab !== ALL_GROUPS || openGroups.has(bucket.key);
                  const failing = bucket.items.filter(
                    (item) => (health.find((row) => row.instanceId === item.id)?.consecutiveFailures ?? 0) > 0,
                  ).length;
                  return (
                    <section
                      key={bucket.key || "__ungrouped"}
                      className="overflow-hidden rounded-lg border border-border bg-card"
                    >
                      <div className="flex flex-wrap items-center gap-2 px-3 py-2">
                        <button
                          type="button"
                          onClick={() => toggleBucket(bucket.key)}
                          aria-expanded={open}
                          className="flex min-w-[9rem] flex-1 items-center gap-2 text-left"
                        >
                          {open ? (
                            <ChevronDown className="h-4 w-4 shrink-0 text-muted" />
                          ) : (
                            <ChevronRight className="h-4 w-4 shrink-0 text-muted" />
                          )}
                          <span className="whitespace-nowrap text-sm font-semibold text-foreground">{bucket.label}</span>
                          <span className="shrink-0 text-[11px] text-muted">
                            {enabledCount}/{bucket.items.length} 可用
                          </span>
                          {bucket.key === "校验失败" && (
                            <span className="inline-flex shrink-0 items-center gap-1 rounded bg-amber-500/10 px-2 py-0.5 text-[11px] text-amber-600 dark:text-amber-300">
                              <AlertTriangle className="h-3 w-3" />
                              历史校验失败
                            </span>
                          )}
                          {failing > 0 && (
                            <span className="shrink-0 text-[11px] text-amber-600 dark:text-amber-300">
                              {failing} 个连续失败
                            </span>
                          )}
                        </button>
                        {bucket.key !== "" && (
                          <div className="flex flex-wrap items-center gap-1">
                            <button
                              type="button"
                              disabled={groupBusy === bucket.key}
                              onClick={() => void toggleGroup(bucket.key, enabledCount)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                            >
                              {enabledCount === 0 ? (
                                <PlayCircle className="h-3.5 w-3.5" />
                              ) : (
                                <PowerOff className="h-3.5 w-3.5" />
                              )}
                              {enabledCount === 0 ? "启用整组" : "停用整组"}
                            </button>
                            {bucket.key === "校验失败" && (
                              <button
                                type="button"
                                disabled={groupBusy === bucket.key}
                                onClick={() => void restoreFailedGroup(bucket.key, bucket.items.length)}
                                className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                              >
                                <RefreshCw className="h-3.5 w-3.5" />
                                恢复并移出
                              </button>
                            )}
                            <button
                              type="button"
                              disabled={groupBusy === bucket.key}
                              onClick={() => void renameGroup(bucket.key)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                            >
                              <Pencil className="h-3.5 w-3.5" />
                              重命名
                            </button>
                            <button
                              type="button"
                              disabled={groupBusy === bucket.key}
                              onClick={() => void dropGroup(bucket.key, bucket.items.length)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-rose-400 hover:text-rose-500 disabled:opacity-40"
                            >
                              <Trash2 className="h-3.5 w-3.5" />
                              删除分组
                            </button>
                          </div>
                        )}
                      </div>

                      {open && (
                        <div className="space-y-2 border-t border-border/60 bg-background/40 p-2">
                          {bucket.items.length === 0 && (
                            <p className="px-2 py-3 text-center text-[11px] text-muted">
                              空分组：用书源行右侧的分组下拉把源放进来
                            </p>
                          )}
                          {bucket.items.map((instance) => {
                            const descriptor = providerMap.get(instance.provider);
                            const expanded = openSourceId === instance.id;
                            const result = verifyResults[instance.id];
                            const homepage = sourceHomepage(instance.baseUrl);
                            return (
                              <div key={instance.id} className="rounded-lg border border-border/70 bg-card">
                                <div className="flex flex-wrap items-center gap-2 px-2.5 py-2">
                                  <button
                                    type="button"
                                    onClick={() => setOpenSourceId(expanded ? null : instance.id)}
                                    className="flex min-w-0 flex-1 items-center gap-2 text-left"
                                    title="展开详情"
                                  >
                                    {expanded ? (
                                      <ChevronDown className="h-4 w-4 shrink-0 text-muted" />
                                    ) : (
                                      <ChevronRight className="h-4 w-4 shrink-0 text-muted" />
                                    )}
                                    <span
                                      className={`truncate text-sm ${
                                        instance.enabled ? "font-medium text-foreground" : "text-muted line-through"
                                      }`}
                                    >
                                      {instance.name}
                                    </span>
                                    <span className="shrink-0 rounded bg-background px-1.5 py-0.5 text-[11px] text-muted">
                                      {descriptor?.name || instance.provider}
                                    </span>
                                    {!instance.enabled && (
                                      <span className="shrink-0 rounded bg-background px-1.5 py-0.5 text-[11px] text-muted">
                                        已停用
                                      </span>
                                    )}
                                    {result && (
                                      <span
                                        className={`shrink-0 rounded px-1.5 py-0.5 text-[11px] ${
                                          result.ok
                                            ? "bg-emerald-500/10 text-emerald-600 dark:text-emerald-300"
                                            : "bg-rose-500/10 text-rose-600 dark:text-rose-400"
                                        }`}
                                      >
                                        {result.ok ? "校验通过" : "校验未通过"}
                                      </span>
                                    )}
                                    {instance.adult && (
                                      <span className="inline-flex shrink-0 items-center gap-1 rounded bg-rose-500/10 px-1.5 py-0.5 text-[11px] text-rose-600 dark:text-rose-300">
                                        <ShieldAlert className="h-3 w-3" />
                                        成人向
                                      </span>
                                    )}
                                  </button>
                                  <select
                                    value={instance.group || ""}
                                    onChange={(event) => void assignGroup(instance, event.target.value)}
                                    onClick={(event) => event.stopPropagation()}
                                    title="设置分组"
                                    className={`max-w-[9rem] rounded px-1.5 py-0.5 text-xs outline-none ${
                                      instance.group ? "bg-accent/10 text-accent" : "bg-background text-muted"
                                    }`}
                                  >
                                    <option value="">未分组</option>
                                    {groupNames.map((name) => (
                                      <option key={name} value={name}>
                                        {name}
                                      </option>
                                    ))}
                                    <option value="__new__">+ 新建分组…</option>
                                  </select>
                                  <div className="flex items-center gap-1">
                                    {homepage ? (
                                      <a
                                        href={homepage}
                                        target="_blank"
                                        rel="noopener noreferrer"
                                        title="在浏览器打开书源"
                                        aria-label={`在浏览器打开 ${instance.name}`}
                                        className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
                                      >
                                        <ExternalLink className="h-4 w-4" />
                                      </a>
                                    ) : (
                                      <button
                                        type="button"
                                        disabled
                                        title="该书源没有可用的网址"
                                        aria-label={`${instance.name} 没有可用的网址`}
                                        className="flex h-8 w-8 items-center justify-center rounded-lg text-muted/40"
                                      >
                                        <ExternalLink className="h-4 w-4" />
                                      </button>
                                    )}
                                    <button
                                      type="button"
                                      disabled={verifyBusyId === instance.id}
                                      onClick={() => void handleVerify(instance)}
                                      title="校验书源"
                                      className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-40"
                                    >
                                      {verifyBusyId === instance.id ? (
                                        <RefreshCw className="h-4 w-4 animate-spin" />
                                      ) : (
                                        <ShieldCheck className="h-4 w-4" />
                                      )}
                                    </button>
                                    <button
                                      type="button"
                                      onClick={() => openTest(instance)}
                                      title="测试搜索"
                                      className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
                                    >
                                      <Search className="h-4 w-4" />
                                    </button>
                                    <button
                                      type="button"
                                      onClick={() => openEdit(instance)}
                                      title="编辑"
                                      className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
                                    >
                                      <Pencil className="h-4 w-4" />
                                    </button>
                                    {deleteId === instance.id ? (
                                      <button
                                        type="button"
                                        disabled={saving}
                                        onClick={() => void handleDelete(instance.id)}
                                        className="inline-flex h-8 items-center rounded-lg bg-rose-600 px-2 text-[11px] font-medium text-white transition-colors hover:bg-rose-600/90 disabled:opacity-40"
                                      >
                                        确认删除
                                      </button>
                                    ) : (
                                      <button
                                        type="button"
                                        onClick={() => setDeleteId(instance.id)}
                                        title="删除"
                                        className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-rose-500/10 hover:text-rose-600"
                                      >
                                        <Trash2 className="h-4 w-4" />
                                      </button>
                                    )}
                                  </div>
                                </div>
                                {expanded && (
                                  <div className="space-y-2 border-t border-border/60 px-3 py-2">
                                    {homepage ? (
                                      <a
                                        href={homepage}
                                        target="_blank"
                                        rel="noopener noreferrer"
                                        title="在浏览器打开书源"
                                        className="inline-flex max-w-full items-center gap-1 text-xs text-accent hover:underline"
                                      >
                                        <span className="break-all">{instance.baseUrl}</span>
                                        <ExternalLink className="h-3 w-3 shrink-0" />
                                      </a>
                                    ) : (
                                      <p className="break-all text-xs text-muted">{instance.baseUrl || "未配置网址"}</p>
                                    )}
                                    {descriptor && descriptor.capabilities.length > 0 && (
                                      <div className="flex flex-wrap gap-1.5">
                                        {descriptor.capabilities.map((capability) => (
                                          <span
                                            key={capability}
                                            className="rounded border border-border/60 px-1.5 py-0.5 text-[11px] text-muted"
                                          >
                                            {CAPABILITY_LABELS[capability] || capability}
                                          </span>
                                        ))}
                                      </div>
                                    )}
                                    {result && (
                                      <VerifyReport
                                        result={result}
                                        instance={instance}
                                        onToggle={toggleSource}
                                        onDelete={handleDelete}
                                        onEdit={openEdit}
                                        toggleBusy={toggleBusyId === instance.id}
                                        saving={saving}
                                      />
                                    )}
                                    {testId === instance.id && (
                                      <div className="rounded-lg border border-border bg-background/60 p-3">
                                        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                                          <div className="flex items-center gap-2">
                                            <Search className="h-4 w-4 text-accent" />
                                            <span className="text-xs font-semibold text-foreground">测试搜索</span>
                                          </div>
                                          <button
                                            type="button"
                                            onClick={() => setTestId(null)}
                                            aria-label="关闭测试"
                                            className="flex h-7 w-7 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
                                          >
                                            <X className="h-4 w-4" />
                                          </button>
                                        </div>
                                        <div className="flex gap-2">
                                          <input
                                            value={testQuery}
                                            onChange={(event) => setTestQuery(event.target.value)}
                                            onKeyDown={(event) => {
                                              if (event.key === "Enter") void runTest();
                                            }}
                                            placeholder="输入书名关键词"
                                            className="h-10 min-w-0 flex-1 rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
                                          />
                                          <button
                                            type="button"
                                            disabled={testBusy}
                                            onClick={runTest}
                                            className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
                                          >
                                            {testBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Search className="h-4 w-4" />}
                                            搜索
                                          </button>
                                        </div>
                                        {testError && (
                                          <p className="mt-3 rounded-lg border border-rose-500/30 bg-rose-500/10 px-3 py-2 text-xs leading-5 text-rose-600 dark:text-rose-300">
                                            {testError}
                                          </p>
                                        )}
                                        {tested && !testError && (
                                          <div className="mt-3">
                                            {testResults.length === 0 ? (
                                              <p className="rounded-lg border border-dashed border-border px-4 py-6 text-center text-xs text-muted">
                                                没有找到匹配的作品
                                              </p>
                                            ) : (
                                              <ul className="divide-y divide-border/60 overflow-hidden rounded-lg border border-border">
                                                {testResults.slice(0, 10).map((book, index) => {
                                                  const virtualId = onlineComicId(testId || "", book.id);
                                                  const readHref = `/online/${virtualId}`;
                                                  const inLibrary = testLibraryIds.has(virtualId);
                                                  const pending = testPendingIds.has(virtualId);
                                                  return (
                                                    <li key={`${book.id}-${index}`} className="flex flex-wrap items-center gap-2 bg-background px-3 py-2.5">
                                                      <Link
                                                        href={readHref}
                                                        className="flex min-w-0 flex-1 items-center gap-2 text-left transition hover:text-accent"
                                                        title="打开阅读"
                                                      >
                                                        <BookOpen className="h-4 w-4 shrink-0 text-muted" />
                                                        <span className="min-w-0 flex-1 truncate text-sm text-foreground">{book.title}</span>
                                                        {book.author && <span className="shrink-0 text-xs text-muted">{book.author}</span>}
                                                        <span className="shrink-0 rounded bg-card px-2 py-0.5 text-xs text-muted">
                                                          {book.type === "comic" ? "漫画" : "小说"}
                                                        </span>
                                                      </Link>
                                                      <div className="flex shrink-0 items-center gap-1.5">
                                                        <button
                                                          type="button"
                                                          disabled={pending}
                                                          onClick={() => void handleTestToggleLibrary(testId || "", book)}
                                                          aria-pressed={inLibrary}
                                                          className={`inline-flex items-center gap-1 rounded-lg border px-2 py-1 text-[11px] transition disabled:opacity-60 ${
                                                            inLibrary
                                                              ? "border-accent/40 bg-accent/10 text-accent hover:bg-accent/15"
                                                              : "border-border text-muted hover:border-accent hover:text-accent"
                                                          }`}
                                                        >
                                                          {pending ? (
                                                            <Loader2 className="h-3 w-3 animate-spin" />
                                                          ) : inLibrary ? (
                                                            <Check className="h-3 w-3" />
                                                          ) : (
                                                            <Plus className="h-3 w-3" />
                                                          )}
                                                          {inLibrary ? "已在书库" : "加入书库"}
                                                        </button>
                                                        <Link
                                                          href={readHref}
                                                          className="inline-flex items-center rounded-lg border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent"
                                                        >
                                                          阅读
                                                        </Link>
                                                      </div>
                                                    </li>
                                                  );
                                                })}
                                              </ul>
                                            )}
                                          </div>
                                        )}
                                      </div>
                                    )}
                                  </div>
                                )}
                              </div>
                            );
                          })}
                        </div>
                      )}
                    </section>
                  );
                })}
              </div>
            )}
          </section>
          )}

        </>
      )}

      {tab === "health" && (
        <section className="space-y-3">
          <div className="rounded-lg border border-border bg-card p-4">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div className="flex items-center gap-2">
                <Activity className="h-4 w-4 text-accent" />
                <h3 className="text-sm font-semibold text-foreground">搜索健康</h3>
              </div>
              <button
                type="button"
                disabled={verifyAllBusy || instances.length === 0}
                onClick={() => void handleVerifyAll()}
                className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
              >
                {verifyAllBusy ? <RefreshCw className="h-4 w-4 animate-spin" /> : <ShieldCheck className="h-4 w-4" />}
                {verifyAllBusy
                  ? `校验中 ${verifyProgress?.done ?? 0}/${verifyProgress?.total ?? 0}`
                  : summary.total > 0
                    ? "重新校验全部"
                    : "校验全部"}
              </button>
            </div>
            <p className="mt-2 text-xs leading-5 text-muted">
              一次校验会逐个访问站点、搜索、拉详情与目录，跑完把每个源的结果留在这里。校验只报告结果，不会自动停用书源或暂停搜索；
              下方「按错误类型批量处置」把同类问题的源归在一起，可整批停用、启用或删除，也可在这张表里逐个改分组或重试。
            </p>
            <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-4">
              {([
                ["本次校验", summary.total, "text-foreground"],
                ["通过", summary.passed, "text-emerald-600 dark:text-emerald-300"],
                ["有警告", summary.warned, "text-amber-600 dark:text-amber-300"],
                ["未通过", summary.failed, "text-rose-600 dark:text-rose-300"],
              ] as const).map(([label, value, tone]) => (
                <div key={label} className="rounded-lg border border-border/60 bg-background px-3 py-2">
                  <div className="text-[11px] text-muted">{label}</div>
                  <div className={`mt-0.5 text-lg font-semibold ${tone}`}>{value}</div>
                </div>
              ))}
            </div>
            <p className="mt-2 text-[11px] text-muted/80">
              {verifyRunAt ? `结果时间 ${formatStamp(verifyRunAt)}` : "还没有校验结果，点右上角跑一遍（全部书源约需几分钟）"}
            </p>
            {verifyAllBusy && verifyProgress && verifyProgress.total > 0 && (
              <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-background">
                <div
                  className="h-full rounded-full bg-accent transition-all"
                  style={{ width: `${Math.round((verifyProgress.done / verifyProgress.total) * 100)}%` }}
                />
              </div>
            )}

            {/* 按错误类型批量处置：把同类问题的书源归在一起，一次停用/启用/删除。 */}
            {diagnosisBuckets.length > 0 && (
              <div className="mt-4 border-t border-border/60 pt-3">
                <div className="flex items-center gap-2">
                  <ShieldAlert className="h-4 w-4 text-rose-500" />
                  <h4 className="text-xs font-semibold text-foreground">按错误类型批量处置</h4>
                  <span className="text-[11px] text-muted/70">
                    共 {diagnosisBuckets.reduce((sum, bucket) => sum + bucket.enabled.length + bucket.disabled.length, 0)} 个未通过的书源
                  </span>
                </div>
                <div className="mt-2 space-y-2">
                  {diagnosisBuckets.map((bucket) => {
                    const total = bucket.enabled.length + bucket.disabled.length;
                    const busy = batchDiagnosisBusy === bucket.label;
                    const deleting = batchDeleteConfirm === bucket.label;
                    return (
                      <div
                        key={bucket.label}
                        className="rounded-lg border border-border/60 bg-background px-3 py-2.5"
                      >
                        <div className="flex flex-wrap items-center gap-x-2 gap-y-1">
                          <span className="rounded bg-rose-500/10 px-1.5 py-0.5 text-[11px] font-medium text-rose-600 dark:text-rose-300">
                            {bucket.label}
                          </span>
                          <span className="text-[11px] text-muted">{total} 个</span>
                          <span className="text-[11px] text-muted/70">{bucket.hint}</span>
                          <span className="ml-auto text-[10px] text-muted/60">
                            启用 {bucket.enabled.length} · 停用 {bucket.disabled.length}
                          </span>
                        </div>
                        <div className="mt-2 flex flex-wrap items-center gap-1.5">
                          {bucket.enabled.length > 0 && (
                            <button
                              type="button"
                              disabled={busy}
                              onClick={() => void batchToggleDiagnosis(bucket, false)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-rose-500 hover:text-rose-600 disabled:opacity-40"
                            >
                              <PowerOff className="h-3.5 w-3.5" />
                              {busy ? "处理中…" : `全部停用（${bucket.enabled.length}）`}
                            </button>
                          )}
                          {bucket.disabled.length > 0 && (
                            <button
                              type="button"
                              disabled={busy}
                              onClick={() => void batchToggleDiagnosis(bucket, true)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                            >
                              <PlayCircle className="h-3.5 w-3.5" />
                              {busy ? "处理中…" : `全部启用（${bucket.disabled.length}）`}
                            </button>
                          )}
                          {deleting ? (
                            <span className="inline-flex items-center gap-1">
                              <button
                                type="button"
                                disabled={busy}
                                onClick={() => void batchDeleteDiagnosis(bucket)}
                                className="inline-flex items-center gap-1 rounded bg-rose-600 px-2 py-1 text-[11px] font-medium text-white transition hover:bg-rose-600/90 disabled:opacity-40"
                              >
                                <Trash2 className="h-3.5 w-3.5" />
                                {busy ? "删除中…" : `确认删除 ${total} 个`}
                              </button>
                              <button
                                type="button"
                                disabled={busy}
                                onClick={() => setBatchDeleteConfirm(null)}
                                className="flex h-6 w-6 items-center justify-center rounded text-muted hover:bg-card-hover hover:text-foreground"
                                title="取消"
                              >
                                <X className="h-3.5 w-3.5" />
                              </button>
                            </span>
                          ) : (
                            <button
                              type="button"
                              disabled={busy}
                              onClick={() => setBatchDeleteConfirm(bucket.label)}
                              className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-rose-500 hover:text-rose-600 disabled:opacity-40"
                            >
                              <Trash2 className="h-3.5 w-3.5" />
                              全部删除（{total}）
                            </button>
                          )}
                        </div>
                      </div>
                    );
                  })}
                </div>
              </div>
            )}
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <div className="flex flex-wrap gap-1">
              {HEALTH_FILTERS.map((item) => (
                <button
                  key={item.id}
                  type="button"
                  onClick={() => setHealthFilter(item.id)}
                  className={`rounded-full border px-2.5 py-1 text-[11px] transition-colors ${
                    healthFilter === item.id
                      ? "border-accent bg-accent/10 text-accent"
                      : "border-border text-muted hover:text-foreground"
                  }`}
                >
                  {item.label}
                  <span className="ml-1 text-muted/70">{healthCounts[item.id]}</span>
                </button>
              ))}
            </div>
            <div className="relative ml-auto">
              <Search className="pointer-events-none absolute left-2 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted" />
              <input
                value={healthQuery}
                onChange={(event) => setHealthQuery(event.target.value)}
                placeholder="按名称 / 分组 / 地址筛选"
                className="h-8 w-56 rounded-lg border border-border bg-background pl-7 pr-2 text-xs text-foreground outline-none focus:border-accent"
              />
            </div>
          </div>

          {loading && instances.length === 0 ? (
            <div className="rounded-lg border border-border bg-card p-6 text-center text-sm text-muted">加载中…</div>
          ) : visibleHealthRows.length === 0 ? (
            <div className="rounded-lg border border-dashed border-border px-6 py-10 text-center text-xs text-muted">
              {instances.length === 0 ? "还没有配置书源" : "当前筛选下没有书源"}
            </div>
          ) : (
            <div className="space-y-2">
              {visibleHealthRows.map(({ instance, result, record, status }) => {
                const meta = STATUS_META[status];
                const expanded = verifyOpenId === instance.id;
                const failedStep = result?.steps.find((step) => !step.ok && !step.skipped) || null;
                const warnedStep = result?.steps.find((step) => step.warning) || null;
                const note = failedStep
                  ? `${failedStep.name}：${failedStep.message || "失败"}`
                  : warnedStep
                    ? `${warnedStep.name}：${warnedStep.message || "无结果"}`
                    : record?.lastError || "";
                return (
                  <div key={instance.id} className="rounded-lg border border-border bg-card">
                    <div className="flex flex-wrap items-center gap-2 px-3 py-2">
                      <button
                        type="button"
                        onClick={() => setVerifyOpenId(expanded ? null : instance.id)}
                        aria-expanded={expanded}
                        className="flex min-w-0 flex-1 flex-wrap items-center gap-x-2 gap-y-1 text-left"
                      >
                        {expanded ? (
                          <ChevronDown className="h-4 w-4 shrink-0 text-muted" />
                        ) : (
                          <ChevronRight className="h-4 w-4 shrink-0 text-muted" />
                        )}
                        <span
                          className={`max-w-[42%] truncate text-sm ${
                            instance.enabled ? "font-medium text-foreground" : "text-muted line-through"
                          }`}
                        >
                          {instance.name}
                        </span>
                        <span className={`shrink-0 rounded px-1.5 py-0.5 text-[11px] ${meta.className}`}>
                          {meta.label}
                        </span>
                        {result && <span className="shrink-0 text-[11px] text-muted">{result.score} 分</span>}
                        {!instance.enabled && (
                          <span className="shrink-0 text-[11px] text-muted/70">已停用</span>
                        )}
                      </button>
                      <div className="flex flex-wrap items-center gap-1">
                        <select
                          value={instance.group || ""}
                          onChange={(event) => void assignGroup(instance, event.target.value)}
                          title="设置分组"
                          className={`max-w-[8rem] rounded px-1.5 py-0.5 text-[11px] outline-none ${
                            instance.group ? "bg-accent/10 text-accent" : "bg-background text-muted"
                          }`}
                        >
                          <option value="">未分组</option>
                          {groupNames.map((name) => (
                            <option key={name} value={name}>
                              {name}
                            </option>
                          ))}
                          <option value="__new__">+ 新建分组…</option>
                        </select>
                        <button
                          type="button"
                          disabled={verifyBusyId === instance.id}
                          onClick={() => void handleVerify(instance)}
                          title="重新校验这一个书源"
                          className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                        >
                          {verifyBusyId === instance.id ? (
                            <RefreshCw className="h-3.5 w-3.5 animate-spin" />
                          ) : (
                            <ShieldCheck className="h-3.5 w-3.5" />
                          )}
                          校验
                        </button>
                        <button
                          type="button"
                          disabled={toggleBusyId === instance.id}
                          onClick={() => void toggleSource(instance)}
                          title={instance.enabled ? "停用该书源" : "启用该书源"}
                          className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                        >
                          {toggleBusyId === instance.id ? (
                            <RefreshCw className="h-3.5 w-3.5 animate-spin" />
                          ) : instance.enabled ? (
                            <PowerOff className="h-3.5 w-3.5" />
                          ) : (
                            <PlayCircle className="h-3.5 w-3.5" />
                          )}
                          {instance.enabled ? "停用" : "启用"}
                        </button>
                        {record && record.consecutiveFailures > 0 && (
                          <button
                            type="button"
                            disabled={groupBusy === instance.id}
                            onClick={() => void reviveSource(record)}
                            title="清空连续失败记录（仅诊断信息，书源始终参与搜索）"
                            className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                          >
                            <RefreshCw className="h-3.5 w-3.5" />
                            重置健康度
                          </button>
                        )}
                        <button
                          type="button"
                          onClick={() => openEdit(instance)}
                          title="编辑书源规则"
                          className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent"
                        >
                          <Pencil className="h-3.5 w-3.5" />
                          编辑
                        </button>
                        {deleteId === instance.id ? (
                          <span className="inline-flex items-center gap-1">
                            <button
                              type="button"
                              disabled={saving}
                              onClick={() => void handleDelete(instance.id)}
                              className="inline-flex items-center gap-1 rounded bg-rose-600 px-2 py-1 text-[11px] font-medium text-white transition hover:bg-rose-600/90 disabled:opacity-40"
                            >
                              {saving ? <RefreshCw className="h-3.5 w-3.5 animate-spin" /> : <Trash2 className="h-3.5 w-3.5" />}
                              确认删除
                            </button>
                            <button
                              type="button"
                              onClick={() => setDeleteId(null)}
                              title="取消"
                              className="inline-flex h-6 w-6 items-center justify-center rounded text-muted transition hover:bg-card-hover hover:text-foreground"
                            >
                              <X className="h-3.5 w-3.5" />
                            </button>
                          </span>
                        ) : (
                          <button
                            type="button"
                            onClick={() => setDeleteId(instance.id)}
                            title="删除这个书源"
                            className="inline-flex items-center gap-1 rounded border border-border px-2 py-1 text-[11px] text-muted transition hover:border-rose-500 hover:text-rose-600"
                          >
                            <Trash2 className="h-3.5 w-3.5" />
                            删除
                          </button>
                        )}
                      </div>
                    </div>
                    {((record?.consecutiveFailures ?? 0) > 0 || (note && !expanded)) && (
                      <div className="flex flex-wrap items-center gap-x-2 gap-y-1 px-3 pb-2 text-[11px] leading-5">
                        {record && record.consecutiveFailures > 0 && (
                          <span className="shrink-0 text-amber-600 dark:text-amber-300">
                            连续失败 {record.consecutiveFailures} 次（不影响搜索）
                          </span>
                        )}
                        {note && !expanded && (
                          <span className="min-w-0 flex-1 truncate text-muted/80">{note}</span>
                        )}
                      </div>
                    )}
                    {expanded && (
                      <div className="space-y-2 border-t border-border/60 px-3 py-2">
                        <p className="break-all text-xs text-muted">{instance.baseUrl}</p>
                        {record && (
                          <p className="text-[11px] leading-5 text-muted">
                            搜索成功 {record.success} 次 · 失败 {record.failure} 次
                            {record.avgLatencyMs ? ` · 平均 ${Math.round(record.avgLatencyMs)}ms` : ""}
                            {record.lastOkAt ? ` · 最近成功 ${formatStamp(record.lastOkAt)}` : ""}
                            {record.lastFailAt ? ` · 最近失败 ${formatStamp(record.lastFailAt)}` : ""}
                          </p>
                        )}
                        {result ? (
                          <VerifyReport
                            result={result}
                            instance={instance}
                            onToggle={toggleSource}
                            onDelete={handleDelete}
                            onEdit={openEdit}
                            toggleBusy={toggleBusyId === instance.id}
                            saving={saving}
                          />
                        ) : (
                          <p className="rounded-lg border border-dashed border-border px-3 py-4 text-center text-[11px] text-muted">
                            这个源还没有校验结果，点上面的「校验」或右上角「校验全部」
                          </p>
                        )}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </section>
      )}

      <datalist id="source-group-options">
        {Array.from(new Set(instances.map((item) => (item.group || "").trim()).filter(Boolean))).map(
          (group) => (
            <option key={group} value={group} />
          ),
        )}
      </datalist>
    </div>
  );
}

export default SourceManagementPanel;
