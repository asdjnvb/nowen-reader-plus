import { apiPath } from "@/lib/base-path";
/**
 * 刮削状态管理 — 刮削批处理 Actions
 *
 * 包含：批量刮削启动/停止、统计加载、进度管理等。
 */

import { getState, notify } from "./scraper-core";
import type { BatchMode, ScrapeScope, CompletedItem, MetadataCandidate } from "./scraper-types";

let abortController: AbortController | null = null;

export function setBatchMode(mode: BatchMode) {
  const state = getState();
  if (state.batchRunning) return;
  state.batchMode = mode;
  notify();
}

export function setScrapeScope(scope: ScrapeScope) {
  const state = getState();
  if (state.batchRunning) return;
  state.scrapeScope = scope;
  notify();
}

export function setShowResults(show: boolean) {
  getState().showResults = show;
  notify();
}

export function setUpdateTitle(enabled: boolean) {
  const state = getState();
  if (state.batchRunning) return;
  state.updateTitle = enabled;
  notify();
}

export function setSkipCover(enabled: boolean) {
  const state = getState();
  if (state.batchRunning) return;
  state.skipCover = enabled;
  notify();
}

export function setWriteBack(enabled: boolean) {
  const state = getState();
  if (state.batchRunning) return;
  state.writeBack = enabled;
  notify();
}

/** 勾选/取消某个数据源；全部取消等同于「用默认公开源」。 */
export function toggleBatchSource(id: string) {
  const state = getState();
  if (state.batchRunning) return;
  const next = new Set(state.batchSources);
  if (next.has(id)) next.delete(id);
  else next.add(id);
  state.batchSources = Array.from(next);
  notify();
}

/** 一次选中/清空一组数据源。 */
export function setBatchSources(ids: string[]) {
  const state = getState();
  if (state.batchRunning) return;
  state.batchSources = [...ids];
  notify();
}

export async function loadProviders() {
  const state = getState();
  state.providersLoading = true;
  notify();
  try {
    const res = await fetch(apiPath("/api/metadata/providers"));
    if (res.ok) {
      const data = await res.json();
      const providers = data.providers || [];
      getState().providers = providers;
      // 移除已在「元数据与翻译」中关闭的源，避免旧勾选继续参与批量/系列刮削
      const enabled = new Set(providers.filter((p: { enabled: boolean }) => p.enabled).map((p: { id: string }) => p.id));
      const current = getState();
      current.batchSources = current.batchSources.filter((id) => enabled.has(id));
      current.groupBatchScrapeSources = current.groupBatchScrapeSources.filter((id) => enabled.has(id));
      // 默认批量源全部被禁用时，自动换成当前启用的漫画源
      if (current.groupBatchScrapeSources.length === 0) {
        current.groupBatchScrapeSources = providers
          .filter(
            (p: { enabled: boolean; contentType: string }) =>
              p.enabled && (p.contentType === "comic" || p.contentType === "both")
          )
          .map((p: { id: string }) => p.id);
      }
    }
  } catch {
    // ignore：拿不到源列表时退回默认公开源即可
  } finally {
    getState().providersLoading = false;
    notify();
  }
}

/**
 * 人工确认某条「待确认」候选并写入。
 * 复用 /api/metadata/apply，与手动刮削走同一条写入路径。
 */
export async function applyReviewCandidate(
  comicId: string,
  candidate: MetadataCandidate,
  options: { updateTitle?: boolean; skipCover?: boolean } = {},
) {
  const lang = navigator.language.startsWith("zh") ? "zh" : "en";
  const res = await fetch(apiPath("/api/metadata/apply"), {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      comicId,
      metadata: candidate,
      lang,
      overwrite: true,
      skipCover: options.skipCover ?? true,
    }),
  });
  if (!res.ok) {
    const err = await res.json().catch(() => ({ error: `HTTP ${res.status}` }));
    throw new Error(err.error || "应用失败");
  }
  return res.json();
}

export async function loadStats() {
  const state = getState();
  state.statsLoading = true;
  notify();
  try {
    const res = await fetch(apiPath("/api/metadata/stats"));
    if (res.ok) {
      getState().stats = await res.json();
    }
  } catch {
    // ignore
  } finally {
    getState().statsLoading = false;
    notify();
  }
}

export async function startBatch() {
  const state = getState();
  if (state.batchRunning) return;

  state.batchRunning = true;
  state.currentProgress = null;
  state.batchDone = null;
  state.completedItems = [];
  state.showResults = true;
  notify();

  const abort = new AbortController();
  abortController = abort;

  const endpoint = "/api/metadata/batch";
  const lang = navigator.language.startsWith("zh") ? "zh" : "en";

  try {
    const res = await fetch(apiPath(endpoint), {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        mode: state.scrapeScope,
        lang,
        updateTitle: state.updateTitle,
        skipCover: state.skipCover,
        writeBack: state.writeBack,
        sources: state.batchSources,
      }),
      signal: abort.signal,
    });

    // 处理非SSE错误响应（如AI未配置返回400）
    if (!res.ok) {
      const errData = await res.json().catch(() => ({ error: "Request failed" }));
      const s = getState();
      s.batchDone = { type: "complete", success: 0, failed: 0, total: 0 };
      s.completedItems = [{
        type: "progress",
        current: 0,
        total: 0,
        comicId: "",
        filename: "",
        status: "failed",
        message: errData.error || `HTTP ${res.status}`,
        id: `error-${Date.now()}`,
      } as CompletedItem];
      notify();
      return;
    }

    const reader = res.body?.getReader();
    if (!reader) return;
    const decoder = new TextDecoder();
    let buffer = "";

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split("\n\n");
      buffer = lines.pop() || "";

      for (const line of lines) {
        if (!line.startsWith("data: ")) continue;
        try {
          const data = JSON.parse(line.slice(6));
          const s = getState();
          if (data.type === "complete") {
            s.batchDone = data;
            notify();
          } else if (data.type === "progress") {
            s.currentProgress = data;
            if (
              data.status === "success" ||
              data.status === "failed" ||
              data.status === "skipped" ||
              data.status === "review"
            ) {
              s.completedItems = [
                ...s.completedItems,
                { ...data, id: `${data.comicId}-${Date.now()}` },
              ];
            }
            notify();
          }
        } catch {
          /* skip */
        }
      }
    }
  } catch (err) {
    if ((err as Error).name !== "AbortError") {
      getState().batchDone = { type: "complete", success: 0, failed: 0, total: 0 };
      notify();
    }
  } finally {
    const s = getState();
    s.batchRunning = false;
    abortController = null;
    notify();
    loadStats();
  }
}

export function cancelBatch() {
  abortController?.abort();
  getState().batchRunning = false;
  notify();
}
