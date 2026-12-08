"use client";

import { useCallback, useEffect, useState } from "react";
import { AlertCircle, CheckCircle, ImageDown, RefreshCw, Save, Undo2 } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";

/** 站点级的阅读页画质压缩配置（个人覆盖项在阅读器的选项面板里）。 */
interface PageCompressConfig {
  pageCompressEnabled: boolean;
  /** 允许第三方客户端用 ?client=1 / X-Nowen-Client: 1 主动请求压缩。 */
  pageCompressClientEnabled: boolean;
  pageCompressThresholdKB: number;
  pageCompressMaxWidth: number;
  pageCompressQuality: number;
  /** 站点默认目标体积（KB），0 表示不启用目标体积模式。 */
  pageCompressTargetKB: number;
}

const DEFAULT_CONFIG: PageCompressConfig = {
  pageCompressEnabled: true,
  pageCompressClientEnabled: false,
  pageCompressThresholdKB: 1024,
  pageCompressMaxWidth: 1600,
  pageCompressQuality: 75,
  pageCompressTargetKB: 0,
};

function normalizeConfig(data: Partial<PageCompressConfig>): PageCompressConfig {
  return { ...DEFAULT_CONFIG, ...data };
}

/**
 * 「阅读与显示」里的站点级压缩设置。
 *
 * 只管理员可见：它影响全站所有用户（个人开关在阅读器面板里），
 * 所以单独维护、单独保存，不和上面的个人偏好混在一起。
 */
export function PageCompressCard() {
  const [config, setConfig] = useState<PageCompressConfig | null>(null);
  const [savedConfig, setSavedConfig] = useState<PageCompressConfig | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string | null>(null);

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
      setError(err instanceof Error ? err.message : "加载压缩设置失败");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadConfig();
  }, [loadConfig]);

  const dirty = Boolean(config && savedConfig && JSON.stringify(config) !== JSON.stringify(savedConfig));

  const update = <K extends keyof PageCompressConfig>(key: K, value: PageCompressConfig[K]) => {
    setConfig((current) => (current ? { ...current, [key]: value } : current));
    setSaved(false);
  };

  const handleSave = async () => {
    if (!config) return;
    setSaving(true);
    setError(null);
    try {
      // 只提交压缩相关字段，避免覆盖其它页签里刚改过的设置。
      const res = await fetch(apiPath("/api/site-settings"), {
        method: "PUT",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          pageCompressEnabled: config.pageCompressEnabled,
          pageCompressClientEnabled: config.pageCompressClientEnabled,
          pageCompressThresholdKB: config.pageCompressThresholdKB,
          pageCompressMaxWidth: config.pageCompressMaxWidth,
          pageCompressQuality: config.pageCompressQuality,
          pageCompressTargetKB: config.pageCompressTargetKB,
        }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      setSavedConfig(config);
      setSaved(true);
      invalidateSiteSettings();
      window.setTimeout(() => setSaved(false), 2000);
    } catch (err) {
      setError(err instanceof Error ? err.message : "保存失败");
    } finally {
      setSaving(false);
    }
  };

  if (loading) {
    return (
      <div className="max-w-2xl">
        <div className="h-40 animate-pulse rounded-lg bg-card" />
      </div>
    );
  }

  if (!config) {
    return (
      <div className="max-w-2xl rounded-lg border border-red-500/30 bg-red-500/5 p-5 text-center">
        <AlertCircle className="mx-auto h-6 w-6 text-red-500" />
        <p className="mt-2 text-xs text-muted">{error || "加载压缩设置失败"}</p>
        <button onClick={loadConfig} className="mt-3 inline-flex min-h-9 items-center gap-2 rounded-lg bg-accent px-3 text-xs font-medium text-white">
          <RefreshCw className="h-3.5 w-3.5" />
          重试
        </button>
      </div>
    );
  }

  return (
    <div className="max-w-2xl space-y-3">
      <section id="page-compress" className="rounded-lg border border-border bg-card p-5 sm:p-6">
        <div className="flex items-start gap-3">
          <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-accent/10 text-accent">
            <ImageDown className="h-4 w-4" />
          </span>
          <div className="min-w-0">
            <h2 className="text-base font-semibold text-foreground">阅读页画质压缩</h2>
            <p className="mt-0.5 text-xs leading-5 text-muted">
              站点级默认与总开关，对所有用户生效。个人可在阅读器右上角的选项里自行关闭或调整，不会改动这里的设置。
            </p>
          </div>
        </div>

        <div className="mt-5 flex items-center justify-between gap-4">
          <div>
            <div className="text-sm font-medium text-foreground">允许压缩超大页面</div>
            <p className="mt-1 text-xs leading-5 text-muted">总开关。关闭后所有用户的阅读器都不再压缩，即使个人开关是开的。开启时用户仍可在阅读器设置里自行关闭。</p>
          </div>
          <button type="button" role="switch" aria-label="允许压缩超大页面" aria-checked={config.pageCompressEnabled} onClick={() => update("pageCompressEnabled", !config.pageCompressEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.pageCompressEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.pageCompressEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>

        <div className="mt-5 flex items-center justify-between gap-4 border-t border-border/50 pt-4">
          <div>
            <div className="text-sm font-medium text-foreground">允许客户端按需请求压缩</div>
            <p className="mt-1 text-xs leading-5 text-muted">
              独立于上面的网页开关。第三方客户端在页面接口带 <code className="rounded bg-muted/10 px-1">?client=1</code>（或请求头 <code className="rounded bg-muted/10 px-1">X-Nowen-Client: 1</code>）并指定 <code className="rounded bg-muted/10 px-1">cz=1</code> 等参数时才生效；关闭后客户端请求一律返回原图。
            </p>
          </div>
          <button type="button" role="switch" aria-label="允许客户端按需请求压缩" aria-checked={config.pageCompressClientEnabled} onClick={() => update("pageCompressClientEnabled", !config.pageCompressClientEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.pageCompressClientEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.pageCompressClientEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>

        {(config.pageCompressEnabled || config.pageCompressClientEnabled) && (
          <div className="mt-4 grid gap-4 border-t border-border/50 pt-4 sm:grid-cols-2 xl:grid-cols-4">
            <label className="block text-xs text-muted" htmlFor="page-compress-threshold">
              默认触发阈值（KB）
              <input id="page-compress-threshold" type="number" min={64} max={51200} value={config.pageCompressThresholdKB} onChange={(event) => update("pageCompressThresholdKB", Number(event.target.value) || 1024)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">单页原始体积超过它才压缩，范围 64~51200</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-width">
              默认最大宽度（像素）
              <input id="page-compress-width" type="number" min={320} max={4096} value={config.pageCompressMaxWidth} onChange={(event) => update("pageCompressMaxWidth", Number(event.target.value) || 1600)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">等比缩小不裁切，范围 320~4096</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-quality">
              默认质量档
              <input id="page-compress-quality" type="number" min={30} max={95} value={config.pageCompressQuality} onChange={(event) => update("pageCompressQuality", Number(event.target.value) || 75)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">越高越清晰体积越大，范围 30~95</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-target">
              默认目标体积（KB）
              <input id="page-compress-target" type="number" min={0} max={10240} value={config.pageCompressTargetKB} onChange={(event) => update("pageCompressTargetKB", Math.min(10240, Math.max(0, Math.round(Number(event.target.value) || 0))))} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">0 = 不启用；大于 0 时每页会被压到这个体积以内，范围 32~10240</span>
            </label>
          </div>
        )}

        <p className="mt-3 text-xs leading-5 text-muted">压缩发生在查看时，结果会缓存到磁盘；原图不会被修改。压缩后体积没有变小时会自动回退到原图。启用「目标体积」后，系统会先降画质再逐步降分辨率，直到单页体积达标；达不到时会尽量压到最小。</p>

        {error && (
          <p className="mt-3 flex items-center gap-2 text-xs text-red-500">
            <AlertCircle className="h-3.5 w-3.5" />
            {error}
          </p>
        )}

        <div className="mt-4 flex flex-wrap items-center justify-between gap-3 border-t border-border pt-4">
          <p className="text-xs text-muted">{dirty ? "有尚未保存的修改" : "压缩设置已保存"}</p>
          <div className="flex items-center gap-2">
            <button type="button" disabled={!dirty || saving} onClick={() => savedConfig && setConfig(savedConfig)} className="inline-flex min-h-10 items-center gap-2 rounded-lg px-3 text-sm text-muted hover:bg-card-hover hover:text-foreground disabled:opacity-40"><Undo2 className="h-4 w-4" />取消修改</button>
            <button type="button" disabled={!dirty || saving} onClick={handleSave} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:opacity-40">{saving ? <RefreshCw className="h-4 w-4 animate-spin" /> : saved ? <CheckCircle className="h-4 w-4" /> : <Save className="h-4 w-4" />}{saved ? "已保存" : "保存压缩设置"}</button>
          </div>
        </div>
      </section>
    </div>
  );
}

export default PageCompressCard;
