import type { SourceHit } from "@/api/sources";

/**
 * The switch-source list is cached in the browser, keyed by the work (title +
 * author) rather than by one virtual book id, so the detail page, the reader
 * page and every other source of the same novel all read the same snapshot.
 * That is what makes switching to another source instant instead of running
 * the lookup again.
 */
const PREFIX = "nowen.online.alternatives.v1.";
export const ALTERNATIVES_TTL_MS = 30 * 60 * 1000;
const MAX_ENTRIES = 12;

export interface CachedAlternatives {
  hits: SourceHit[];
  /** 写入时间（毫秒时间戳）。 */
  at: number;
  origin?: string;
  /** 当前这本书所在书源的名字，阅读页信息面板要用。 */
  instanceName?: string;
  /** 最后一次回填最新章节的时间，失败的书源不要每次打开都重试。 */
  chaptersAt?: number;
}

interface SaveInput {
  bookId?: string;
  title?: string;
  author?: string;
  hits: SourceHit[];
  origin?: string;
  instanceName?: string;
  chaptersAt?: number;
}

function normalize(value: string | undefined): string {
  if (!value) return "";
  return value
    .toLowerCase()
    .replace(/[《》〈〉「」『』【】[\]()（）\s·:：\-—_.,，。!！?？'"]/g, "");
}

/** Stable key for "one work", tolerant of 《》 and spacing differences. */
export function workCacheKey(title?: string, author?: string): string {
  const work = normalize(title);
  if (!work) return "";
  return `${PREFIX}t:${work}|${normalize(author)}`;
}

function bookCacheKey(bookId?: string): string {
  return bookId ? `${PREFIX}id:${bookId}` : "";
}

function read(key: string): CachedAlternatives | null {
  if (!key) return null;
  try {
    const raw = window.localStorage.getItem(key);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<CachedAlternatives>;
    if (!Array.isArray(parsed.hits) || typeof parsed.at !== "number") return null;
    if (Date.now() - parsed.at > ALTERNATIVES_TTL_MS) {
      window.localStorage.removeItem(key);
      return null;
    }
    return {
      hits: parsed.hits,
      at: parsed.at,
      origin: parsed.origin,
      instanceName: parsed.instanceName,
      chaptersAt: parsed.chaptersAt,
    };
  } catch {
    return null;
  }
}

function prune(): void {
  try {
    const entries: { key: string; at: number }[] = [];
    for (let i = 0; i < window.localStorage.length; i += 1) {
      const key = window.localStorage.key(i);
      if (!key || !key.startsWith(PREFIX)) continue;
      try {
        const parsed = JSON.parse(window.localStorage.getItem(key) || "null") as Partial<CachedAlternatives>;
        if (typeof parsed?.at !== "number" || Date.now() - parsed.at > ALTERNATIVES_TTL_MS) {
          window.localStorage.removeItem(key);
          continue;
        }
        entries.push({ key, at: parsed.at });
      } catch {
        window.localStorage.removeItem(key);
      }
    }
    entries.sort((left, right) => right.at - left.at);
    entries.slice(MAX_ENTRIES).forEach((entry) => window.localStorage.removeItem(entry.key));
  } catch {
    // Cache only; never let storage problems break the panel.
  }
}

/** Read the cached list for a work. Returns the freshest of the two keys. */
export function loadAlternativesCache(input: {
  bookId?: string;
  title?: string;
  author?: string;
}): CachedAlternatives | null {
  if (typeof window === "undefined") return null;
  const candidates = [read(workCacheKey(input.title, input.author)), read(bookCacheKey(input.bookId))].filter(
    (entry): entry is CachedAlternatives => entry !== null,
  );
  if (candidates.length === 0) return null;
  return candidates.reduce((latest, entry) => (entry.at > latest.at ? entry : latest));
}

/** Cache a list under both the work key and the book id. */
export function saveAlternativesCache(input: SaveInput): void {
  if (typeof window === "undefined" || input.hits.length === 0) return;
  const payload: CachedAlternatives = {
    hits: input.hits,
    at: Date.now(),
    origin: input.origin,
    instanceName: input.instanceName,
    chaptersAt: input.chaptersAt,
  };
  try {
    const encoded = JSON.stringify(payload);
    const workKey = workCacheKey(input.title, input.author);
    if (workKey) window.localStorage.setItem(workKey, encoded);
    const bookKey = bookCacheKey(input.bookId);
    if (bookKey) window.localStorage.setItem(bookKey, encoded);
    prune();
  } catch {
    prune();
  }
}

/** Forget a work's list so "重新查找" cannot be answered from the browser. */
export function clearAlternativesCache(input: {
  bookId?: string;
  title?: string;
  author?: string;
}): void {
  if (typeof window === "undefined") return;
  try {
    const keys = [workCacheKey(input.title, input.author), bookCacheKey(input.bookId)].filter(Boolean);
    keys.forEach((key) => window.localStorage.removeItem(key));
  } catch {
    // Ignore.
  }
}

/**
 * 换到另一个书源以后，之前学到的「最新章节」属于原来那个源，不该继续当成
 * 这本书的现状展示：把章节字段清空，候选列表本身留着，下次打开面板重新读。
 */
export function clearAlternativesChapters(input: { bookId?: string; title?: string; author?: string }): void {
  if (typeof window === "undefined") return;
  const keys = [workCacheKey(input.title, input.author), bookCacheKey(input.bookId)].filter(Boolean);
  keys.forEach((key) => {
    try {
      const raw = window.localStorage.getItem(key);
      if (!raw) return;
      const parsed = JSON.parse(raw) as Partial<CachedAlternatives>;
      if (!Array.isArray(parsed.hits)) return;
      parsed.hits = parsed.hits.map((hit) => ({ ...hit, latestChapter: undefined, chapterCount: undefined }));
      parsed.chaptersAt = undefined;
      window.localStorage.setItem(key, JSON.stringify(parsed));
    } catch {
      // Ignore: the panel refetches anyway when the cache is unreadable.
    }
  });
}

/** True when at least one hit still needs its latest chapter filled in. */
export function needsChapterInfo(hits: SourceHit[]): boolean {
  return hits.some((hit) => !hit.latestChapter && (hit.book.type || "novel") !== "comic");
}

/** How long a failed "latest chapter" fetch waits before being retried. */
const CHAPTER_RETRY_MS = 10 * 60 * 1000;

/**
 * Whether the list deserves another chapter lookup. A source whose table of
 * contents cannot be read stays empty, so without this every panel open would
 * repeat the same slow request.
 */
export function shouldEnrichChapters(cached: CachedAlternatives | null): boolean {
  if (!cached || !needsChapterInfo(cached.hits)) return false;
  if (!cached.chaptersAt) return true;
  return Date.now() - cached.chaptersAt > CHAPTER_RETRY_MS;
}
