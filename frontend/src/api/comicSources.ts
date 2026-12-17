import { apiClient } from "@/lib/apiClient";

/** 内置漫画源（哔咔/禁漫）搜索结果条目。 */
export interface ComicSourceItem {
  source: "bika" | "jm" | string;
  id: string;
  title: string;
  author?: string;
  description?: string;
  cover?: string;
  coverRef?: string;
  categories?: string[];
  tags?: string[];
  pageCount?: number;
  episodeCount?: number;
  finished?: boolean;
}

export interface ComicSourceSearchResponse {
  results: ComicSourceItem[];
  errors?: Record<string, string>;
  source?: string;
  page?: number;
}

export interface ComicDownloadJob {
  id: string;
  source: string;
  comicId: string;
  title: string;
  author: string;
  libraryId: string;
  targetPath: string;
  mode: "single" | "series" | "";
  status: "queued" | "running" | "done" | "skipped" | "failed" | "cancelled";
  stage: string;
  totalChapters: number;
  doneChapters: number;
  totalPages: number;
  donePages: number;
  failedPages: number;
  newComicId: string;
  message: string;
  startedAt: string;
  updatedAt: string;
  finishedAt: string;
}

export async function searchComicSources(
  query: string,
  source: "all" | "bika" | "jm",
  page = 1,
  signal?: AbortSignal,
): Promise<ComicSourceSearchResponse> {
  const params = new URLSearchParams({ q: query, source, page: String(page) });
  // 禁漫搜索经常 6~30s，超时给足 120s（服务端该路由已排除全局 30s 超时）。
  return apiClient.get<ComicSourceSearchResponse>(`/api/comic-sources/search?${params.toString()}`, {
    timeout: 120000,
    signal,
  });
}

export async function downloadComic(
  source: string,
  id: string,
  libraryId: string,
): Promise<{ job: ComicDownloadJob }> {
  return apiClient.post<{ job: ComicDownloadJob }>("/api/comic-sources/download", {
    source,
    id,
    libraryId,
  });
}

export async function fetchComicDownloadJobs(limit = 50): Promise<{ jobs: ComicDownloadJob[] }> {
  return apiClient.get<{ jobs: ComicDownloadJob[] }>(`/api/comic-sources/jobs?limit=${limit}`);
}

export async function cancelComicDownload(jobId: string): Promise<{ cancelled: boolean }> {
  return apiClient.post<{ cancelled: boolean }>(
    `/api/comic-sources/jobs/${encodeURIComponent(jobId)}/cancel`,
  );
}

/** 继续下载失败/已取消的任务（服务端有暂存页时断点续传）。 */
export async function retryComicDownload(jobId: string): Promise<{ job: ComicDownloadJob }> {
  return apiClient.post<{ job: ComicDownloadJob }>(
    `/api/comic-sources/jobs/${encodeURIComponent(jobId)}/retry`,
  );
}

/** 删除任务记录并清理暂存文件；不会删除已写入书库的漫画。 */
export async function deleteComicDownload(jobId: string): Promise<{ deleted: boolean }> {
  return apiClient.delete<{ deleted: boolean }>(
    `/api/comic-sources/jobs/${encodeURIComponent(jobId)}`,
  );
}
