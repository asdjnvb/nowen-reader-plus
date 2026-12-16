"use client";

import { useCallback, useEffect, useState } from "react";
import { AlertCircle, ImageDown, Loader2, RefreshCw } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";
import { useToast } from "@/components/Toast";
import {
  COMPRESS_QUALITY_PRESETS,
  normalizeCompressQualityMode,
  type CompressQualityMode,
} from "@/lib/page-compress";

/** 站点级的阅读页画质压缩配置（个人覆盖项在阅读器的选项面板里）。 */
interface PageCompressConfig {
  pageCompressEnabled: boolean;
  /** 允许第三方客户端用 ?client=1 / X-Nowen-Client: 1 主动请求压缩。 */
  pageCompressClientEnabled: boolean;
  pageCompressMode: CompressQualityMode;
}

const DEFAULT_CONFIG: PageCompressConfig = {
  pageCompressEnabled: true,
  pageCompressClientEnabled: false,
  pageCompressMode: "balanced",
};

/**
 * 「阅读与显示」里的站点级压缩设置。
 *
 * 只管理员可见：只选档位，不再暴露具体参数；个人可在阅读器选项里
 * 选「跟随站点」或单独选档，不会改动这里的设置。
 */
export function PageCompressCard() {
  const toast = useToast();
  const [config, setConfig] = useState<PageCompressConfig | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const res = await fetch(apiPath("/api/site-settings"), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      setConfig({
        pageCompressEnabled: data.pageCompressEnabled ?? true,
        pageCompressClientEnabled: data.pageCompressClientEnabled ?? false,
        pageCompressMode: normalizeCompressQualityMode(data.pageCompressMode),
      });
    } catch (err) {
      setError(err instanceof Error ? err.message : "加载压缩设置失败");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  /** 每项改动即保存；只提交自己负责的字段，避免覆盖其它页签的设置。 */
  const persist = useCallback(
    async (patch: Partial<PageCompressConfig>, label: string) => {
      if (saving) return;
      setSaving(label);
      setError(null);
      try {
        const res = await fetch(apiPath("/api/site-settings"), {
          method: "PUT",
          credentials: "include",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(patch),
        });
        if (!res.ok) {
          const data = await res.json().catch(() => ({}));
          throw new Error(data?.error || `HTTP ${res.status}`);
        }
        setConfig((current) => (current ? { ...current, ...patch } : current));
        invalidateSiteSettings();
        toast.success(label);
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "保存压缩设置失败");
        void load();
      } finally {
        setSaving(null);
      }
    },
    [load, saving, toast]
  );

  if (loading && !config) {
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
        <button onClick={() => void load()} className="mt-3 inline-flex min-h-9 items-center gap-2 rounded-lg bg-accent px-3 text-xs font-medium text-white">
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
              站点级默认与总开关，对所有用户生效。只需选择档位，不再调节具体参数；个人可在阅读器右上角的选项里选「跟随站点」或单独选档，不会改动这里的设置。
            </p>
          </div>
        </div>

        <div className="mt-5 flex items-center justify-between gap-4">
          <div>
            <div className="text-sm font-medium text-foreground">允许压缩超大页面</div>
            <p className="mt-1 text-xs leading-5 text-muted">总开关。关闭后所有用户的阅读器都不再压缩，即使个人开关是开的。开启时用户仍可在阅读器设置里自行关闭。</p>
          </div>
          <button
            type="button"
            role="switch"
            aria-label="允许压缩超大页面"
            aria-checked={config.pageCompressEnabled}
            disabled={saving !== null}
            onClick={() => void persist({ pageCompressEnabled: !config.pageCompressEnabled }, config.pageCompressEnabled ? "已关闭压缩总开关" : "已开启压缩总开关")}
            className={`relative h-6 w-11 shrink-0 rounded-full transition-colors disabled:opacity-60 ${config.pageCompressEnabled ? "bg-accent" : "bg-muted/40"}`}
          >
            <span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.pageCompressEnabled ? "translate-x-5" : "translate-x-0"}`} />
          </button>
        </div>

        <div className="mt-5 flex items-center justify-between gap-4 border-t border-border/50 pt-4">
          <div>
            <div className="text-sm font-medium text-foreground">允许客户端按需请求压缩</div>
            <p className="mt-1 text-xs leading-5 text-muted">
              独立于上面的网页开关。第三方客户端按档位请求压缩时才生效；关闭后客户端请求一律返回原图。
            </p>
          </div>
          <button
            type="button"
            role="switch"
            aria-label="允许客户端按需请求压缩"
            aria-checked={config.pageCompressClientEnabled}
            disabled={saving !== null}
            onClick={() => void persist({ pageCompressClientEnabled: !config.pageCompressClientEnabled }, config.pageCompressClientEnabled ? "已关闭客户端压缩" : "已开启客户端压缩")}
            className={`relative h-6 w-11 shrink-0 rounded-full transition-colors disabled:opacity-60 ${config.pageCompressClientEnabled ? "bg-accent" : "bg-muted/40"}`}
          >
            <span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.pageCompressClientEnabled ? "translate-x-5" : "translate-x-0"}`} />
          </button>
        </div>

        <div className="mt-4 border-t border-border/50 pt-4">
          <div className="mb-2.5 flex items-center justify-between gap-3">
            <div>
              <div className="text-sm font-medium text-foreground">默认画质档位</div>
              <p className="mt-0.5 text-xs text-muted">点击档位立即保存，对所有未单独设置的阅读器生效</p>
            </div>
            {saving !== null && (
              <span className="inline-flex shrink-0 items-center gap-1.5 text-[11px] text-muted">
                <Loader2 className="h-3.5 w-3.5 animate-spin" />
                正在应用…
              </span>
            )}
          </div>
          <div className="grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
            {COMPRESS_QUALITY_PRESETS.map((item) => {
              const active = config.pageCompressMode === item.value;
              return (
                <button
                  key={item.value}
                  type="button"
                  role="radio"
                  aria-checked={active}
                  disabled={saving !== null}
                  onClick={() => void persist({ pageCompressMode: item.value }, `阅读画质已切换为「${item.label}」`)}
                  className={`rounded-xl border px-3 py-2.5 text-left transition-colors disabled:cursor-not-allowed disabled:opacity-60 ${
                    active
                      ? "border-accent/60 bg-accent/10"
                      : "border-border bg-background/50 hover:border-accent/40"
                  }`}
                >
                  <div className={`text-xs font-medium ${active ? "text-accent" : "text-foreground"}`}>
                    {item.label}
                  </div>
                  <p className="mt-1 text-[11px] leading-relaxed text-muted">{item.desc}</p>
                </button>
              );
            })}
          </div>
        </div>

        <p className="mt-3 text-xs leading-5 text-muted">压缩发生在查看时，结果会缓存到磁盘；原图不会被修改。压缩后体积没有变小时会自动回退到原图。选「原图」时阅读器一律加载未经处理的原图。</p>

        {error && (
          <p className="mt-3 flex items-center gap-2 text-xs text-red-500">
            <AlertCircle className="h-3.5 w-3.5" />
            {error}
          </p>
        )}
      </section>
    </div>
  );
}

export default PageCompressCard;
