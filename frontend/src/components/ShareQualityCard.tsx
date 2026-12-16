"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { ImageDown, Loader2 } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";
import { useToast } from "@/components/Toast";

type ShareQualityMode = "original" | "clarity" | "balanced" | "saver";

const QUALITY_MODES: { value: ShareQualityMode; label: string; desc: string }[] = [
  { value: "original", label: "原图", desc: "完全不压缩，画质最好、流量最大" },
  { value: "clarity", label: "高清", desc: "最大宽 2000px，目标 300KB / 页" },
  { value: "balanced", label: "均衡", desc: "最大宽 1600px，目标 150KB / 页（默认）" },
  { value: "saver", label: "省流", desc: "最大宽 1100px，目标 80KB / 页" },
];

function normalizeMode(value: unknown): ShareQualityMode {
  return QUALITY_MODES.some((m) => m.value === value) ? (value as ShareQualityMode) : "balanced";
}

/** 设置 → 分享管理：公开分享页的在线阅读画质（下载始终为原文件）。 */
export function ShareQualityCard() {
  const toast = useToast();
  const [mode, setMode] = useState<ShareQualityMode>("balanced");
  const [savedMode, setSavedMode] = useState<ShareQualityMode>("balanced");
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [pending, setPending] = useState(false);
  const saveTimer = useRef<number | null>(null);
  const pendingMode = useRef<ShareQualityMode | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const res = await fetch(apiPath("/api/site-settings"), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      const next = normalizeMode(data?.sharePageCompressMode);
      setMode(next);
      setSavedMode(next);
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "读取分享画质配置失败");
    } finally {
      setLoading(false);
    }
  }, [toast]);

  useEffect(() => {
    void load();
  }, [load]);

  // 点击档位即自动保存；连续切换用短防抖合并为最后一次请求，避免旧请求覆盖新选择。
  const persist = useCallback(
    async (target: ShareQualityMode) => {
      setSaving(true);
      try {
        const res = await fetch(apiPath("/api/site-settings"), {
          method: "PUT",
          credentials: "include",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ sharePageCompressMode: target }),
        });
        if (!res.ok) {
          const data = await res.json().catch(() => ({}));
          throw new Error(data?.error || `HTTP ${res.status}`);
        }
        setSavedMode(target);
        invalidateSiteSettings();
        const label = QUALITY_MODES.find((m) => m.value === target)?.label ?? target;
        toast.success(`分享页画质已切换为「${label}」`);
      } catch (err) {
        setMode(savedMode);
        toast.error(err instanceof Error ? err.message : "切换分享画质失败");
      } finally {
        setSaving(false);
      }
    },
    [savedMode, toast]
  );

  const selectMode = useCallback(
    (next: ShareQualityMode) => {
      if (loading || next === mode) return;
      setMode(next);
      pendingMode.current = next;
      setPending(true);
      if (saveTimer.current !== null) window.clearTimeout(saveTimer.current);
      saveTimer.current = window.setTimeout(() => {
        const target = pendingMode.current;
        pendingMode.current = null;
        saveTimer.current = null;
        setPending(false);
        if (target) void persist(target);
      }, 250);
    },
    [loading, mode, persist]
  );

  useEffect(() => {
    return () => {
      if (saveTimer.current !== null) window.clearTimeout(saveTimer.current);
    };
  }, []);

  return (
    <section className="rounded-2xl border border-border bg-card p-4">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="flex items-start gap-3">
          <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
            <ImageDown className="h-4 w-4" />
          </span>
          <div>
            <h4 className="text-sm font-semibold text-foreground">分享页画质</h4>
            <p className="mt-0.5 text-xs leading-relaxed text-muted">
              只影响未登录读者在分享页里的在线阅读，独立于站内阅读器设置；「允许下载」开启时下载的仍是原文件。
            </p>
          </div>
        </div>
        <span className="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-border px-2.5 py-1.5 text-[11px] text-muted">
          {saving || pending ? (
            <>
              <Loader2 className="h-3.5 w-3.5 animate-spin" />
              正在应用…
            </>
          ) : (
            "点击档位自动保存"
          )}
        </span>
      </div>

      <div className="mt-3 grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
        {QUALITY_MODES.map((item) => {
          const active = mode === item.value;
          return (
            <button
              key={item.value}
              type="button"
              role="radio"
              aria-checked={active}
              onClick={() => void selectMode(item.value)}
              disabled={loading}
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
      <p className="mt-2 text-[11px] leading-relaxed text-muted">
        说明：压缩在查看时进行并缓存，原文件不会被修改；压缩后体积反而变大时自动回退原图。分享链接带 <code className="rounded bg-muted/10 px-1">orig=1</code> 可临时取原图。
      </p>
    </section>
  );
}

export default ShareQualityCard;
