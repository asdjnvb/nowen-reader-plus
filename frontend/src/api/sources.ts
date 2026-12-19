import { apiClient } from "@/lib/apiClient";
import { apiPath } from "@/lib/base-path";

export interface SourceDescriptor {
  id: string;
  name: string;
  version: string;
  capabilities: string[];
  adult?: boolean;
}

export interface SourceInstance {
  id: string;
  provider: string;
  name: string;
  baseUrl: string;
  enabled: boolean;
  adult?: boolean;
  /** 书源分组；空字符串表示未分组。 */
  group?: string;
  capabilities?: string[];
  options?: Record<string, string>;
}

export interface SourceGroupInfo {
  name: string;
  /** 可用（enabled）的成员数，下拉框只显示这个数。 */
  count: number;
  /** 成员总数；含被自动关闭的失效书源。 */
  total?: number;
  disabled?: number;
}

export interface ExploreCategory {
  title: string;
  url: string;
  style?: Record<string, unknown>;
}

export interface LegadoImportResult {
  imported: SourceInstance[];
  skipped: string[];
  errors: string[];
}

export interface SourceBook {
  id: string;
  title: string;
  author?: string;
  description?: string;
  coverUrl?: string;
  type: "comic" | "novel";
  sourceId: string;
  /** 该书是否已加入「在线书源」书库（由服务端按虚拟 ID 回填）。 */
  inLibrary?: boolean;
}

/** 某个书源对同一部作品的一份副本。 */
export interface SourceHit {
  instanceId: string;
  instanceName: string;
  book: SourceBook;
  inLibrary: boolean;
  /** 该站点的最新章节名（换源列表按需回填，搜索结果没有）。 */
  latestChapter?: string;
  /** 该站点的章节总数，和 latestChapter 一起回填。 */
  chapterCount?: number;
  /** 该书源最近几次请求的平均耗时（毫秒）；缺省表示还没测到速度。 */
  latencyMs?: number;
}

/** 跨书源合并后的作品。 */
export interface SourceBookGroup {
  key: string;
  title: string;
  author?: string;
  description?: string;
  coverUrl?: string;
  type: "comic" | "novel";
  sources: SourceHit[];
  /** 后端标记：标题与作者都不含关键词，属于站点模糊匹配的结果。 */
  relevance?: "low";
}

export interface SourceSearchFailure {
  instanceId: string;
  instanceName: string;
  message: string;
}

export interface AggregatedSearchResult {
  query: string;
  page: number;
  groups: SourceBookGroup[];
  failures: SourceSearchFailure[];
}

export interface SourceCatalog {
  providers: SourceDescriptor[];
  instances: SourceInstance[];
}

export async function fetchSourceCatalog(): Promise<SourceCatalog> {
  return apiClient.get<SourceCatalog>("/api/sources");
}

export async function fetchSourceInstances(): Promise<SourceInstance[]> {
  const response = await apiClient.get<{ instances: SourceInstance[] }>("/api/sources/instances");
  return response.instances || [];
}

export type SourceInstancePayload = Pick<
  SourceInstance,
  "provider" | "name" | "baseUrl" | "enabled" | "adult" | "group" | "options"
>;

export async function createSourceInstance(payload: SourceInstancePayload): Promise<SourceInstance> {
  const response = await apiClient.post<{ instance: SourceInstance }>("/api/sources/instances", payload);
  return response.instance;
}

export async function updateSourceInstance(id: string, payload: SourceInstancePayload): Promise<SourceInstance> {
  const response = await apiClient.put<{ instance: SourceInstance }>(
    `/api/sources/instances/${encodeURIComponent(id)}`,
    payload,
  );
  return response.instance;
}

export async function deleteSourceInstance(id: string): Promise<void> {
  await apiClient.delete(`/api/sources/instances/${encodeURIComponent(id)}`);
}

export async function searchSource(id: string, query: string, page = 1): Promise<SourceBook[]> {
  const params = new URLSearchParams({ q: query, page: String(page) });
  const response = await apiClient.get<{ books: SourceBook[] }>(
    `/api/sources/instances/${encodeURIComponent(id)}/search?${params.toString()}`,
  );
  return response.books || [];
}

/** 全部书源聚合搜索，服务端已把同名同作者的作品合并。 */
export async function searchAllSources(
  query: string,
  page = 1,
  group = "",
): Promise<AggregatedSearchResult> {
  const params = new URLSearchParams({ q: query, page: String(page) });
  if (group) params.set("group", group);
  return apiClient.get<AggregatedSearchResult>(`/api/sources/search?${params.toString()}`);
}

/** 切换书源后清掉服务端为这本书存下的「最新章节」摘要。 */
export async function resetAltCatalog(title?: string, author?: string): Promise<void> {
  if (!title) return;
  try {
    await apiClient.post("/api/sources/alternatives/reset-catalog", { title, author: author || "" });
  } catch {
    // 清缓存失败不该挡住换源这个动作本身。
  }
}

/** 先建一个空分组：分组本身由成员推出来，空的只能显式声明。 */
export async function createSourceGroup(name: string): Promise<{ name: string }> {
  return apiClient.post<{ name: string }>("/api/sources/groups", { name });
}

/** 分组列表与每组成员数。 */
export async function fetchSourceGroups(): Promise<{
  groups: SourceGroupInfo[];
  ungrouped: number;
  ungroupedTotal?: number;
}> {
  return apiClient.get<{ groups: SourceGroupInfo[]; ungrouped: number; ungroupedTotal?: number }>(
    "/api/sources/groups",
  );
}

/** 整组启用/停用，用于一键关掉失效分组。 */
export async function setGroupEnabled(name: string, enabled: boolean): Promise<{ updated: number }> {
  return apiClient.put<{ updated: number }>(`/api/sources/groups/${encodeURIComponent(name)}/enabled`, {
    enabled,
  });
}

/** 重命名分组；成员一起跟着改名。 */
export async function renameSourceGroup(from: string, to: string): Promise<{ updated: number }> {
  return apiClient.post<{ updated: number }>("/api/sources/groups/rename", { from, to });
}

/** 清空分组：书源保留，只是变成未分组。 */
export async function clearSourceGroup(name: string): Promise<{ updated: number }> {
  return apiClient.delete<{ updated: number }>(`/api/sources/groups/${encodeURIComponent(name)}`);
}

export interface SourceHealthInfo {
  instanceId: string;
  name: string;
  group?: string;
  enabled: boolean;
  success: number;
  failure: number;
  consecutiveFailures: number;
  lastOkAt?: string;
  lastFailAt?: string;
  lastError?: string;
  avgLatencyMs?: number;
  /** 连续失败过多，已暂时排除在聚合搜索之外。 */
  parked: boolean;
}

/** 每个书源的搜索健康度，失败最多的排在前面。 */
export async function fetchSourceHealth(): Promise<SourceHealthInfo[]> {
  const response = await apiClient.get<{ health: SourceHealthInfo[] }>("/api/sources/health");
  return response.health || [];
}

/** 清掉某个书源的健康记录，让它重新参与搜索。 */
export async function resetSourceHealth(id: string): Promise<void> {
  await apiClient.post(`/api/sources/health/${encodeURIComponent(id)}/reset`, {});
}

/** 把某个书源移动到指定分组（空字符串表示取消分组）。 */
export async function setSourceGroup(id: string, group: string): Promise<SourceInstance> {
  const response = await apiClient.put<{ instance: SourceInstance }>(
    `/api/sources/instances/${encodeURIComponent(id)}/group`,
    { group },
  );
  return response.instance;
}

/**
 * 单独启用/停用一个书源；校验结果页用它覆盖「自动停用」的判断。
 * 旧服务端没有单源启停路由（404）时退回整体保存：先取回完整实例
 * （带 legadoJson），只改 enabled，避免把书源规则清空。
 */
export async function setSourceEnabled(id: string, enabled: boolean): Promise<SourceInstance> {
  try {
    const response = await apiClient.put<{ instance: SourceInstance }>(
      `/api/sources/instances/${encodeURIComponent(id)}/enabled`,
      { enabled },
    );
    return response.instance;
  } catch (err) {
    if ((err as { status?: number }).status !== 404) throw err;
    const instances = await fetchSourceInstances();
    const current = instances.find((item) => item.id === id);
    if (!current) throw err;
    return updateSourceInstance(id, { ...current, enabled });
  }
}

export interface SearchStreamHandlers {
  onGroup: (group: SourceBookGroup) => void;
  onFailure: (failure: SourceSearchFailure) => void;
  onDone: (total: number) => void;
  onError?: (error: Error) => void;
}

/**
 * 流式聚合搜索：服务端每有一个书源返回就推送一次，页面可边搜边显示。
 * 返回一个取消函数，组件卸载或换词时可提前断开。
 */
export function streamSearchSources(
  query: string,
  page: number,
  group: string,
  handlers: SearchStreamHandlers,
): () => void {
  const params = new URLSearchParams({ q: query, page: String(page) });
  if (group) params.set("group", group);
  const controller = new AbortController();

  void (async () => {
    try {
      const response = await fetch(apiPath(`/api/sources/search/stream?${params.toString()}`), {
        credentials: "include",
        signal: controller.signal,
        headers: { Accept: "text/event-stream" },
      });
      if (!response.ok || !response.body) {
        throw new Error(`搜索失败（HTTP ${response.status}）`);
      }
      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      let buffer = "";

      const dispatch = (rawEvent: string) => {
        // One SSE block: lines like "event: x" and "data: {...}".
        let eventName = "message";
        const dataLines: string[] = [];
        for (const line of rawEvent.split("\n")) {
          if (line.startsWith("event:")) eventName = line.slice(6).trim();
          else if (line.startsWith("data:")) dataLines.push(line.slice(5).trim());
        }
        if (dataLines.length === 0) return;
        let payload: unknown;
        try {
          payload = JSON.parse(dataLines.join("\n"));
        } catch {
          return;
        }
        if (eventName === "group") handlers.onGroup(payload as SourceBookGroup);
        else if (eventName === "failure") handlers.onFailure(payload as SourceSearchFailure);
        else if (eventName === "done") {
          const total = (payload as { total?: number }).total ?? 0;
          handlers.onDone(total);
        }
      };

      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let separator = buffer.indexOf("\n\n");
        while (separator !== -1) {
          const rawEvent = buffer.slice(0, separator);
          buffer = buffer.slice(separator + 2);
          dispatch(rawEvent);
          separator = buffer.indexOf("\n\n");
        }
      }
    } catch (error) {
      if ((error as Error).name === "AbortError") return;
      handlers.onError?.(error instanceof Error ? error : new Error("搜索失败"));
    }
  })();

  return () => controller.abort();
}

export interface OnlineBookMeta {
  instanceId?: string;
  instanceName?: string;
  ref?: string;
  title?: string;
  author?: string;
  description?: string;
  coverUrl?: string;
  type?: string;
  tags?: string[];
  status?: string;
  wordCount?: string;
  latestChapter?: string;
  chapterCount?: number;
  cachedAt?: string;
  coverCached?: boolean;
}

export interface OnlineBookDetail {
  id: string;
  instanceId: string;
  instanceName: string;
  inLibrary: boolean;
  book: SourceBook;
  /** 详情接口不再做全源搜索；换源候选由 fetchOnlineAlternatives 单独获取。 */
  alternatives?: SourceHit[];
  meta?: OnlineBookMeta | null;
  /** 上游详情抓取失败时为 true，此时 book 来自本地快照。 */
  stale?: boolean;
  warning?: string;
}

export async function fetchOnlineBook(virtualId: string, refresh = false): Promise<OnlineBookDetail> {
  const suffix = refresh ? "?refresh=1" : "";
  return apiClient.get<OnlineBookDetail>(`/api/sources/books/${encodeURIComponent(virtualId)}${suffix}`);
}

export interface OnlineAlternativesResult {
  alternatives: SourceHit[];
  instanceName?: string;
  cachedAt?: string;
  /** "search" = 复用已缓存的聚合搜索结果；"cross" = 现查了一遍所有书源。 */
  origin?: "search" | "cross" | string;
  cached?: boolean;
}

/** 只在用户点击「换源」时调用，服务端优先复用聚合搜索结果，不会重复精准搜索。 */
export async function fetchOnlineAlternatives(
  virtualId: string,
  limit = 8,
  refresh = false,
): Promise<OnlineAlternativesResult> {
  const params = new URLSearchParams({ limit: String(limit) });
  if (refresh) params.set("refresh", "1");
  return apiClient.get<OnlineAlternativesResult>(
    `/api/sources/alternatives/${encodeURIComponent(virtualId)}?${params.toString()}`,
  );
}

export interface AlternativeChapterInfo {
  id: string;
  instanceId: string;
  latestChapter?: string;
  chapterCount?: number;
}

/**
 * 回填换源候选的最新章节名。列表本身秒开，这一请求只负责补齐「最新章节」，
 * 服务端会读目录并缓存，所以第二次打开是免费的。
 */
export async function fetchAlternativeChapters(virtualId: string): Promise<AlternativeChapterInfo[]> {
  const response = await apiClient.get<{ items: AlternativeChapterInfo[] }>(
    `/api/sources/alternatives/${encodeURIComponent(virtualId)}/chapters`,
  );
  return response.items || [];
}

export async function fetchExploreCategories(id: string): Promise<ExploreCategory[]> {
  const response = await apiClient.get<{ categories: ExploreCategory[] }>(
    `/api/sources/instances/${encodeURIComponent(id)}/explore`,
  );
  return response.categories || [];
}

export async function exploreSource(id: string, index: number, page = 1): Promise<SourceBook[]> {
  const params = new URLSearchParams({ page: String(page) });
  const response = await apiClient.get<{ books: SourceBook[] }>(
    `/api/sources/instances/${encodeURIComponent(id)}/explore/${index}?${params.toString()}`,
  );
  return response.books || [];
}

/** 在线书源书库：加入/移出一本书。 */
export interface OnlineLibraryPayload {
  inLibrary: boolean;
  title?: string;
  author?: string;
  description?: string;
  coverUrl?: string;
  type?: "comic" | "novel";
}

export interface SetOnlineLibraryResult {
  inLibrary: boolean;
  /** 服务端是否成功抓取并缓存了详情（失败时用列表页字段兜底）。 */
  cached?: boolean;
  meta?: OnlineBookMeta;
  warning?: string;
}

export async function setOnlineLibrary(
  virtualId: string,
  payload: OnlineLibraryPayload,
): Promise<SetOnlineLibraryResult> {
  const response = await apiClient.put<{
    success: boolean;
    inLibrary: boolean;
    cached?: boolean;
    meta?: OnlineBookMeta;
    warning?: string;
  }>(`/api/sources/library/${encodeURIComponent(virtualId)}`, payload);
  return {
    inLibrary: response.inLibrary,
    cached: response.cached,
    meta: response.meta,
    warning: response.warning,
  };
}

export interface ChapterCacheJob {
  comicId: string;
  kind: string;
  status: string;
  total: number;
  done: number;
  failed: number;
  message?: string;
  startedAt?: string;
  updatedAt?: string;
}

export interface ChapterCacheStatus {
  cachedCount: number;
  cached: number[];
  job: ChapterCacheJob | null;
}

export async function fetchChapterCacheStatus(virtualId: string): Promise<ChapterCacheStatus> {
  return apiClient.get<ChapterCacheStatus>(
    `/api/sources/chapters/cache/${encodeURIComponent(virtualId)}`,
  );
}

export async function startChapterCache(
  virtualId: string,
  mode: "initial" | "around" | "all",
  from = 0,
): Promise<{ job: ChapterCacheJob }> {
  return apiClient.post<{ job: ChapterCacheJob }>(
    `/api/sources/chapters/cache/${encodeURIComponent(virtualId)}`,
    { mode, from },
  );
}

export async function cancelChapterCache(virtualId: string): Promise<void> {
  await apiClient.delete(`/api/sources/chapters/cache/${encodeURIComponent(virtualId)}`);
}

export async function clearChapterCache(virtualId: string): Promise<void> {
  await apiClient.delete(`/api/sources/chapters/cache/${encodeURIComponent(virtualId)}/all`);
}

export async function fetchOnlineLibraryCount(): Promise<number> {
  const response = await apiClient.get<{ count: number }>("/api/sources/library/count");
  return response.count || 0;
}

export interface VerifyStep {
  key: string;
  name: string;
  ok: boolean;
  skipped?: boolean;
  /** 跑通了但没证明什么（例如搜索无结果），不算失败。 */
  warning?: boolean;
  message?: string;
  samples?: string[];
  durationMs: number;
}

export interface VerifyResult {
  instanceId: string;
  name: string;
  ok: boolean;
  score: number;
  error?: string;
  checkedAt: string;
  steps: VerifyStep[];
}

/** 校验单个书源：站点、搜索、详情、目录、正文逐项检查。 */
export async function verifySource(id: string): Promise<VerifyResult> {
  return apiClient.post<VerifyResult>(
    `/api/sources/instances/${encodeURIComponent(id)}/verify`,
    {},
    { timeout: 120000 },
  );
}

/**
 * 批量校验；不传 ids 时校验全部已启用书源。
 * 上百个源逐个发请求，默认 30s 的请求超时根本不够，这里单独放宽到 10 分钟。
 */
export async function verifySources(ids?: string[]): Promise<VerifyResult[]> {
  const response = await apiClient.post<{ results: VerifyResult[] }>(
    "/api/sources/verify",
    { ids: ids || [] },
    { timeout: 600000 },
  );
  return response.results || [];
}

export async function importLegadoJSON(json: string): Promise<LegadoImportResult> {
  return apiClient.post<LegadoImportResult>("/api/sources/import", { json });
}

export async function importLegadoSubscription(url: string): Promise<LegadoImportResult> {
  return apiClient.post<LegadoImportResult>("/api/sources/import", { subscription: url });
}

export async function importLegadoFile(file: File): Promise<LegadoImportResult> {
  const form = new FormData();
  form.append("file", file);
  return apiClient.upload<LegadoImportResult>("/api/sources/import/file", form);
}

/** 导出书源：返回开源阅读 3.0 书源数组（可重新导入本系统或阅读 App）。
 *  group 省略=全部；传分组名=该分组；传 "__ungrouped__"=未分组。 */
export async function exportLegadoSources(group?: string): Promise<{
  sources: Record<string, unknown>[];
  count: number;
  group: string;
}> {
  const query = group ? `?group=${encodeURIComponent(group)}` : "";
  return apiClient.get(`/api/sources/export${query}`);
}

/** 触发浏览器下载 JSON 文件。 */
export function downloadJSON(filename: string, data: unknown): void {
  const blob = new Blob([JSON.stringify(data, null, 2)], { type: "application/json;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  URL.revokeObjectURL(url);
}

export interface SourceCacheStats {
  manifests: { entries: number; bytes: number };
  contents: { entries: number; bytes: number };
  images: { entries: number; bytes: number };
}

export async function fetchSourceCacheStats(): Promise<SourceCacheStats> {
  return apiClient.get<SourceCacheStats>("/api/sources/cache/stats");
}

export async function clearSourceCache(): Promise<void> {
  await apiClient.delete("/api/sources/cache");
}

// ── 在线书 → 本地书库导入 ────────────────────────────────────

export interface OnlineImportJob {
  comicId: string;
  status: "running" | "done" | "failed" | "cancelled" | string;
  stage: "fetching" | "merging" | "writing" | "scanning" | "finished" | string;
  total: number;
  done: number;
  failed: number;
  format: "txt" | "epub" | string;
  libraryId: string;
  targetPath: string;
  newComicId: string;
  message: string;
  startedAt: string;
  updatedAt: string;
}

export async function startOnlineImport(
  virtualId: string,
  options: { libraryId: string; format: "txt" | "epub" },
): Promise<{ job: OnlineImportJob }> {
  return apiClient.post<{ job: OnlineImportJob }>(
    `/api/sources/import/${encodeURIComponent(virtualId)}`,
    options,
  );
}

export async function fetchOnlineImportStatus(virtualId: string): Promise<OnlineImportJob | null> {
  const response = await apiClient.get<{ job: OnlineImportJob | null }>(
    `/api/sources/import/${encodeURIComponent(virtualId)}`,
  );
  return response.job ?? null;
}

export async function cancelOnlineImport(virtualId: string): Promise<void> {
  await apiClient.delete(`/api/sources/import/${encodeURIComponent(virtualId)}`);
}
