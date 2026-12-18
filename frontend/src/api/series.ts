import { apiClient } from "@/lib/apiClient";
import type { SeriesDetail, SeriesSummary } from "@/types/series";

export async function fetchSeriesDetail(id: string): Promise<SeriesDetail> {
  return apiClient.get<SeriesDetail>(`/api/series/${encodeURIComponent(id)}`);
}

export async function fetchSeries(libraryIds?: string[], search?: string): Promise<SeriesSummary[]> {
  const params = new URLSearchParams();
  if (libraryIds?.length) params.set("libraryIds", libraryIds.join(","));
  if (search) params.set("search", search);
  const query = params.toString();
  const response = await apiClient.get<{ series: SeriesSummary[] }>(`/api/series${query ? `?${query}` : ""}`);
  return response.series || [];
}

/** 切换整个系列的收藏状态（作用于该系列的全部卷）。 */
export async function toggleSeriesFavorite(id: string): Promise<boolean | null> {
  const data = await apiClient.put<{ isFavorite?: boolean }>(
    `/api/series/${encodeURIComponent(id)}/favorite`,
  );
  return data.isFavorite ?? null;
}

export async function updateSeries(
  id: string,
  body: { title?: string; coverComicId?: string; manualLocked?: boolean },
): Promise<void> {
  await apiClient.put(`/api/series/${encodeURIComponent(id)}`, body);
}

export interface SeriesMetadataUpdate {
  title?: string;
  coverUrl?: string;
  author?: string;
  description?: string;
  year?: number | null;
  publisher?: string;
  language?: string;
  genre?: string;
  status?: string;
  externalRating?: number | null;
  externalRatingMax?: number | null;
  externalRatingSource?: string;
  metadataLocked?: boolean;
  manualLocked?: boolean;
}

export async function updateSeriesMetadata(
  id: string,
  body: SeriesMetadataUpdate,
): Promise<void> {
  await apiClient.put(`/api/series/${encodeURIComponent(id)}/metadata`, body);
}

export async function updateSeriesStructure(
  id: string,
  items: Array<{ comicId: string; sectionId?: string; sortIndex: number }>,
): Promise<void> {
  await apiClient.put(`/api/series/${encodeURIComponent(id)}/structure`, { items });
}

export async function setSeriesTags(id: string, tags: string[]): Promise<SeriesSummary["tags"]> {
  const response = await apiClient.put<{ tags: SeriesSummary["tags"] }>(
    `/api/series/${encodeURIComponent(id)}/tags`, { tags },
  );
  return response.tags;
}

export async function setSeriesCategories(id: string, categorySlugs: string[]): Promise<SeriesSummary["categories"]> {
  const response = await apiClient.put<{ categories: SeriesSummary["categories"] }>(
    `/api/series/${encodeURIComponent(id)}/categories`, { categorySlugs },
  );
  return response.categories;
}

export async function rebuildSeries(libraryId?: string): Promise<void> {
  const suffix = libraryId ? `?libraryId=${encodeURIComponent(libraryId)}` : "";
  await apiClient.post(`/api/series/rebuild${suffix}`);
}

export async function redetectSeries(id: string): Promise<void> {
  await apiClient.post(`/api/series/${encodeURIComponent(id)}/re-detect`);
}

export interface SeriesMoveResult {
  success?: boolean;
  seriesId: string;
  libraryId: string;
  rootRelativePath: string;
  coverComicId: string;
  moved: Array<{
    id: string;
    oldId: string;
    libraryId: string;
    filename: string;
    relativePath: string;
    isFolder: boolean;
  }>;
  count: number;
}

/** 把整个系列（全部卷 + 系列记录）转移到目标书库；seriesId 不变，各卷 ID 会变化。 */
export async function moveSeriesToLibrary(
  seriesId: string,
  targetLibraryId: string,
): Promise<SeriesMoveResult> {
  return apiClient.post<SeriesMoveResult>(
    `/api/series/${encodeURIComponent(seriesId)}/move-to-library`,
    { targetLibraryId },
  );
}

export async function removeSeriesRelationship(id: string): Promise<void> {
  await apiClient.delete(`/api/series/${encodeURIComponent(id)}`);
}

export async function deleteSeriesContent(
  id: string,
  options?: { deleteContent?: boolean; deleteFiles?: boolean; deleteEditions?: boolean },
): Promise<{ success: boolean; deletedCount?: number; error?: string }> {
  try {
    const params = new URLSearchParams();
    if (options?.deleteContent !== false) params.set("deleteContent", "true");
    if (options?.deleteFiles) params.set("deleteFiles", "true");
    if (options?.deleteEditions !== undefined) {
      params.set("deleteEditions", options.deleteEditions ? "true" : "false");
    }
    const qs = params.toString();
    const res = await apiClient.delete<{ deletedCount?: number }>(
      `/api/series/${encodeURIComponent(id)}${qs ? `?${qs}` : ""}`,
    );
    return { success: true, deletedCount: res?.deletedCount };
  } catch (e: unknown) {
    const err = e as { status?: number; message?: string };
    return { success: false, error: err?.message || `HTTP ${err?.status ?? "unknown"}` };
  }
}
