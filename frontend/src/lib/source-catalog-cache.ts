import type { SourceCacheStats, SourceDescriptor, SourceInstance } from "@/api/sources";

/**
 * 书源目录（实例 + 分组 + 统计）在前端留一份快照：
 * 页面每次打开都重新拉一遍接口，冷启动时还会看到「加载中…」闪一下；
 * 配上这份快照就能先把上次的列表直接铺出来，再在后台对齐服务端。
 */
export interface SourceCatalogSnapshot {
  instances: SourceInstance[];
  providers: SourceDescriptor[];
  stats: SourceCacheStats | null;
  /** 快照时间戳，用来在界面上标「缓存于 mm:ss」。 */
  at: number;
}

const STORAGE_KEY = "nw:sources:catalog:v1";

// 同一会话内反复进出页面时连 JSON.parse 都省掉；localStorage 负责跨刷新。
let memory: SourceCatalogSnapshot | null = null;
let loadedFromStorage = false;

function readStorage(): SourceCatalogSnapshot | null {
  if (typeof window === "undefined") return null;
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<SourceCatalogSnapshot>;
    if (!Array.isArray(parsed.instances) || !Array.isArray(parsed.providers)) return null;
    return {
      instances: parsed.instances,
      providers: parsed.providers,
      stats: parsed.stats ?? null,
      at: typeof parsed.at === "number" ? parsed.at : 0,
    };
  } catch {
    return null;
  }
}

/** 上次拿到的书源目录；没有就返回 null。不做时间判断，调用方自己决定要不要用。 */
export function loadSourceCatalogCache(): SourceCatalogSnapshot | null {
  if (memory) return memory;
  if (loadedFromStorage) return null;
  loadedFromStorage = true;
  memory = readStorage();
  return memory;
}

export function saveSourceCatalogCache(snapshot: Omit<SourceCatalogSnapshot, "at">): void {
  const value: SourceCatalogSnapshot = { ...snapshot, at: Date.now() };
  memory = value;
  loadedFromStorage = true;
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(value));
  } catch {
    // 超出配额时静默放弃：快照只是让页面先亮起来，不影响正确性。
  }
}

/** 清掉快照；书源被增删改之后由调用方决定要不要立刻重存。 */
export function clearSourceCatalogCache(): void {
  memory = null;
  loadedFromStorage = true;
  if (typeof window === "undefined") return;
  try {
    window.localStorage.removeItem(STORAGE_KEY);
  } catch {
    // ignore
  }
}
