/**
 * 搜索页与发现页各自记住自己选的分组，互不影响：搜索常年在「小说」里翻，
 * 发现页可能只想看「漫画」。localStorage 里分别用一个 key。
 */
const STORAGE_KEYS = {
  search: "nw:sources:group",
  discover: "nw:discover:group",
} as const;

export type GroupPrefScope = keyof typeof STORAGE_KEYS;

/**
 * 「未分组」在下拉里需要一个区别于「全部分组」的值：空串是「不过滤」，
 * 所以用这个哨兵值表示只看没有分组的书源，后端认得同一个字符串。
 */
export const UNGROUPED_FILTER = "__ungrouped__";

export function loadGroupPref(scope: GroupPrefScope): string {
  if (typeof window === "undefined") return "";
  try {
    return window.localStorage.getItem(STORAGE_KEYS[scope]) || "";
  } catch {
    return "";
  }
}

export function saveGroupPref(scope: GroupPrefScope, group: string): void {
  if (typeof window === "undefined") return;
  try {
    if (group) window.localStorage.setItem(STORAGE_KEYS[scope], group);
    else window.localStorage.removeItem(STORAGE_KEYS[scope]);
  } catch {
    // 隐私模式下写入会抛错；记住分组只是便利功能，忽略即可。
  }
}

/** 「这个书源属不属于当前筛选」的唯一判断，搜索页和发现页共用。 */
export function matchesGroupFilter(group: string | undefined, filter: string): boolean {
  if (!filter) return true;
  const value = (group || "").trim();
  if (filter === UNGROUPED_FILTER) return value === "";
  return value === filter;
}
