"use client";

import { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { CheckCircle2, Languages, X } from "lucide-react";
import { apiPath } from "@/lib/base-path";

const FIELD_OPTIONS = [
  { key: "title", label: "标题" },
  { key: "description", label: "简介" },
  { key: "genre", label: "类型" },
  { key: "series", label: "系列名" },
  { key: "collection", label: "合集名" },
] as const;

type FieldKey = (typeof FIELD_OPTIONS)[number]["key"];

interface TranslationEngine {
  id: string;
  name: string;
  available: boolean;
  speed: string;
}

interface TranslationProgress {
  type: string;
  index?: number;
  total?: number;
  percent?: number;
  title?: string;
  success?: number;
  translated?: number;
  failed?: number;
  skipped?: number;
  alreadyTarget?: number;
  engineUnavailable?: number;
  reason?: string;
}

export default function MetadataTranslationTool({ onComplete }: { onComplete?: () => void }) {
  const [open, setOpen] = useState(false);
  const [engines, setEngines] = useState<TranslationEngine[]>([]);
  const [engine, setEngine] = useState("");
  const [targetLang, setTargetLang] = useState("zh-CN");
  const [fields, setFields] = useState<FieldKey[]>(FIELD_OPTIONS.map((option) => option.key));
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<TranslationProgress | null>(null);
  const [done, setDone] = useState<TranslationProgress | null>(null);
  const [error, setError] = useState("");
  const abortRef = useRef<AbortController | null>(null);

  useEffect(() => {
    if (!open || engines.length > 0) return;
    fetch(apiPath("/api/translate/engines"))
      .then((res) => res.json())
      .then((data) => setEngines((data.engines || []).filter((item: TranslationEngine) => item.available)))
      .catch(() => setEngines([]));
  }, [engines.length, open]);

  const start = async () => {
    setRunning(true);
    setProgress(null);
    setDone(null);
    setError("");
    const abort = new AbortController();
    abortRef.current = abort;
    try {
      const res = await fetch(apiPath("/api/metadata/translate-batch"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang, engine: engine || undefined, fields }),
        signal: abort.signal,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const reader = res.body?.getReader();
      if (!reader) throw new Error("服务端未返回进度流");
      const decoder = new TextDecoder();
      let buffer = "";
      while (true) {
        const { done: streamDone, value } = await reader.read();
        if (streamDone) break;
        buffer += decoder.decode(value, { stream: true });
        const events = buffer.split("\n\n");
        buffer = events.pop() || "";
        for (const event of events) {
          if (!event.startsWith("data: ")) continue;
          try {
            const data = JSON.parse(event.slice(6)) as TranslationProgress;
            if (data.type === "done") setDone(data);
            else setProgress(data);
          } catch {
            // Ignore malformed keep-alive events without interrupting the task.
          }
        }
      }
      onComplete?.();
    } catch (err) {
      if ((err as Error).name !== "AbortError") setError(err instanceof Error ? err.message : "翻译失败");
    } finally {
      setRunning(false);
      abortRef.current = null;
    }
  };

  const toggleField = (key: FieldKey) => {
    setFields((prev) => (prev.includes(key) ? prev.filter((item) => item !== key) : [...prev, key]));
  };

  const close = () => {
    if (running) return;
    setOpen(false);
    setProgress(null);
    setDone(null);
    setError("");
  };

  return (
    <>
      <button type="button" onClick={() => setOpen(true)} className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-border px-3 text-xs font-medium text-muted hover:bg-card-hover hover:text-foreground">
        <Languages className="h-4 w-4" />
        <span className="hidden md:inline">批量翻译</span>
      </button>
      {open && createPortal(
        <div className="fixed inset-0 z-[100] overflow-y-auto bg-black/60 p-3 sm:p-4" role="dialog" aria-modal="true" aria-labelledby="metadata-translation-title">
          <div className="flex min-h-full items-center justify-center">
            <div className="my-auto w-full max-w-md rounded-lg border border-border bg-card shadow-2xl">
              <div className="flex items-start justify-between gap-3 border-b border-border px-5 py-3">
                <div>
                  <h2 id="metadata-translation-title" className="text-base font-semibold text-foreground">批量翻译元数据</h2>
                  <p className="mt-1 text-xs text-muted">勾选需要翻译的内容；已经是目标语言的部分会自动跳过。</p>
                </div>
                <button type="button" onClick={close} disabled={running} aria-label="关闭" className="flex h-9 w-9 items-center justify-center rounded-lg text-muted hover:bg-card-hover hover:text-foreground disabled:opacity-40"><X className="h-4 w-4" /></button>
              </div>
              <div className="space-y-3 p-4 sm:p-5">
                <div>
                  <span className="block text-sm text-foreground">翻译内容</span>
                  <div className="mt-2 grid grid-cols-2 gap-2">
                    {FIELD_OPTIONS.map((option) => {
                      const checked = fields.includes(option.key);
                      return (
                        <label
                          key={option.key}
                          className={`flex cursor-pointer items-center gap-2 rounded-lg border px-3 py-2 text-sm transition-colors ${checked ? "border-accent/50 bg-accent/10 text-foreground" : "border-border text-muted hover:bg-card-hover"}`}
                        >
                          <input type="checkbox" checked={checked} onChange={() => toggleField(option.key)} disabled={running} className="h-4 w-4 shrink-0" />
                          <span>{option.label}</span>
                        </label>
                      );
                    })}
                  </div>
                  {fields.length === 0 && <p className="mt-2 text-xs text-amber-500">至少勾选一项才能开始</p>}
                </div>
                <label className="block text-sm text-foreground">目标语言<select value={targetLang} onChange={(event) => setTargetLang(event.target.value)} disabled={running} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"><option value="zh-CN">中文</option><option value="en">English</option></select></label>
                <label className="block text-sm text-foreground">翻译引擎<select value={engine} onChange={(event) => setEngine(event.target.value)} disabled={running} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"><option value="">自动选择最优引擎</option>{engines.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>

                {running && (
                  <div className="rounded-lg border border-border bg-background p-4">
                    <div className="h-2 overflow-hidden rounded-full bg-border"><div className="h-full rounded-full bg-accent transition-all" style={{ width: `${progress?.percent || 0}%` }} /></div>
                    <div className="mt-2 flex justify-between gap-3 text-xs text-muted"><span className="truncate">{progress?.title || "准备翻译..."}</span><span className="shrink-0">{progress?.percent || 0}%</span></div>
                  </div>
                )}
                {done && (
                  <div className="space-y-2">
                    <div className="flex items-start gap-2 rounded-lg border border-emerald-500/30 bg-emerald-500/5 p-3 text-sm text-emerald-500"><CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" /><span>翻译完成：成功 {done.translated ?? done.success ?? 0}，失败 {done.failed || 0}，跳过 {done.skipped || 0}{done.alreadyTarget ? `（其中 ${done.alreadyTarget} 条已是目标语言）` : ""}</span></div>
                    {Boolean(done.engineUnavailable) && (
                      <div className="rounded-lg border border-amber-500/30 bg-amber-500/5 p-3 text-xs leading-5 text-amber-600">
                        有 {done.engineUnavailable} 条需要翻译但没有可用引擎，结果未写入。请到「设置 → 站点配置 → 翻译引擎」配置在线引擎，或先确认首选引擎是否可用。
                      </div>
                    )}
                  </div>
                )}
                {error && <div className="rounded-lg border border-red-500/30 bg-red-500/5 p-3 text-sm text-red-500">{error}</div>}
              </div>
              <div className="flex justify-end gap-2 border-t border-border px-4 py-3 sm:px-5">
                {running ? (
                  <button type="button" onClick={() => abortRef.current?.abort()} className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-red-500/30 px-4 text-sm text-red-500 hover:bg-red-500/10"><X className="h-4 w-4" />取消任务</button>
                ) : (
                  <>
                    <button type="button" onClick={close} className="min-h-10 rounded-lg px-4 text-sm text-muted hover:bg-card-hover hover:text-foreground">关闭</button>
                    <button type="button" onClick={start} disabled={fields.length === 0} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:cursor-not-allowed disabled:opacity-40"><Languages className="h-4 w-4" />开始翻译</button>
                  </>
                )}
              </div>
            </div>
          </div>
        </div>,
        document.body
      )}
    </>
  );
}
