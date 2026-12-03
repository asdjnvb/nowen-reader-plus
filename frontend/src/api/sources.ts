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
  options?: Record<string, string>;
}

export interface SourceBook {
  id: string;
  title: string;
  author?: string;
  coverUrl?: string;
  type: "comic" | "novel";
  sourceId: string;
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
