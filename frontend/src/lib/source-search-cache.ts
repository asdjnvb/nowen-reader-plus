import type { SourceBookGroup, SourceSearchFailure } from "@/api/sources";

/**
 * Aggregated search results are cached in the browser so that refreshing the
 * page or navigating back from a book detail still shows what the user just
 * searched, instead of clearing the list and re-querying every site.
 *
 * The snapshot is only a view cache: it lives for a short while, and pressing
 * "搜索" or "刷新结果" always goes to the network.
 */
const PREFIX = "nowen.online.searchSnapshot.v1.";
export const SEARCH_SNAPSHOT_TTL_MS = 30 * 60 * 1000;
const MAX_SNAPSHOTS = 6;

export interface SearchSnapshot {
  query: string;
  page: number;
  group: string;
  groups: SourceBookGroup[];
  failures: SourceSearchFailure[];
  /** 写入时间（毫秒时间戳）。 */
  at: number;
}

function keyOf(query: string, page: number, group: string): string {
  return `${PREFIX}${query.trim()}|${page}|${group}`;
}

function isSnapshot(value: unknown): value is SearchSnapshot {
  if (!value || typeof value !== "object") return false;
  const candidate = value as Partial<SearchSnapshot>;
  return (
    typeof candidate.query === "string" &&
    typeof candidate.page === "number" &&
    typeof candidate.at === "number" &&
    Array.isArray(candidate.groups)
  );
}

function prune(): void {
  if (typeof window === "undefined") return;
  try {
    const entries: { key: string; at: number }[] = [];
    for (let i = 0; i < window.localStorage.length; i += 1) {
      const key = window.localStorage.key(i);
      if (!key || !key.startsWith(PREFIX)) continue;
      try {
        const parsed = JSON.parse(window.localStorage.getItem(key) || "null") as unknown;
        if (!isSnapshot(parsed) || Date.now() - parsed.at > SEARCH_SNAPSHOT_TTL_MS) {
          window.localStorage.removeItem(key);
          continue;
        }
        entries.push({ key, at: parsed.at });
      } catch {
        window.localStorage.removeItem(key);
      }
    }
    entries.sort((left, right) => right.at - left.at);
    entries.slice(MAX_SNAPSHOTS).forEach((entry) => window.localStorage.removeItem(entry.key));
  } catch {
    // A full or disabled storage only costs the cache, never the search.
  }
}

/** Read a still-fresh snapshot for one query/page/group combination. */
export function loadSearchSnapshot(query: string, page: number, group = ""): SearchSnapshot | null {
  if (typeof window === "undefined" || !query.trim()) return null;
  try {
    const raw = window.localStorage.getItem(keyOf(query, page, group));
    if (!raw) return null;
    const parsed = JSON.parse(raw) as unknown;
    if (!isSnapshot(parsed)) return null;
    if (Date.now() - parsed.at > SEARCH_SNAPSHOT_TTL_MS) {
      window.localStorage.removeItem(keyOf(query, page, group));
      return null;
    }
    return parsed;
  } catch {
    return null;
  }
}

/** Store one finished result set. Failures are kept so the hint survives too. */
export function saveSearchSnapshot(snapshot: Omit<SearchSnapshot, "at">): void {
  if (typeof window === "undefined" || !snapshot.query.trim()) return;
  try {
    const payload: SearchSnapshot = { ...snapshot, at: Date.now() };
    window.localStorage.setItem(keyOf(snapshot.query, snapshot.page, snapshot.group), JSON.stringify(payload));
    prune();
  } catch {
    // Quota errors are expected with many large result sets; drop the oldest.
    prune();
  }
}

/** Drop every stored snapshot (used when the user asks for fresh results). */
export function clearSearchSnapshots(): void {
  if (typeof window === "undefined") return;
  try {
    const keys: string[] = [];
    for (let i = 0; i < window.localStorage.length; i += 1) {
      const key = window.localStorage.key(i);
      if (key && key.startsWith(PREFIX)) keys.push(key);
    }
    keys.forEach((key) => window.localStorage.removeItem(key));
  } catch {
    // Ignore: an unreadable storage has nothing worth clearing.
  }
}
