/**
 * 在线书源书库：一个虚拟书库标签，用于展示用户从在线书源加入书库的书。
 *
 * 它不落库，通过 /api/comics?contentType=online 读取；ID 使用不会与真实书库
 * ID 冲突的前缀，选中后前端把请求切到 contentType=online 并清空书库过滤。
 */
export const ONLINE_SHELF_ID = "__online_shelf__";
export const ONLINE_SHELF_NAME = "在线书源";

export function isOnlineShelfId(id: string | undefined | null): boolean {
  return id === ONLINE_SHELF_ID;
}
