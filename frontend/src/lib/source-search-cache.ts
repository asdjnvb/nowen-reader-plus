import type { SourceBookGroup, SourceSearchFailure } from "@/api/sources";

/**
 * 最近一次搜索结果只放在模块内存里（不落 localStorage / sessionStorage）：
 *
 * - 切换页面（搜索页 ↔ 发现页、进书详情再返回、切到别的导航页）时组件会
 *   重新挂载，但 JS 模块不重新加载，内存快照仍在，结果原地恢复；
 * - 刷新页面 / 关闭标签会重新加载 JS，内存快照清空，搜索结果随之清空；
 * - 流式搜索每返回一组就即时保存，所以中途切走也不会丢掉已看到的结果。
 */
export interface SearchSnapshot {
  query: string;
  page: number;
  group: string;
  groups: SourceBookGroup[];
  failures: SourceSearchFailure[];
  /** 写入时间（毫秒时间戳）。 */
  at: number;
}

let lastSnapshot: SearchSnapshot | null = null;

/** 保存最近一次搜索结果，供页面切换后恢复；只有真正发起搜索才会覆盖。 */
export function saveLastSnapshot(snapshot: Omit<SearchSnapshot, "at">): void {
  if (typeof window === "undefined" || !snapshot.query.trim()) return;
  lastSnapshot = { ...snapshot, at: Date.now() };
}

/** 读取最近一次搜索结果。刷新页面后模块重新加载，这里返回 null。 */
export function loadLastSnapshot(): SearchSnapshot | null {
  if (typeof window === "undefined") return null;
  return lastSnapshot;
}

/** 清除最近一次搜索结果。 */
export function clearLastSnapshot(): void {
  lastSnapshot = null;
}

// ---------------------------------------------------------------------------
// 首次加载标记
//
// sessionStorage 在刷新后仍在、关标签才消失。用它区分「首次带 q 打开」（深链，
// 需要自动搜索）和「刷新」（内存快照已清，此时即使 URL 带 q 也保持空列表）。
// ---------------------------------------------------------------------------
const BOOT_KEY = "nowen.online.searchBooted";

/** 返回本次标签页是否首次加载搜索页，并打上标记。 */
export function consumeFirstBoot(): boolean {
  if (typeof window === "undefined") return false;
  try {
    const first = !window.sessionStorage.getItem(BOOT_KEY);
    window.sessionStorage.setItem(BOOT_KEY, "1");
    return first;
  } catch {
    return false;
  }
}
