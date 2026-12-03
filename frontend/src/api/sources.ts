import { apiClient } from "@/lib/apiClient";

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
  capabilities?: string[];
  options?: Record<string, string>;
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
  coverUrl?: string;
  type: "comic" | "novel";
  sourceId: string;
  /** 该书是否已加入「在线书源」书库（由服务端按虚拟 ID 回填）。 */
  inLibrary?: boolean;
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
  "provider" | "name" | "baseUrl" | "enabled" | "adult" | "options"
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

export async function setOnlineLibrary(virtualId: string, payload: OnlineLibraryPayload): Promise<boolean> {
  const response = await apiClient.put<{ success: boolean; inLibrary: boolean }>(
    `/api/sources/library/${encodeURIComponent(virtualId)}`,
    payload,
  );
  return response.inLibrary;
}

export async function fetchOnlineLibraryCount(): Promise<number> {
  const response = await apiClient.get<{ count: number }>("/api/sources/library/count");
  return response.count || 0;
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
