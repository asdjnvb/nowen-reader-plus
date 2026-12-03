/**
 * Virtual comic IDs for online source books. Must match source.VirtualID on
 * the backend: `online:<instanceID>:<base64url(UTF-8 book ref)>`.
 */
function base64UrlEncode(value: string): string {
  const bytes = new TextEncoder().encode(value);
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function onlineComicId(instanceId: string, bookRef: string): string {
  return `online:${instanceId}:${base64UrlEncode(bookRef)}`;
}

export function isOnlineComicId(id: string): boolean {
  return id.startsWith("online:");
}

/** 从虚拟 ID 里取出书源实例 ID（换源列表要把当前书源排除掉）。 */
export function onlineInstanceId(id: string): string {
  if (!id.startsWith("online:")) return "";
  const rest = id.slice("online:".length);
  const separator = rest.indexOf(":");
  return separator > 0 ? rest.slice(0, separator) : "";
}
