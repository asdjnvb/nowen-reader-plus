import { apiPath } from "@/lib/base-path";

export interface FacetItem {
  name: string;
  count: number;
  color?: string;
}

export interface LibraryFacets {
  tags: FacetItem[];
  publishers: FacetItem[];
}

export interface LibraryFacetParams {
  category?: string | null;
  tags?: string[];
  publisher?: string | null;
  contentType?: string;
  readingStatus?: string | null;
  favoritesOnly?: boolean;
  uncategorized?: boolean;
  untagged?: boolean;
  libraryIds?: string[];
  directoryPath?: string | null;
}

function buildQuery(params: LibraryFacetParams): string {
  const search = new URLSearchParams();
  if (params.category) search.set("category", params.category);
  if (params.tags && params.tags.length > 0) search.set("tags", params.tags.join(","));
  if (params.publisher) search.set("publisher", params.publisher);
  if (params.contentType) search.set("contentType", params.contentType);
  if (params.readingStatus) search.set("readingStatus", params.readingStatus);
  if (params.favoritesOnly) search.set("favorites", "true");
  if (params.uncategorized) search.set("uncategorized", "true");
  if (params.untagged) search.set("untagged", "true");
  if (params.libraryIds && params.libraryIds.length > 0) search.set("libraryIds", params.libraryIds.join(","));
  if (params.directoryPath) search.set("directoryPath", params.directoryPath);
  return search.toString();
}

/**
 * 拉取书库筛选行的可选项（标签、原作）。
 *
 * 三个维度互相约束，但每个维度都不受自身已选值约束：选中标签后仍会返回其它
 * 标签（用于替换筛选），选中原作后仍会返回其它原作。
 */
export async function fetchLibraryFacets(
  params: LibraryFacetParams,
  signal?: AbortSignal
): Promise<LibraryFacets> {
  const query = buildQuery(params);
  const res = await fetch(apiPath(`/api/library/facets${query ? `?${query}` : ""}`), {
    signal,
    cache: "no-store",
  });
  if (!res.ok) throw new Error(`Failed to load library facets: ${res.status}`);
  const data = await res.json();
  return {
    tags: Array.isArray(data?.tags) ? data.tags : [],
    publishers: Array.isArray(data?.publishers) ? data.publishers : [],
  };
}
