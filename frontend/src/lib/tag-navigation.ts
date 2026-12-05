/**
 * Helpers for turning metadata into shelf filter links.
 *
 * Repeated tags parameters preserve punctuation such as colons, ampersands and
 * plus signs. Author/category/genre use their own query keys so they can be
 * combined with tags without collisions.
 */
export type MetadataFilterKind = "tags" | "author" | "publisher" | "category" | "genre";

export function metadataFilterHref(
  kind: MetadataFilterKind,
  value: string,
  basePath = "/books",
): string {
  const params = new URLSearchParams();
  if (kind === "tags") {
    params.append("tags", value);
  } else {
    params.set(kind, value);
  }
  const query = params.toString();
  return query ? `${basePath}?${query}` : basePath;
}

export function tagFilterHref(name: string, basePath = "/books"): string {
  return metadataFilterHref("tags", name, basePath);
}

export function authorFilterHref(name: string, basePath = "/books"): string {
  return metadataFilterHref("author", name, basePath);
}

export function publisherFilterHref(name: string, basePath = "/books"): string {
  return metadataFilterHref("publisher", name, basePath);
}

export function categoryFilterHref(slug: string, basePath = "/books"): string {
  return metadataFilterHref("category", slug, basePath);
}

export function genreFilterHref(name: string, basePath = "/books"): string {
  return metadataFilterHref("genre", name, basePath);
}

/**
 * Some scraped metadata stores the author with its label baked in
 * (e.g. "作者：天蚕土豆"). Strip that prefix so the shelf filter and the
 * displayed name both use the bare author name.
 */
export function stripAuthorLabel(value: string): string {
  return value.replace(/^\s*(?:作者|作\s*者|artist|author)\s*[:：]\s*/i, "").trim();
}

export interface MetadataFilters {
  tags: string[] | null;
  author: string | null;
  publisher: string | null;
  category: string | null;
  genre: string | null;
}

/** Read metadata filters from a location search string. */
export function readMetadataFilters(search: string): MetadataFilters {
  const params = new URLSearchParams(search);
  const tags = params.has("tags")
    ? [...new Set(params.getAll("tags").flatMap((value) => value.split(","))
      .map((name) => name.trim()).filter(Boolean))]
    : null;
  return {
    tags,
    author: params.get("author")?.trim() || null,
    publisher: params.get("publisher")?.trim() || null,
    category: params.get("category")?.trim() || null,
    genre: params.get("genre")?.trim() || null,
  };
}

// Kept for existing callers.
export function readTagFilters(search: string): string[] | null {
  return readMetadataFilters(search).tags;
}
