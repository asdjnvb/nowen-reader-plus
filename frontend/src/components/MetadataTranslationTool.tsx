"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { AlertCircle, CheckCircle2, Languages, Loader2, RotateCcw, Trash2, X } from "lucide-react";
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

interface LibraryItem {
  id: string;
  name: string;
  type: string;
  comicCount?: number;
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
  batchId?: string;
  cancelled?: boolean;
  reason?: string;
}

interface TranslateLog {
  id: number;
  batchId: string;
  kind: string;
  targetId: string;
  title: string;
  status: string;
  reason?: string;
  fromValue?: string;
  toValue?: string;
  engine?: string;
  libraryId?: string;
  createdAt: string;
}

interface LogStats {
  total: number;
  translated: number;
  failed: number;
  skipped: number;
}

type LogStatus = "" | "translated" | "failed" | "skipped";

const KIND_LABEL: Record<string, string> = { comic: "作品", series: "系列", group: "合集" };
const STATUS_LABEL: Record<string, string> = { translated: "已翻译", failed: "失败", skipped: "跳过" };

/**
 * 批量翻译面板（设置 → 元数据与翻译 → 批量翻译）。
 * 支持书库过滤、字段选择、实时进度，以及翻译记录/失败记录回看。
 */
export default function MetadataTranslationTool({ onComplete }: { onComplete?: () => void }) {
  const [engines, setEngines] = useState<TranslationEngine[]>([]);
  const [libraries, setLibraries] = useState<LibraryItem[]>([]);
  const [engine, setEngine] = useState("");
  const [targetLang, setTargetLang] = useState("zh-CN");
  const [fields, setFields] = useState<FieldKey[]>(FIELD_OPTIONS.map((option) => option.key));
  const [selectedLibs, setSelectedLibs] = useState<string[]>([]);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<TranslationProgress | null>(null);
  const [done, setDone] = useState<TranslationProgress | null>(null);
  const [cancelled, setCancelled] = useState(false);
  const [error, setError] = useState("");
  const abortRef = useRef<AbortController | null>(null);

  // 记录回看
  const [logs, setLogs] = useState<TranslateLog[]>([]);
  const [logTotal, setLogTotal] = useState(0);
  const [logStats, setLogStats] = useState<LogStats>({ total: 0, translated: 0, failed: 0, skipped: 0 });
  const [logStatus, setLogStatus] = useState<LogStatus>("");
  const [logBatch, setLogBatch] = useState("");
  const [logsLoading, setLogsLoading] = useState(false);
  const [logError, setLogError] = useState("");

  const loadLogs = useCallback(async (status: LogStatus, batchId: string) => {
    setLogsLoading(true);
    setLogError("");
    try {
      const params = new URLSearchParams({ limit: "200" });
      if (status) params.set("status", status);
      if (batchId) params.set("batchId", batchId);
      const res = await fetch(apiPath(`/api/metadata/translate-logs?${params}`), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      setLogs(data.logs || []);
      setLogTotal(Number(data.total || 0));
      if (data.stats) setLogStats(data.stats);
    } catch (e) {
      setLogError(e instanceof Error ? e.message : "加载记录失败");
    } finally {
      setLogsLoading(false);
    }
  }, []);

  useEffect(() => {
    fetch(apiPath("/api/translate/engines"))
      .then((res) => res.json())
      .then((data) => setEngines((data.engines || []).filter((item: TranslationEngine) => item.available)))
      .catch(() => setEngines([]));
    fetch(apiPath("/api/admin/libraries"))
      .then((res) => res.json())
      .then((data) => setLibraries(data.libraries || []))
      .catch(() => setLibraries([]));
    loadLogs("", "");
  }, [loadLogs]);

  const start = async () => {
    setRunning(true);
    setProgress(null);
    setDone(null);
    setCancelled(false);
    setError("");
    const abort = new AbortController();
    abortRef.current = abort;
    try {
      const res = await fetch(apiPath("/api/metadata/translate-batch"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify({
          targetLang,
          engine: engine || undefined,
          fields,
          libraryIds: selectedLibs.length > 0 ? selectedLibs : undefined,
        }),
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
            // 忽略心跳/非法事件
          }
        }
      }
      onComplete?.();
      // 任务完成后刷新记录（默认看全部，清掉批次筛选以便看到最新）
      setLogStatus("");
      setLogBatch("");
      await loadLogs("", "");
    } catch (err) {
      if ((err as Error).name === "AbortError") {
        // 主动取消：服务端收到断开后会停在当前条目，已完成部分已落库并记入记录
        setCancelled(true);
      } else {
        setError(err instanceof Error ? err.message : "翻译失败");
      }
      setLogStatus("");
      setLogBatch("");
      await loadLogs("", "");
    } finally {
      setRunning(false);
      abortRef.current = null;
    }
  };

  const toggleField = (key: FieldKey) => {
    setFields((prev) => (prev.includes(key) ? prev.filter((item) => item !== key) : [...prev, key]));
  };

  const toggleLibrary = (id: string) => {
    setSelectedLibs((prev) => (prev.includes(id) ? prev.filter((item) => item !== id) : [...prev, id]));
  };

  const clearLogs = async () => {
    const target = logBatch ? `批次「${logBatch}」` : "全部";
    if (!window.confirm(`确定清空${target}翻译记录吗？此操作不可恢复。`)) return;
    try {
      const params = new URLSearchParams();
      if (logBatch) params.set("batchId", logBatch);
      const res = await fetch(apiPath(`/api/metadata/translate-logs?${params}`), {
        method: "DELETE",
        credentials: "include",
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      await loadLogs(logStatus, logBatch);
    } catch (e) {
      setLogError(e instanceof Error ? e.message : "清空失败");
    }
  };

  const changeStatus = (next: LogStatus) => {
    setLogStatus(next);
    loadLogs(next, logBatch);
  };

  const changeBatch = (next: string) => {
    setLogBatch(next);
    loadLogs(logStatus, next);
  };

  return (
    <div className="space-y-5">
      {/* 任务配置 */}
      <div>
        <div className="flex items-center gap-2">
          <Languages className="h-4 w-4 text-accent" />
          <h3 className="text-sm font-semibold text-foreground">执行批量翻译</h3>
        </div>
        <p className="mt-1 text-xs leading-5 text-muted">
          把元数据的标题、简介、类型、系列名与合集名翻译成目标语言；已是目标语言的条目自动跳过。任务会逐条记录成功与失败。
        </p>
      </div>

      <div>
        <span className="block text-sm text-foreground">翻译内容</span>
        <div className="mt-2 grid grid-cols-2 gap-2 sm:grid-cols-3">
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

      <div>
        <div className="flex items-center justify-between gap-2">
          <span className="block text-sm text-foreground">书库范围</span>
          <span className="text-xs text-muted">{selectedLibs.length === 0 ? "全部书库" : `已选 ${selectedLibs.length} 个`}</span>
        </div>
        <div className="mt-2 flex flex-wrap gap-2">
          <button
            type="button"
            onClick={() => setSelectedLibs([])}
            disabled={running}
            className={`rounded-lg border px-3 py-1.5 text-xs transition-colors ${selectedLibs.length === 0 ? "border-accent/50 bg-accent/10 text-foreground" : "border-border text-muted hover:bg-card-hover"}`}
          >
            全部书库
          </button>
          {libraries.map((lib) => {
            const checked = selectedLibs.includes(lib.id);
            return (
              <button
                key={lib.id}
                type="button"
                onClick={() => toggleLibrary(lib.id)}
                disabled={running}
                className={`rounded-lg border px-3 py-1.5 text-xs transition-colors ${checked ? "border-accent/50 bg-accent/10 text-foreground" : "border-border text-muted hover:bg-card-hover"}`}
              >
                {lib.name}{typeof lib.comicCount === "number" ? ` (${lib.comicCount})` : ""}
              </button>
            );
          })}
        </div>
        <p className="mt-2 text-xs leading-5 text-muted">限定书库后只翻译这些书库里的作品与系列；合集名跨书库，此时不参与翻译。</p>
      </div>

      <div className="grid gap-3 sm:grid-cols-2">
        <label className="block text-sm text-foreground">目标语言
          <select value={targetLang} onChange={(event) => setTargetLang(event.target.value)} disabled={running} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent">
            <option value="zh-CN">中文</option>
            <option value="en">English</option>
          </select>
        </label>
        <label className="block text-sm text-foreground">翻译引擎
          <select value={engine} onChange={(event) => setEngine(event.target.value)} disabled={running} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent">
            <option value="">自动选择最优引擎</option>
            {engines.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
          </select>
        </label>
      </div>

      {running && (
        <div className="rounded-lg border border-border bg-background p-4">
          <div className="h-2 overflow-hidden rounded-full bg-border"><div className="h-full rounded-full bg-accent transition-all" style={{ width: `${progress?.percent || 0}%` }} /></div>
          <div className="mt-2 flex justify-between gap-3 text-xs text-muted"><span className="truncate">{progress?.title || "准备翻译..."}</span><span className="shrink-0">{progress?.percent || 0}%</span></div>
        </div>
      )}

      {done && !running && (
        <div className="space-y-2">
          <div className="flex items-start gap-2 rounded-lg border border-emerald-500/30 bg-emerald-500/5 p-3 text-sm text-emerald-500">
            <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" />
            <span>翻译完成：成功 {done.translated ?? done.success ?? 0}，失败 {done.failed || 0}，跳过 {done.skipped || 0}{done.alreadyTarget ? `（其中 ${done.alreadyTarget} 条已是目标语言）` : ""}</span>
          </div>
          {Boolean(done.engineUnavailable) && (
            <div className="rounded-lg border border-amber-500/30 bg-amber-500/5 p-3 text-xs leading-5 text-amber-600">
              有 {done.engineUnavailable} 条需要翻译但没有可用引擎，结果未写入。请先在上方「翻译引擎」分区配置并启用在线引擎。
            </div>
          )}
        </div>
      )}

      {cancelled && !running && (
        <div className="rounded-lg border border-border bg-card p-3 text-xs leading-5 text-muted">
          已取消本次任务，后台停止继续翻译；已完成的部分已写入数据库并记入下方记录。
        </div>
      )}

      {error && (
        <div className="flex items-start gap-2 rounded-lg border border-red-500/30 bg-red-500/5 p-3 text-sm text-red-500">
          <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />{error}
        </div>
      )}

      <div className="flex justify-end gap-2">
        {running ? (
          <button type="button" onClick={() => abortRef.current?.abort()} className="inline-flex min-h-10 items-center gap-2 rounded-lg border border-red-500/30 px-4 text-sm text-red-500 hover:bg-red-500/10"><X className="h-4 w-4" />取消任务</button>
        ) : (
          <button type="button" onClick={start} disabled={fields.length === 0} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:cursor-not-allowed disabled:opacity-40"><Languages className="h-4 w-4" />开始翻译</button>
        )}
      </div>

      {/* 翻译记录 */}
      <div className="border-t border-border/60 pt-5">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex items-center gap-2">
            <h3 className="text-sm font-semibold text-foreground">翻译记录</h3>
            <span className="rounded-full bg-card-hover px-2 py-0.5 text-[11px] text-muted">
              共 {logStats.total} 条{logBatch ? "（当前批次）" : ""} · 成功 {logStats.translated} / 失败 {logStats.failed} / 跳过 {logStats.skipped}
            </span>
          </div>
          <div className="flex items-center gap-2">
            <button type="button" onClick={() => loadLogs(logStatus, logBatch)} className="inline-flex min-h-8 items-center gap-1.5 rounded-lg border border-border px-2.5 text-xs text-muted hover:text-foreground"><RotateCcw className="h-3.5 w-3.5" />刷新</button>
            <button type="button" onClick={clearLogs} className="inline-flex min-h-8 items-center gap-1.5 rounded-lg border border-border px-2.5 text-xs text-muted hover:border-red-500/40 hover:text-red-400"><Trash2 className="h-3.5 w-3.5" />{logBatch ? "清空该批次" : "清空全部"}</button>
          </div>
        </div>

        <div className="mt-3 flex flex-wrap items-center gap-2">
          <div className="flex gap-1 rounded-lg border border-border bg-card p-0.5">
            {([["", "全部"], ["translated", "成功"], ["failed", "失败"], ["skipped", "跳过"]] as [LogStatus, string][]).map(([value, label]) => (
              <button key={value} type="button" onClick={() => changeStatus(value)} className={`rounded-md px-2.5 py-1 text-xs transition-colors ${logStatus === value ? "bg-accent text-white" : "text-muted hover:bg-card-hover hover:text-foreground"}`}>{label}</button>
            ))}
          </div>
          <input
            type="text"
            value={logBatch}
            onChange={(e) => setLogBatch(e.target.value)}
            onKeyDown={(e) => { if (e.key === "Enter") changeBatch(logBatch.trim()); }}
            placeholder="按批次 ID 筛选（回车应用）"
            className="h-8 min-w-0 flex-1 rounded-lg border border-border bg-background px-3 text-xs outline-none focus:border-accent"
          />
        </div>

        {logError && <div className="mt-2 text-xs text-red-400">{logError}</div>}

        <div className="mt-3 overflow-hidden rounded-lg border border-border">
          {logsLoading ? (
            <div className="flex items-center justify-center gap-2 py-10 text-xs text-muted"><Loader2 className="h-4 w-4 animate-spin" />加载记录...</div>
          ) : logs.length === 0 ? (
            <div className="py-10 text-center text-xs text-muted">暂无翻译记录</div>
          ) : (
            <table className="w-full text-left text-xs">
              <thead className="bg-card/60 text-muted">
                <tr>
                  <th className="px-3 py-2 font-medium">对象</th>
                  <th className="px-3 py-2 font-medium">状态</th>
                  <th className="px-3 py-2 font-medium">原文 / 译文</th>
                  <th className="px-3 py-2 font-medium">引擎 / 时间</th>
                </tr>
              </thead>
              <tbody>
                {logs.map((log) => (
                  <tr key={log.id} className="border-t border-border/50 align-top">
                    <td className="px-3 py-2">
                      <div className="font-medium text-foreground">{log.title || log.targetId || "-"}</div>
                      <div className="text-[11px] text-muted">{KIND_LABEL[log.kind] || log.kind} · {log.targetId || "-"}</div>
                    </td>
                    <td className="px-3 py-2">
                      <span className={`rounded px-1.5 py-0.5 text-[11px] ${
                        log.status === "translated" ? "bg-emerald-500/10 text-emerald-500"
                          : log.status === "failed" ? "bg-red-500/10 text-red-400"
                            : "bg-card-hover text-muted"
                      }`}>{STATUS_LABEL[log.status] || log.status}</span>
                    </td>
                    <td className="px-3 py-2 text-muted">
                      {log.status === "failed" ? (
                        <span className="text-red-400">{log.reason || "未知原因"}</span>
                      ) : (
                        <>
                          {log.fromValue && <div className="line-clamp-2 break-all">{log.fromValue}</div>}
                          {log.toValue && <div className="line-clamp-2 break-all text-accent">→ {log.toValue}</div>}
                          {!log.fromValue && !log.toValue && <span className="text-muted">{log.reason || "-"}</span>}
                        </>
                      )}
                    </td>
                    <td className="px-3 py-2 text-muted">
                      <div>{log.engine || "自动"}</div>
                      <div className="text-[11px]">{log.createdAt ? new Date(log.createdAt).toLocaleString() : "-"}</div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
        {logTotal > logs.length && <p className="mt-2 text-xs text-muted">显示最近 {logs.length} 条，共 {logTotal} 条（可加批次 ID 缩小范围）</p>}
      </div>
    </div>
  );
}
