/**
 * 搜索页与发现页各自记住自己选的分组，互不影响：搜索常年在「小说」里翻，
 * 发现页可能只想看「漫画」。localStorage 里分别用一个 key。
 */
const STORAGE_KEYS = {
  search: "nw:sources:group",
  discover: "nw:discover:group",
} as const;

export type GroupPrefScope = keyof typeof STORAGE_KEYS;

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
