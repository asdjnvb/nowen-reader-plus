"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { useSearchParams } from "next/navigation";
import {
  AlertCircle,
  CheckCircle,
  ChevronDown,
  Database,
  Globe,
  Languages,
  RefreshCw,
  Save,
  Type,
  Undo2,
  WandSparkles,
} from "lucide-react";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";
import { apiPath } from "@/lib/base-path";
import { TranslationSettingsCard } from "@/components/TranslationSettingsCard";
import MetadataTranslationTool from "@/components/MetadataTranslationTool";

/** 刮削数据源（来自 /api/metadata/providers），用于设置页的独立启停。 */
interface ScrapeProvider {
  id: string;
  displayName: string;
  contentType: string;
  enabled: boolean;
  adult: boolean;
}

/** 本面板负责的站点配置子集：刮削来源、数据源、出站代理、语言与标签字形。 */
interface MetadataConfig {
  language: string;
  scraperEnabled: boolean;
  adultSourcesEnabled: boolean;
  localMetadataEnabled: boolean;
  /** 被站点关闭的刮削数据源 ID 列表；空数组表示全部可用。 */
  metadataDisabledSources: string[];
  // 出站代理（刮削 + 在线书源共用同一地址，各自开关）：地址回显为掩码，密码是否已配置单独标记。
  metadataProxy: string;
  metadataProxyPasswordSet: boolean;
  metadataProxyEnabled: boolean;
  /** 在线书源是否复用同一个代理。 */
  sourceProxyEnabled: boolean;
  metadataProxyBypass: string;
  metadataProxyFromEnv: boolean;
  /** 实际生效的地址（掩码），空表示当前直连。 */
  metadataProxyEffective: string;
  /** 已保存地址不合法时的原因。 */
  metadataProxyError: string;
  tagScript: "off" | "t2s" | "s2t";
  titleScript: "off" | "t2s" | "s2t";
  // 哔咔刮削源：密码只回传「是否已配置」，输入框留空表示不修改。
  bikaEmail: string;
  bikaPasswordSet: boolean;
  bikaApi: string;
  // 禁漫（JM）可选域名覆盖；留空使用内置域名轮询。
  jmApi: string;
  jmImage: string;
}

const DEFAULT_CONFIG: MetadataConfig = {
  language: "auto",
  scraperEnabled: true,
  adultSourcesEnabled: false,
  localMetadataEnabled: true,
  metadataDisabledSources: [],
  metadataProxy: "",
  metadataProxyPasswordSet: false,
  metadataProxyEnabled: true,
  sourceProxyEnabled: true,
  metadataProxyBypass: "",
  metadataProxyFromEnv: false,
  metadataProxyEffective: "",
  metadataProxyError: "",
  tagScript: "off",
  titleScript: "off",
  bikaEmail: "",
  bikaPasswordSet: false,
  bikaApi: "",
  jmApi: "",
  jmImage: "",
};

function normalizeConfig(data: Partial<MetadataConfig>): MetadataConfig {
  return { ...DEFAULT_CONFIG, ...data };
}

/**
 * 把代理地址里的密码换成 ***，与后端保存后的回显保持一致。
 * 只用于「保存成功后立刻更新界面」，真实掩码以后端返回为准。
 */
function maskProxyPassword(raw: string): string {
  if (!raw) return "";
  try {
    const parsed = new URL(raw.includes("://") ? raw : `http://${raw}`);
    const credentials = parsed.username
      ? `${parsed.username}:${parsed.password ? "***" : ""}@`
      : "";
    return `${parsed.protocol}//${credentials}${parsed.host}`;
  } catch {
    return raw;
  }
}

/** 判断地址里是否带了真实密码（掩码占位符不算）。 */
function hasProxyPassword(raw: string): boolean {
  if (!raw) return false;
  try {
    const parsed = new URL(raw.includes("://") ? raw : `http://${raw}`);
    return parsed.password !== "" && parsed.password !== "***";
  } catch {
    return false;
  }
}

/** 分区：一次只渲染一块，页面才不会被撑长。 */
type SectionId = "scraper" | "proxy" | "language" | "translate" | "batchTranslate";

const SECTIONS: { id: SectionId; label: string; icon: typeof Database }[] = [
  { id: "scraper", label: "刮削", icon: Database },
  { id: "proxy", label: "网络代理", icon: Globe },
  { id: "language", label: "语言标签", icon: Type },
  { id: "translate", label: "翻译引擎", icon: Languages },
  { id: "batchTranslate", label: "批量翻译", icon: WandSparkles },
];

/** 统一开关外观，避免每处重复一长串 class。 */
function Toggle({ label, checked, onChange }: { label: string; checked: boolean; onChange: () => void }) {
  return (
    <button
      type="button"
      role="switch"
      aria-label={label}
      aria-checked={checked}
      onClick={onChange}
      className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${checked ? "bg-accent" : "bg-muted/40"}`}
    >
      <span
        className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${checked ? "translate-x-5" : "translate-x-0"}`}
      />
    </button>
  );
}

/** 一行「标题 + 说明 + 开关」，可带顶部分隔线。 */
function ToggleRow({
  title,
  description,
  checked,
  onChange,
  divided,
}: {
  title: string;
  description: string;
  checked: boolean;
  onChange: () => void;
  divided?: boolean;
}) {
  return (
    <div className={`flex items-center justify-between gap-4 ${divided ? "mt-4 border-t border-border/50 pt-4" : ""}`}>
      <div>
        <div className="text-sm font-medium text-foreground">{title}</div>
        <p className="mt-1 text-xs leading-5 text-muted">{description}</p>
      </div>
      <Toggle label={title} checked={checked} onChange={onChange} />
    </div>
  );
}

/** 可折叠区块：默认收起，点标题行展开。 */
function Collapsible({
  title,
  hint,
  badge,
  open,
  onToggle,
  children,
}: {
  title: string;
  hint?: string;
  badge?: string;
  open: boolean;
  onToggle: () => void;
  children: ReactNode;
}) {
  return (
    <div className="mt-4 border-t border-border/50 pt-4">
      <button type="button" onClick={onToggle} className="flex w-full items-start justify-between gap-3 text-left">
        <div className="min-w-0">
          <div className="flex flex-wrap items-center gap-2">
            <span className="text-sm font-medium text-foreground">{title}</span>
            {badge && <span className="rounded-full bg-card-hover px-2 py-0.5 text-[11px] text-muted">{badge}</span>}
          </div>
          {hint && <p className="mt-1 text-xs leading-5 text-muted">{hint}</p>}
        </div>
        <ChevronDown className={`mt-0.5 h-4 w-4 shrink-0 text-muted transition-transform ${open ? "rotate-180" : ""}`} />
      </button>
      {open && <div className="mt-3">{children}</div>}
    </div>
  );
}

export function MetadataSettingsPanel() {
  const searchParams = useSearchParams();
  const [config, setConfig] = useState<MetadataConfig | null>(null);
  const [savedConfig, setSavedConfig] = useState<MetadataConfig | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [converting, setConverting] = useState(false);
  // 当前分区；切换不丢失未保存的修改（状态都在本组件里）。
  const [section, setSection] = useState<SectionId>("scraper");
  // 折叠状态：数据源列表与成人源账号默认收起，页面才不会被撑长。
  const [sourcesOpen, setSourcesOpen] = useState(false);
  const [adultOpen, setAdultOpen] = useState(false);
  // 哔咔密码只存在输入框里，保存成功后清空，不进入 config 状态。
  const [bikaPassword, setBikaPassword] = useState("");
  // 刮削数据源列表（含成人源），用于逐个启停。
  const [providers, setProviders] = useState<ScrapeProvider[]>([]);
  // 代理连通性测试的临时结果（不落库）。
  const [proxyTest, setProxyTest] = useState<{
    ok: boolean;
    latencyMs: number;
    status: number;
    error?: string;
    note?: string;
  } | null>(null);
  const [proxyTesting, setProxyTesting] = useState(false);
  const [proxyTestTarget, setProxyTestTarget] = useState("");
  const [convertMessage, setConvertMessage] = useState<{ type: "ok" | "error"; text: string } | null>(null);
  const scraperRef = useRef<HTMLDivElement>(null);

  const loadConfig = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const res = await fetch(apiPath("/api/site-settings"), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const next = normalizeConfig(await res.json());
      setConfig(next);
      setSavedConfig(next);
    } catch (err) {
      setError(err instanceof Error ? err.message : "加载元数据设置失败");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadConfig();
  }, [loadConfig]);

  // 数据源列表：仅刮削开启时拉取（后端该接口要求 scraper 已启用）。
  useEffect(() => {
    if (loading || !config?.scraperEnabled) {
      setProviders([]);
      return;
    }
    let cancelled = false;
    (async () => {
      try {
        const res = await fetch(apiPath("/api/metadata/providers"), { credentials: "include" });
        if (!res.ok) return;
        const data = await res.json();
        if (!cancelled) setProviders(Array.isArray(data.providers) ? data.providers : []);
      } catch {
        /* 拉取失败时保持空列表，界面给出提示 */
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [loading, config?.scraperEnabled]);

  // 从导航栏「内容刮削已关闭」跳进来时，回到刮削分区并滚到视野中间。
  useEffect(() => {
    if (loading || searchParams.get("highlight") !== "scraperEnabled") return;
    setSection("scraper");
    const timer = window.setTimeout(() => {
      scraperRef.current?.scrollIntoView({ behavior: "smooth", block: "center" });
    }, 80);
    return () => window.clearTimeout(timer);
  }, [loading, searchParams]);

  const dirty = Boolean(config && savedConfig && JSON.stringify(config) !== JSON.stringify(savedConfig));

  useEffect(() => {
    if (!dirty) return;
    const warn = (event: BeforeUnloadEvent) => event.preventDefault();
    window.addEventListener("beforeunload", warn);
    return () => window.removeEventListener("beforeunload", warn);
  }, [dirty]);

  const update = <K extends keyof MetadataConfig>(key: K, value: MetadataConfig[K]) => {
    setConfig((current) => (current ? { ...current, [key]: value } : current));
    setSaved(false);
  };

  /** 启停单个刮削数据源：只维护「被禁用」列表，默认全部启用。 */
  const setSourceEnabled = (id: string, enabled: boolean) => {
    setConfig((current) => {
      if (!current) return current;
      const rest = current.metadataDisabledSources.filter((s) => s !== id);
      return { ...current, metadataDisabledSources: enabled ? rest : [...rest, id] };
    });
    setSaved(false);
  };

  /** 测试当前填写的代理是否可用（未保存也能测，试错不会污染配置）。 */
  const handleTestProxy = async () => {
    if (!config) return;
    setProxyTesting(true);
    setProxyTest(null);
    try {
      const res = await fetch(apiPath("/api/metadata/proxy-test"), {
        method: "POST",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          proxy: config.metadataProxy.trim(),
          target: proxyTestTarget.trim(),
        }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
      setProxyTest({
        ok: Boolean(data.ok),
        latencyMs: Number(data.latencyMs || 0),
        status: Number(data.status || 0),
        error: data.error || undefined,
        note: data.note || undefined,
      });
    } catch (err) {
      setProxyTest({
        ok: false,
        latencyMs: 0,
        status: 0,
        error: err instanceof Error ? err.message : "测试失败",
      });
    } finally {
      setProxyTesting(false);
    }
  };

  const handleSave = async () => {
    if (!config) return;
    setSaving(true);
    setError(null);
    try {
      // 只提交本面板负责的字段：站点配置拆成两个页签后，互不覆盖。
      const res = await fetch(apiPath("/api/site-settings"), {
        method: "PUT",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          language: config.language,
          scraperEnabled: config.scraperEnabled,
          adultSourcesEnabled: config.adultSourcesEnabled,
          localMetadataEnabled: config.localMetadataEnabled,
          metadataDisabledSources: config.metadataDisabledSources,
          metadataProxy: config.metadataProxy.trim(),
          metadataProxyEnabled: config.metadataProxyEnabled,
          sourceProxyEnabled: config.sourceProxyEnabled,
          metadataProxyBypass: config.metadataProxyBypass.trim(),
          tagScript: config.tagScript,
          titleScript: config.titleScript,
          bikaEmail: config.bikaEmail.trim(),
          bikaApi: config.bikaApi.trim(),
          jmApi: config.jmApi.trim(),
          jmImage: config.jmImage.trim(),
          // 留空表示不修改已保存的密码。
          ...(bikaPassword ? { bikaPassword } : {}),
        }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const next: MetadataConfig = {
        ...config,
        bikaEmail: config.bikaEmail.trim(),
        bikaApi: config.bikaApi.trim(),
        jmApi: config.jmApi.trim(),
        jmImage: config.jmImage.trim(),
        bikaPasswordSet: config.bikaPasswordSet || bikaPassword !== "",
        // 保存后立刻把密码换成掩码，避免明文停在输入框里。
        metadataProxy: maskProxyPassword(config.metadataProxy.trim()),
        metadataProxyBypass: config.metadataProxyBypass.trim(),
        metadataProxyPasswordSet:
          config.metadataProxyPasswordSet || hasProxyPassword(config.metadataProxy.trim()),
        metadataProxyError: "",
        metadataProxyEffective: maskProxyPassword(config.metadataProxy.trim()),
      };
      setConfig(next);
      setSavedConfig(next);
      setBikaPassword("");
      setSaved(true);
      invalidateSiteSettings();
      window.setTimeout(() => setSaved(false), 2000);
    } catch (err) {
      setError(err instanceof Error ? err.message : "保存失败");
    } finally {
      setSaving(false);
    }
  };

  const handleConvertExistingTags = async () => {
    if (!config || config.tagScript === "off") return;
    setConverting(true);
    setConvertMessage(null);
    try {
      const res = await fetch(apiPath("/api/tags/convert-script"), {
        method: "POST",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mode: config.tagScript }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
      const renamed = Number(data.renamed || 0);
      const merged = Number(data.merged || 0);
      const genres = Number(data.genres || 0);
      const parts: string[] = [];
      if (renamed > 0) parts.push(`已转换 ${renamed} 个标签${merged > 0 ? `，其中 ${merged} 个与已有标签合并` : ""}`);
      if (genres > 0) parts.push(`同步转换 ${genres} 条类型`);
      setConvertMessage({
        type: "ok",
        text: parts.length > 0 ? parts.join("；") : "没有需要转换的标签或类型",
      });
    } catch (err) {
      setConvertMessage({ type: "error", text: err instanceof Error ? err.message : "转换失败" });
    } finally {
      setConverting(false);
    }
  };

  if (loading) {
    return <div className="py-12 text-center text-sm text-muted">加载中…</div>;
  }

  if (!config) {
    return (
      <div className="rounded-lg border border-red-500/30 bg-red-500/5 p-6 text-center">
        <AlertCircle className="mx-auto h-8 w-8 text-red-500" />
        <h2 className="mt-3 text-sm font-semibold text-foreground">元数据设置加载失败</h2>
        <p className="mt-1 text-xs text-muted">{error}</p>
        <button onClick={loadConfig} className="mt-4 inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white">
          <RefreshCw className="h-4 w-4" />
          重试
        </button>
      </div>
    );
  }

  const enabledCount = providers.filter((p) => !config.metadataDisabledSources.includes(p.id)).length;
  const proxyOn = Boolean(config.metadataProxyEffective) && (config.metadataProxyEnabled || config.sourceProxyEnabled);

  // 分区角标：不点进去也能看到关键状态。
  const badges: Record<SectionId, string | undefined> = {
    scraper: config.scraperEnabled ? (providers.length > 0 ? `${enabledCount}/${providers.length}` : undefined) : "已关闭",
    proxy: proxyOn ? "已生效" : "直连",
    language: config.tagScript === "off" ? undefined : config.tagScript === "t2s" ? "繁→简" : "简→繁",
    translate: undefined,
    batchTranslate: undefined,
  };

  return (
    <div className="max-w-2xl space-y-4">
      <div>
        <h2 className="text-base font-semibold text-foreground">元数据与翻译</h2>
        <p className="mt-1 text-sm text-muted">
          刮削、数据源、出站代理、标签字形、翻译引擎与批量翻译。切换分区
          <strong className="font-medium text-foreground">不会丢失未保存的修改</strong>。
        </p>
      </div>

      {error && (
        <div className="flex items-center gap-2 rounded-lg border border-red-500/30 bg-red-500/5 px-4 py-3 text-sm text-red-500">
          <AlertCircle className="h-4 w-4" />
          {error}
        </div>
      )}

      {/* 分区切换：一次只渲染一块，页面长度可控 */}
      <div role="tablist" aria-label="元数据设置分区" className="flex gap-1 rounded-lg border border-border bg-card p-1">
        {SECTIONS.map((item) => {
          const Icon = item.icon;
          const active = section === item.id;
          return (
            <button
              key={item.id}
              type="button"
              role="tab"
              aria-selected={active}
              onClick={() => setSection(item.id)}
              className={`inline-flex min-h-9 flex-1 items-center justify-center gap-1.5 whitespace-nowrap rounded-md px-2 text-xs font-medium transition-colors ${
                active ? "bg-accent text-white shadow-sm" : "text-muted hover:bg-card-hover hover:text-foreground"
              }`}
            >
              <Icon className="h-3.5 w-3.5" />
              {item.label}
              {badges[item.id] && (
                <span
                  className={`rounded px-1.5 py-0.5 text-[10px] font-normal ${
                    active ? "bg-white/20 text-white" : "bg-card-hover text-muted"
                  }`}
                >
                  {badges[item.id]}
                </span>
              )}
            </button>
          );
        })}
      </div>

      {section === "scraper" && (
        <section id="metadata-scraper" className="rounded-lg border border-border bg-card p-5">
          <div className="mb-4 flex items-center gap-2">
            <Database className="h-4 w-4 text-accent" />
            <h3 className="text-sm font-semibold text-foreground">刮削与数据源</h3>
          </div>
          <div ref={scraperRef}>
            <ToggleRow
              title="启用内容刮削"
              description="允许系统从在线来源获取封面、简介和标签。"
              checked={config.scraperEnabled}
              onChange={() => update("scraperEnabled", !config.scraperEnabled)}
            />
            <ToggleRow
              divided
              title="自动读取本地元数据"
              description="新入库时读取包内 ComicInfo.xml / epub OPF，启动时也会对缺少元数据的作品回填一次（只补空字段、不改标题）。关闭后元数据只由手动刮削或手动编辑提供。"
              checked={config.localMetadataEnabled}
              onChange={() => update("localMetadataEnabled", !config.localMetadataEnabled)}
            />
            <ToggleRow
              divided
              title="启用成人向刮削源"
              description="默认关闭。开启后才会使用 Bika / 禁漫等成人向元数据来源，结果会标记为成人内容。"
              checked={config.adultSourcesEnabled}
              onChange={() => update("adultSourcesEnabled", !config.adultSourcesEnabled)}
            />
          </div>

          <Collapsible
            title="刮削数据源"
            hint={
              config.scraperEnabled
                ? "关闭的源不参与搜索与批量刮削，也不会出现在可选源列表和详情页面板里。"
                : "开启「启用内容刮削」后，可在这里单独启停数据源。"
            }
            badge={providers.length > 0 ? `${enabledCount}/${providers.length} 启用` : undefined}
            open={sourcesOpen}
            onToggle={() => setSourcesOpen((v) => !v)}
          >
            {providers.length === 0 ? (
              <p className="text-xs text-muted">{config.scraperEnabled ? "正在读取数据源…" : "刮削总开关已关闭。"}</p>
            ) : (
              <div className="grid gap-2 sm:grid-cols-2">
                {providers.map((p) => {
                  const disabledBySite = config.metadataDisabledSources.includes(p.id);
                  const blockedByAdult = p.adult && !config.adultSourcesEnabled;
                  return (
                    <div
                      key={p.id}
                      className={`flex items-center justify-between gap-3 rounded-lg border px-3 py-2.5 transition-colors ${
                        disabledBySite ? "border-border/40 bg-card/40" : "border-border"
                      }`}
                    >
                      <div className="min-w-0">
                        <div className="flex flex-wrap items-center gap-1.5">
                          <span className={`truncate text-sm ${disabledBySite ? "text-muted" : "text-foreground"}`}>
                            {p.displayName}
                          </span>
                          {p.adult && (
                            <span className="rounded bg-rose-500/15 px-1 text-[9px] font-semibold text-rose-500">18+</span>
                          )}
                          {blockedByAdult && !disabledBySite && (
                            <span className="rounded bg-amber-500/15 px-1 text-[9px] text-amber-600 dark:text-amber-400">
                              需先开启成人源
                            </span>
                          )}
                        </div>
                        <div className="mt-0.5 text-[11px] text-muted">
                          {p.contentType === "novel" ? "小说源" : p.contentType === "both" ? "通用源" : "漫画源"}
                          {disabledBySite ? " · 已关闭" : ""}
                        </div>
                      </div>
                      <Toggle
                        label={`${p.displayName} 数据源开关`}
                        checked={!disabledBySite}
                        onChange={() => setSourceEnabled(p.id, disabledBySite)}
                      />
                    </div>
                  );
                })}
              </div>
            )}
          </Collapsible>

          {config.adultSourcesEnabled && (
            <Collapsible
              title="成人源账号与线路"
              hint="哔咔需要登录才能搜索；禁漫游客即可用，一般不用填自定义域名。"
              open={adultOpen}
              onToggle={() => setAdultOpen((v) => !v)}
            >
              <div className="space-y-3">
                <div>
                  <div className="text-sm font-medium text-foreground">哔咔（Bika）账号</div>
                  <p className="mt-1 text-xs leading-5 text-muted">
                    账号密码只保存在本机配置里，接口不会回显密码。默认走 go2778 中转，中转不可用时自动回退官方直连。
                  </p>
                </div>
                <label className="block text-xs text-muted" htmlFor="bika-email">
                  邮箱
                  <input id="bika-email" type="email" autoComplete="off" value={config.bikaEmail} onChange={(event) => update("bikaEmail", event.target.value)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
                </label>
                <label className="block text-xs text-muted" htmlFor="bika-password">
                  密码
                  <input id="bika-password" type="password" autoComplete="new-password" value={bikaPassword} onChange={(event) => setBikaPassword(event.target.value)} placeholder={config.bikaPasswordSet ? "已配置，留空则不修改" : "未配置"} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
                </label>
                <label className="block text-xs text-muted" htmlFor="bika-api">
                  自定义 API 地址（可选，留空用默认中转线路）
                  <input id="bika-api" type="url" value={config.bikaApi} onChange={(event) => update("bikaApi", event.target.value)} placeholder="https://picaapi.go2778.com" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
                </label>
                <div className="border-t border-border/50 pt-3">
                  <div className="text-sm font-medium text-foreground">禁漫（JM）线路</div>
                  <p className="mt-1 text-xs leading-5 text-muted">内置多个域名自动轮询，全部失效时会自动拉取最新域名。下面两项一般不用填，只在域名被封时手工指定。</p>
                </div>
                <label className="block text-xs text-muted" htmlFor="jm-api">
                  自定义 API 地址（可选）
                  <input id="jm-api" type="url" value={config.jmApi} onChange={(event) => update("jmApi", event.target.value)} placeholder="https://www.cdnutc.club" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
                </label>
                <label className="block text-xs text-muted" htmlFor="jm-image">
                  自定义图床地址（可选）
                  <input id="jm-image" type="url" value={config.jmImage} onChange={(event) => update("jmImage", event.target.value)} placeholder="https://cdn-msp.jmdanjonproxy.vip" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
                </label>
              </div>
            </Collapsible>
          )}
        </section>
      )}

      {section === "proxy" && (
        <section id="metadata-proxy" className="rounded-lg border border-border bg-card p-5">
          <div className="mb-4 flex items-center gap-2">
            <Globe className="h-4 w-4 text-accent" />
            <h3 className="text-sm font-semibold text-foreground">网络代理</h3>
            <span className={`rounded px-1.5 py-0.5 text-[10px] ${proxyOn ? "bg-accent/15 text-accent" : "bg-muted/15 text-muted"}`}>
              {proxyOn ? "已生效" : "直连"}
            </span>
          </div>
          <p className="mb-4 text-xs leading-5 text-muted">刮削与在线书源共用的出站代理，两个场景各自开关。翻译引擎与图片压缩不走代理。</p>

          <ToggleRow
            title="刮削走代理"
            description="公开源搜索与详情、哔咔、禁漫、刮削封面下载都走下面的地址。"
            checked={config.metadataProxyEnabled}
            onChange={() => update("metadataProxyEnabled", !config.metadataProxyEnabled)}
          />

          {config.metadataProxyFromEnv && (
            <p className="mt-3 rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-[11px] leading-5 text-amber-600 dark:text-amber-400">
              当前出口由环境变量 NOWEN_METADATA_PROXY 覆盖，下面填的地址不会生效。改环境变量后重启服务即可。
            </p>
          )}
          {!config.scraperEnabled && (
            <p className="mt-3 rounded-lg border border-border/50 bg-card/50 px-3 py-2 text-[11px] leading-5 text-muted">
              刮削总开关当前关闭，代理配置会保存，但只有开启「启用内容刮削」后才会真正用在刮削请求上。
            </p>
          )}

          <label className="mt-3 block text-xs text-muted" htmlFor="metadata-proxy">
            代理地址
            <input
              id="metadata-proxy"
              type="text"
              autoComplete="off"
              spellCheck={false}
              value={config.metadataProxy}
              onChange={(event) => {
                update("metadataProxy", event.target.value);
                setProxyTest(null);
              }}
              placeholder="http://127.0.0.1:7890"
              className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 font-mono text-sm text-foreground outline-none focus:border-accent"
            />
            <span className={`mt-1 block text-[11px] leading-4 ${config.metadataProxyError ? "text-rose-500" : "text-muted/70"}`}>
              {config.metadataProxyError
                ? `已保存的地址有问题：${config.metadataProxyError}`
                : config.metadataProxyPasswordSet
                  ? "密码已保存并显示为 ***；要换密码就直接改写这一段，保留 *** 表示沿用原密码。"
                  : "留空表示直连。支持 http / https / socks5，可省略协议（默认 http://）。"}
            </span>
          </label>

          <label className="mt-3 block text-xs text-muted" htmlFor="metadata-proxy-bypass">
            直连名单（可选）
            <input
              id="metadata-proxy-bypass"
              type="text"
              autoComplete="off"
              spellCheck={false}
              value={config.metadataProxyBypass}
              onChange={(event) => update("metadataProxyBypass", event.target.value)}
              placeholder="picacomic.com, bilibili.com"
              className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 font-mono text-sm text-foreground outline-none focus:border-accent"
            />
            <span className="mt-1 block text-[11px] leading-4 text-muted/70">
              命中这些域名后缀的请求不走代理，用逗号或空格分隔；example.com 也会覆盖 a.example.com。留空表示全部走代理。
            </span>
          </label>

          <div className="mt-3 flex items-start justify-between gap-3 rounded-lg border border-border/60 bg-card/40 px-3 py-2">
            <div className="min-w-0">
              <p className="text-xs font-medium text-foreground">在线书源也走代理</p>
              <p className="mt-0.5 text-[11px] leading-4 text-muted/70">
                书源的搜索、目录、正文与发现页共用上面的地址。国内书源建议写进直连名单，否则多绕一跳。
              </p>
            </div>
            <Toggle
              label="在线书源也走代理"
              checked={config.sourceProxyEnabled}
              onChange={() => update("sourceProxyEnabled", !config.sourceProxyEnabled)}
            />
          </div>

          <div className="mt-3 flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={handleTestProxy}
              disabled={proxyTesting}
              className="h-9 shrink-0 rounded-lg border border-border bg-card/60 px-3 text-xs text-foreground/80 transition-colors hover:border-accent/60 hover:text-foreground disabled:cursor-not-allowed disabled:opacity-50"
            >
              {proxyTesting ? "测试中…" : "测试连接"}
            </button>
            <input
              type="text"
              autoComplete="off"
              spellCheck={false}
              value={proxyTestTarget}
              onChange={(event) => setProxyTestTarget(event.target.value)}
              placeholder="测试目标（可选，默认 Google 204）"
              className="h-9 min-w-0 flex-1 rounded-lg border border-border bg-background px-3 text-xs text-foreground outline-none focus:border-accent"
            />
          </div>
          {proxyTest && (
            <div
              className={`mt-2 rounded-lg border px-3 py-2 text-[11px] leading-5 ${
                proxyTest.ok
                  ? "border-emerald-500/30 bg-emerald-500/10 text-emerald-600 dark:text-emerald-400"
                  : "border-rose-500/30 bg-rose-500/10 text-rose-600 dark:text-rose-400"
              }`}
            >
              {proxyTest.ok
                ? `连通正常 · ${proxyTest.latencyMs}ms${proxyTest.status ? ` · HTTP ${proxyTest.status}` : ""}`
                : `连接失败：${proxyTest.error || "未知原因"}`}
              {proxyTest.note ? `（${proxyTest.note}）` : ""}
            </div>
          )}
        </section>
      )}

      {section === "language" && (
        <section id="metadata-language" className="rounded-lg border border-border bg-card p-5">
          <div className="mb-4 flex items-center gap-2">
            <Type className="h-4 w-4 text-accent" />
            <h3 className="text-sm font-semibold text-foreground">语言与标签</h3>
          </div>
          <label className="block text-sm text-foreground" htmlFor="metadata-language">
            元数据默认语言
            <select id="metadata-language" value={config.language} onChange={(event) => update("language", event.target.value)} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"><option value="auto">自动检测</option><option value="zh-CN">中文</option><option value="en">English</option></select>
          </label>
          <label className="mt-5 block text-sm text-foreground" htmlFor="metadata-tag-script">
            标签繁简
            <select id="metadata-tag-script" value={config.tagScript} onChange={(event) => { update("tagScript", event.target.value as MetadataConfig["tagScript"]); setConvertMessage(null); }} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent">
              <option value="off">不转换（保留原字形）</option>
              <option value="t2s">繁体转简体（入库即转换）</option>
              <option value="s2t">简体转繁体（入库即转换）</option>
            </select>
            <p className="mt-2 text-xs leading-5 text-muted">作用于入库写入的标签名与「类型／题材」：开启后繁体书源刮削出的「歷史」「純愛, 巨乳」，会直接入库为「历史」「纯爱, 巨乳」，与简体标签合并成同一个。</p>
          </label>
          <label className="mt-5 block text-sm text-foreground" htmlFor="metadata-title-script">
            书名繁简
            <select id="metadata-title-script" value={config.titleScript} onChange={(event) => update("titleScript", event.target.value as MetadataConfig["titleScript"])} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent">
              <option value="off">不转换（保留原字形）</option>
              <option value="t2s">繁体转简体（入库即转换）</option>
              <option value="s2t">简体转繁体（入库即转换）</option>
            </select>
            <p className="mt-2 text-xs leading-5 text-muted">独立于标签繁简，只作用于入库的书名标题：开启后新入库的繁体书名会转为简体。已入库书名不会自动改写。</p>
          </label>
          <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-center">
            <button
              type="button"
              disabled={config.tagScript === "off" || converting}
              onClick={handleConvertExistingTags}
              className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-border px-3 text-xs text-muted transition-colors hover:border-accent/50 hover:text-foreground disabled:opacity-40"
            >
              {converting ? <RefreshCw className="h-3.5 w-3.5 animate-spin" /> : <CheckCircle className="h-3.5 w-3.5" />}
              转换已有标签
            </button>
            {convertMessage && (
              <span className={`text-xs ${convertMessage.type === "ok" ? "text-accent" : "text-red-400"}`}>{convertMessage.text}</span>
            )}
          </div>
        </section>
      )}

      {section === "translate" && <TranslationSettingsCard />}

      {section === "batchTranslate" && (
        <section id="metadata-batch-translate" className="rounded-lg border border-border bg-card p-5">
          <MetadataTranslationTool />
        </section>
      )}

      {section !== "translate" && section !== "batchTranslate" ? (
        <div className="sticky bottom-3 z-10 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-border bg-card/95 p-3 backdrop-blur">
          <p className="text-xs text-muted">{dirty ? "有尚未保存的修改" : "元数据配置已保存"}</p>
          <div className="flex items-center gap-2">
            <button type="button" disabled={!dirty || saving} onClick={() => savedConfig && setConfig(savedConfig)} className="inline-flex min-h-10 items-center gap-2 rounded-lg px-3 text-sm text-muted hover:bg-card-hover hover:text-foreground disabled:opacity-40"><Undo2 className="h-4 w-4" />取消修改</button>
            <button type="button" disabled={!dirty || saving} onClick={handleSave} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:opacity-40">{saving ? <RefreshCw className="h-4 w-4 animate-spin" /> : saved ? <CheckCircle className="h-4 w-4" /> : <Save className="h-4 w-4" />}{saved ? "已保存" : "保存配置"}</button>
          </div>
        </div>
      ) : (
        dirty && (
          <p className="rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-[11px] leading-5 text-amber-600 dark:text-amber-400">
            刮削／代理／标签区还有未保存的修改，切回对应分区可保存。
          </p>
        )
      )}
    </div>
  );
}

export default MetadataSettingsPanel;
