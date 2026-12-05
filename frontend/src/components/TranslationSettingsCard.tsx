"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import {
  AlertCircle,
  CheckCircle,
  FlaskConical,
  Languages,
  RefreshCw,
  Save,
  Trash2,
} from "lucide-react";
import { apiPath } from "@/lib/base-path";

interface EngineInfo {
  id: string;
  name: string;
  description?: string;
  available: boolean;
  needsKey?: boolean;
  configured?: boolean;
  suspended?: boolean;
  speed?: string;
  quality?: string;
}

interface TranslateSettings {
  preferredEngine: string;
  enginePriority: string[];
  enableCache: boolean;
  cacheExpireDays: number;
  cacheMaxEntries: number;
  maxConcurrency: number;
  skipSameLanguage: boolean;
  deeplFreeApi: boolean;
  googleConfigured: boolean;
  baiduConfigured: boolean;
  deeplConfigured: boolean;
}

interface CacheStats {
  totalEntries: number;
  engineCounts?: Record<string, number>;
  fileSizeBytes?: number;
}

const DEFAULT_SETTINGS: TranslateSettings = {
  preferredEngine: "local",
  enginePriority: [],
  enableCache: true,
  cacheExpireDays: 0,
  cacheMaxEntries: 20000,
  maxConcurrency: 3,
  skipSameLanguage: true,
  deeplFreeApi: false,
  googleConfigured: false,
  baiduConfigured: false,
  deeplConfigured: false,
};

function formatSize(bytes?: number) {
  if (!bytes) return "0 KB";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

export function TranslationSettingsCard() {
  const [settings, setSettings] = useState<TranslateSettings | null>(null);
  const [savedSettings, setSavedSettings] = useState<TranslateSettings | null>(null);
  const [engines, setEngines] = useState<EngineInfo[]>([]);
  const [stats, setStats] = useState<CacheStats | null>(null);
  const [keys, setKeys] = useState({ googleApiKey: "", baiduAppId: "", baiduSecret: "", deeplApiKey: "" });
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [clearing, setClearing] = useState(false);
  const [message, setMessage] = useState<{ type: "ok" | "error"; text: string } | null>(null);
  const [testText, setTestText] = useState("Action, Adventure, Fantasy");
  const [testEngine, setTestEngine] = useState("");
  const [testing, setTesting] = useState(false);
  const [testResult, setTestResult] = useState<{ translated: string; engine: string; cached: boolean; skipped: boolean } | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const [configRes, engineRes, statsRes] = await Promise.all([
        fetch(apiPath("/api/translate/config"), { credentials: "include" }),
        fetch(apiPath("/api/translate/engines"), { credentials: "include" }),
        fetch(apiPath("/api/translate/cache/stats"), { credentials: "include" }),
      ]);
      if (configRes.ok) {
        const data = await configRes.json();
        const next: TranslateSettings = { ...DEFAULT_SETTINGS, ...data, skipSameLanguage: data.skipSameLanguage ?? true };
        setSettings(next);
        setSavedSettings(next);
      }
      if (engineRes.ok) {
        const data = await engineRes.json();
        setEngines(Array.isArray(data.engines) ? data.engines : []);
      }
      if (statsRes.ok) {
        setStats(await statsRes.json());
      }
    } catch (err) {
      setMessage({ type: "error", text: err instanceof Error ? err.message : "加载翻译配置失败" });
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const dirty = useMemo(() => {
    if (!settings || !savedSettings) return false;
    return JSON.stringify(settings) !== JSON.stringify(savedSettings) || Object.values(keys).some((value) => value.trim() !== "");
  }, [keys, savedSettings, settings]);

  const update = (patch: Partial<TranslateSettings>) => {
    setSettings((current) => (current ? { ...current, ...patch } : current));
    setMessage(null);
  };

  const engineName = (id: string) => {
    if (!id || id === "auto") return "自动选择";
    return engines.find((item) => item.id === id)?.name || id;
  };

  const handleSave = async () => {
    if (!settings) return;
    setSaving(true);
    setMessage(null);
    try {
      const res = await fetch(apiPath("/api/translate/config"), {
        method: "PUT",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ...settings, ...keys }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      setKeys({ googleApiKey: "", baiduAppId: "", baiduSecret: "", deeplApiKey: "" });
      setMessage({ type: "ok", text: "翻译配置已保存并立即生效" });
      await load();
    } catch (err) {
      setMessage({ type: "error", text: err instanceof Error ? err.message : "保存失败" });
    } finally {
      setSaving(false);
    }
  };

  const handleClearCache = async () => {
    setClearing(true);
    setMessage(null);
    try {
      const res = await fetch(apiPath("/api/translate/cache"), { method: "DELETE", credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      setStats({ totalEntries: 0, engineCounts: {} });
      setMessage({ type: "ok", text: "翻译缓存已清空" });
    } catch (err) {
      setMessage({ type: "error", text: err instanceof Error ? err.message : "清空缓存失败" });
    } finally {
      setClearing(false);
    }
  };

  const handleTest = async () => {
    if (!testText.trim()) return;
    setTesting(true);
    setTestResult(null);
    setMessage(null);
    try {
      const res = await fetch(apiPath("/api/translate/test"), {
        method: "POST",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ text: testText, targetLang: "zh-CN", engine: testEngine || undefined }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
      setTestResult({ translated: data.translated || "", engine: data.engine || "", cached: Boolean(data.cached), skipped: Boolean(data.skipped) });
    } catch (err) {
      setMessage({ type: "error", text: err instanceof Error ? err.message : "测试失败" });
    } finally {
      setTesting(false);
    }
  };

  if (loading) {
    return (
      <section id="translation" className="rounded-lg border border-border bg-card p-5">
        <div className="flex items-center gap-2 text-sm text-muted">
          <RefreshCw className="h-4 w-4 animate-spin" />
          正在加载翻译配置...
        </div>
      </section>
    );
  }

  const configuredBadge = (done: boolean) => (
    <span className={`rounded px-1.5 py-0.5 text-[11px] ${done ? "bg-emerald-500/10 text-emerald-600" : "bg-muted/10 text-muted"}`}>
      {done ? "已配置" : "未配置"}
    </span>
  );

  return (
    <section id="translation" className="rounded-lg border border-border bg-card p-5">
      <div className="mb-1 flex items-center gap-2">
        <Languages className="h-4 w-4 text-accent" />
        <h3 className="text-sm font-semibold text-foreground">翻译引擎</h3>
      </div>
      <p className="mb-4 text-xs leading-5 text-muted">
        批量翻译元数据、标签时使用的引擎。没有配置任何在线服务时自动回退到内置词典，速度最快但只覆盖常见标签词。
      </p>

      <label className="block text-sm text-foreground" htmlFor="translate-preferred-engine">
        首选引擎
        <select
          id="translate-preferred-engine"
          value={settings?.preferredEngine || "auto"}
          onChange={(event) => update({ preferredEngine: event.target.value })}
          className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
        >
          <option value="auto">自动（按成功率与延迟挑选）</option>
          {engines.map((item) => (
            <option key={item.id} value={item.id}>
              {item.name}
              {item.available ? "" : "（未配置）"}
            </option>
          ))}
        </select>
      </label>

      <div className="mt-3 space-y-1.5">
        {engines.map((item) => (
          <div key={item.id} className="flex items-center justify-between gap-3 rounded-lg bg-background px-3 py-2">
            <div className="min-w-0">
              <div className="flex items-center gap-2 text-xs font-medium text-foreground">
                {item.name}
                {configuredBadge(item.available)}
                {item.suspended && <span className="rounded bg-amber-500/10 px-1.5 py-0.5 text-[11px] text-amber-600">冷却中</span>}
              </div>
              <p className="mt-0.5 truncate text-[11px] text-muted">{item.description || ""}</p>
            </div>
            <div className="shrink-0 text-[11px] text-muted">
              {item.quality === "highest" ? "质量最高" : item.quality === "high" ? "质量高" : "基础"}
            </div>
          </div>
        ))}
      </div>

      <div className="mt-5 border-t border-border pt-5">
        <div className="text-sm font-medium text-foreground">在线服务密钥</div>
        <p className="mt-1 text-xs text-muted">留空表示保持已保存的值不变。密钥只保存在本机的 translate-config.json 中。</p>
        <div className="mt-3 grid gap-3 sm:grid-cols-2">
          <label className="text-xs text-muted">
            Google API Key {configuredBadge(Boolean(settings?.googleConfigured))}
            <input
              type="password"
              autoComplete="off"
              value={keys.googleApiKey}
              onChange={(event) => setKeys((current) => ({ ...current, googleApiKey: event.target.value }))}
              placeholder={settings?.googleConfigured ? "已配置，留空保持不变" : "AIza..."}
              className="mt-1.5 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
            />
          </label>
          <label className="text-xs text-muted">
            DeepL API Key {configuredBadge(Boolean(settings?.deeplConfigured))}
            <input
              type="password"
              autoComplete="off"
              value={keys.deeplApiKey}
              onChange={(event) => setKeys((current) => ({ ...current, deeplApiKey: event.target.value }))}
              placeholder={settings?.deeplConfigured ? "已配置，留空保持不变" : "xxxxxxxx-xxxx-..."}
              className="mt-1.5 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
            />
          </label>
          <label className="text-xs text-muted">
            百度 APPID {configuredBadge(Boolean(settings?.baiduConfigured))}
            <input
              autoComplete="off"
              value={keys.baiduAppId}
              onChange={(event) => setKeys((current) => ({ ...current, baiduAppId: event.target.value }))}
              placeholder={settings?.baiduConfigured ? "已配置，留空保持不变" : "2024..."}
              className="mt-1.5 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
            />
          </label>
          <label className="text-xs text-muted">
            百度密钥
            <input
              type="password"
              autoComplete="off"
              value={keys.baiduSecret}
              onChange={(event) => setKeys((current) => ({ ...current, baiduSecret: event.target.value }))}
              placeholder={settings?.baiduConfigured ? "已配置，留空保持不变" : "应用密钥"}
              className="mt-1.5 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
            />
          </label>
        </div>
        <label className="mt-3 flex items-center justify-between gap-4">
          <span className="text-sm text-foreground">
            DeepL 免费版接口
            <span className="mt-0.5 block text-xs leading-5 text-muted">使用 api-free.deepl.com，适用于免费额度账号。</span>
          </span>
          <button
            type="button"
            role="switch"
            aria-label="DeepL 免费版接口"
            aria-checked={settings?.deeplFreeApi}
            onClick={() => update({ deeplFreeApi: !settings?.deeplFreeApi })}
            className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${settings?.deeplFreeApi ? "bg-accent" : "bg-muted/40"}`}
          >
            <span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${settings?.deeplFreeApi ? "translate-x-5" : "translate-x-0"}`} />
          </button>
        </label>
      </div>

      <div className="mt-5 border-t border-border pt-5">
        <div className="text-sm font-medium text-foreground">翻译策略</div>
        <label className="mt-3 flex items-center justify-between gap-4">
          <span className="text-sm text-foreground">
            跳过已经是目标语言的字段
            <span className="mt-0.5 block text-xs leading-5 text-muted">避免把中文标题再送去翻译成中文。关闭后所有字段都会强制过一遍引擎。</span>
          </span>
          <button
            type="button"
            role="switch"
            aria-label="跳过已经是目标语言的字段"
            aria-checked={Boolean(settings?.skipSameLanguage)}
            onClick={() => update({ skipSameLanguage: !settings?.skipSameLanguage })}
            className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${settings?.skipSameLanguage ? "bg-accent" : "bg-muted/40"}`}
          >
            <span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${settings?.skipSameLanguage ? "translate-x-5" : "translate-x-0"}`} />
          </button>
        </label>

        <label className="mt-4 flex items-center justify-between gap-4">
          <span className="text-sm text-foreground">
            启用翻译缓存
            <span className="mt-0.5 block text-xs leading-5 text-muted">相同文本只翻译一次。切换为更高质量的引擎后会自动重译此前由本地词典兜底的结果。</span>
          </span>
          <button
            type="button"
            role="switch"
            aria-label="启用翻译缓存"
            aria-checked={Boolean(settings?.enableCache)}
            onClick={() => update({ enableCache: !settings?.enableCache })}
            className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${settings?.enableCache ? "bg-accent" : "bg-muted/40"}`}
          >
            <span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${settings?.enableCache ? "translate-x-5" : "translate-x-0"}`} />
          </button>
        </label>

        <div className="mt-4 grid gap-3 sm:grid-cols-2">
          <label className="text-sm text-foreground">
            缓存有效天数
            <input
              type="number"
              min={0}
              max={3650}
              value={settings?.cacheExpireDays ?? 0}
              onChange={(event) => update({ cacheExpireDays: Math.max(0, Number(event.target.value) || 0) })}
              className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
            />
            <span className="mt-1 block text-xs text-muted">0 表示永不过期。</span>
          </label>
          <label className="text-sm text-foreground">
            批量翻译并发数
            <input
              type="number"
              min={1}
              max={16}
              value={settings?.maxConcurrency ?? 3}
              onChange={(event) => update({ maxConcurrency: Math.min(16, Math.max(1, Number(event.target.value) || 3)) })}
              className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
            />
            <span className="mt-1 block text-xs text-muted">在线引擎建议 2-4，过高容易触发限频。</span>
          </label>
        </div>

        <div className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-background px-3 py-2.5">
          <div className="text-xs text-muted">
            缓存 <span className="font-medium text-foreground">{stats?.totalEntries ?? 0}</span> 条 · {formatSize(stats?.fileSizeBytes)}
            {stats?.engineCounts && Object.keys(stats.engineCounts).length > 0 && (
              <span className="ml-2">
                {Object.entries(stats.engineCounts).map(([engine, count]) => `${engineName(engine)} ${count}`).join(" · ")}
              </span>
            )}
          </div>
          <button
            type="button"
            onClick={handleClearCache}
            disabled={clearing || !stats?.totalEntries}
            className="inline-flex min-h-8 items-center gap-1.5 rounded-lg px-2.5 text-xs text-muted hover:bg-card-hover hover:text-foreground disabled:opacity-40"
          >
            {clearing ? <RefreshCw className="h-3.5 w-3.5 animate-spin" /> : <Trash2 className="h-3.5 w-3.5" />}
            清空缓存
          </button>
        </div>
      </div>

      <div className="mt-5 border-t border-border pt-5">
        <div className="flex items-center gap-2 text-sm font-medium text-foreground">
          <FlaskConical className="h-4 w-4 text-muted" />
          试译一句
        </div>
        <div className="mt-3 flex flex-col gap-2 sm:flex-row">
          <input
            value={testText}
            onChange={(event) => setTestText(event.target.value)}
            placeholder="输入要翻译的文本"
            className="h-10 flex-1 rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
          />
          <select
            value={testEngine}
            onChange={(event) => setTestEngine(event.target.value)}
            className="h-10 rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"
          >
            <option value="">自动</option>
            {engines.map((item) => (
              <option key={item.id} value={item.id}>{item.name}</option>
            ))}
          </select>
          <button
            type="button"
            onClick={handleTest}
            disabled={testing || !testText.trim()}
            className="inline-flex min-h-10 items-center justify-center gap-2 rounded-lg bg-accent/10 px-3 text-sm font-medium text-accent hover:bg-accent/20 disabled:opacity-40"
          >
            {testing ? <RefreshCw className="h-4 w-4 animate-spin" /> : <FlaskConical className="h-4 w-4" />}
            测试
          </button>
        </div>
        {testResult && (
          <div className="mt-3 rounded-lg bg-background px-3 py-2.5 text-sm">
            <div className="text-xs text-muted">
              {testResult.skipped ? "已是目标语言，未调用引擎" : `引擎：${engineName(testResult.engine)}${testResult.cached ? "（命中缓存）" : ""}`}
            </div>
            <div className="mt-1 break-words text-foreground">{testResult.translated}</div>
          </div>
        )}
      </div>

      {message && (
        <p className={`mt-4 flex items-center gap-2 text-xs ${message.type === "ok" ? "text-emerald-600" : "text-red-500"}`}>
          {message.type === "ok" ? <CheckCircle className="h-3.5 w-3.5" /> : <AlertCircle className="h-3.5 w-3.5" />}
          {message.text}
        </p>
      )}

      <div className="mt-4 flex items-center justify-between gap-3 border-t border-border pt-4">
        <p className="text-xs text-muted">{dirty ? "有尚未保存的修改" : "翻译配置已保存"}</p>
        <button
          type="button"
          onClick={handleSave}
          disabled={!dirty || saving}
          className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:opacity-40"
        >
          {saving ? <RefreshCw className="h-4 w-4 animate-spin" /> : <Save className="h-4 w-4" />}
          保存翻译配置
        </button>
      </div>
    </section>
  );
}

export default TranslationSettingsCard;
