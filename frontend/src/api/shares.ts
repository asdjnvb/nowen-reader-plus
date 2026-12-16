import { apiPath, appPath } from "@/lib/base-path";

// ============================================================
// 类型
// ============================================================

export interface ComicShare {
  id: string;
  comicId: string;
  /** 系列分享时绑定的系列 ID；单本分享为空 */
  seriesId?: string;
  /** 分享目标类型 */
  targetType?: "comic" | "series";
  createdBy: string;
  createdByName?: string;
  enabled: boolean;
  /** 是否允许拿到链接的人下载原文件 */
  allowDownload: boolean;
  expiresAt: string | null;
  viewCount: number;
  lastViewedAt: string | null;
  createdAt: string;
  /** 列表/管理展示用：系列分享时为系列标题/作者 */
  comicTitle?: string;
  comicAuthor?: string;
  comicAvailable: boolean;
}

export interface ShareSeriesItem {
  index: number;
  title: string;
  displayLabel?: string;
  coverUrl: string;
  isNovel: boolean;
  isPdf: boolean;
  pageCount: number;
  downloadUrl?: string;
}

export interface SharePageItem {
  index: number;
  title?: string;
  /** 已包含 base path 的只读地址（图片页或章节接口） */
  url: string;
}

export interface SharePublicInfo {
  readOnly: true;
  /** 单本分享为 comic；系列分享的根信息为 series，某一卷为 comic */
  targetType?: "comic" | "series";
  token: string;
  comicId?: string;
  /** 系列分享根信息 */
  seriesId?: string;
  totalItems?: number;
  items?: ShareSeriesItem[];
  /** 当前阅读单元在系列中的序号（系列某一卷） */
  itemIndex?: number;
  /** 系列某一卷在分组里的显示名（如「第 1 卷」） */
  displayLabel?: string;
  title: string;
  author: string;
  description: string;
  coverUrl: string;
  /** 小说章节接口前缀（已含 base path），跨单本/系列卷共用 */
  chapterBase?: string;
  isNovel?: boolean;
  isPdf?: boolean;
  totalPages?: number;
  pages?: SharePageItem[];
  /** 该分享是否允许下载原文件 */
  allowDownload: boolean;
  /** 允许下载时的下载地址（含 base path）；否则为空字符串 */
  downloadUrl?: string;
  createdAt: string;
  expiresAt: string | null;
}

export interface ShareChapterContent {
  content: string;
  title: string;
  mimeType: string;
}

export class ShareApiError extends Error {
  status: number;
  code?: string;
  constructor(message: string, status: number, code?: string) {
    super(message);
    this.name = "ShareApiError";
    this.status = status;
    this.code = code;
  }
}

async function parseError(res: Response, fallback: string): Promise<ShareApiError> {
  let message = fallback;
  let code: string | undefined;
  try {
    const data = await res.json();
    if (data && typeof data.error === "string" && data.error) message = data.error;
    if (data && typeof data.code === "string") code = data.code;
  } catch {
    // 非 JSON 响应
  }
  return new ShareApiError(message, res.status, code);
}

async function requestJson<T>(path: string, init?: RequestInit, fallback = "请求失败"): Promise<T> {
  const res = await fetch(apiPath(path), {
    credentials: "include",
    ...init,
    headers: {
      ...(init?.body ? { "Content-Type": "application/json" } : {}),
      ...(init?.headers || {}),
    },
  });
  if (!res.ok) throw await parseError(res, `${fallback}（HTTP ${res.status}）`);
  return (await res.json()) as T;
}

// ============================================================
// 详情页：对某本作品创建 / 查看 / 撤销分享
// ============================================================

export async function fetchComicShares(comicId: string): Promise<ComicShare[]> {
  const data = await requestJson<{ shares: ComicShare[] }>(
    `/api/comics/${encodeURIComponent(comicId)}/share`,
    undefined,
    "读取分享列表失败"
  );
  return data.shares || [];
}

export async function createComicShare(
  comicId: string,
  expiresInDays: number,
  allowDownload = false
): Promise<ComicShare> {
  const data = await requestJson<{ share: ComicShare }>(
    `/api/comics/${encodeURIComponent(comicId)}/share`,
    { method: "POST", body: JSON.stringify({ expiresInDays, allowDownload }) },
    "创建分享失败"
  );
  return data.share;
}

export async function revokeComicShare(comicId: string, shareId?: string): Promise<number> {
  const path = shareId
    ? `/api/comics/${encodeURIComponent(comicId)}/share/${encodeURIComponent(shareId)}`
    : `/api/comics/${encodeURIComponent(comicId)}/share`;
  const data = await requestJson<{ deleted: number }>(path, { method: "DELETE" }, "撤销分享失败");
  return data.deleted || 0;
}

// ============================================================
// 系列页：对整个系列创建 / 查看 / 撤销分享
// ============================================================

export async function fetchSeriesShares(seriesId: string): Promise<ComicShare[]> {
  const data = await requestJson<{ shares: ComicShare[] }>(
    `/api/series/${encodeURIComponent(seriesId)}/share`,
    undefined,
    "读取分享列表失败"
  );
  return data.shares || [];
}

export async function createSeriesShare(
  seriesId: string,
  expiresInDays: number,
  allowDownload = false
): Promise<ComicShare> {
  const data = await requestJson<{ share: ComicShare }>(
    `/api/series/${encodeURIComponent(seriesId)}/share`,
    { method: "POST", body: JSON.stringify({ expiresInDays, allowDownload }) },
    "创建分享失败"
  );
  return data.share;
}

export async function revokeSeriesShare(seriesId: string, shareId?: string): Promise<number> {
  const path = shareId
    ? `/api/series/${encodeURIComponent(seriesId)}/share/${encodeURIComponent(shareId)}`
    : `/api/series/${encodeURIComponent(seriesId)}/share`;
  const data = await requestJson<{ deleted: number }>(path, { method: "DELETE" }, "撤销分享失败");
  return data.deleted || 0;
}

// ============================================================
// 设置页：分享管理（管理员）
// ============================================================

export async function fetchAllShares(): Promise<ComicShare[]> {
  const data = await requestJson<{ shares: ComicShare[] }>(`/api/shares`, undefined, "读取分享列表失败");
  return data.shares || [];
}

export async function updateShare(
  id: string,
  patch: { enabled?: boolean; allowDownload?: boolean; expiresInDays?: number }
): Promise<ComicShare> {
  const data = await requestJson<{ share: ComicShare }>(
    `/api/shares/${encodeURIComponent(id)}`,
    { method: "PUT", body: JSON.stringify(patch) },
    "更新分享失败"
  );
  return data.share;
}

export async function deleteShareAdmin(id: string): Promise<void> {
  await requestJson<{ success: boolean }>(
    `/api/shares/${encodeURIComponent(id)}`,
    { method: "DELETE" },
    "删除分享失败"
  );
}

// ============================================================
// 公开只读（无需登录）
// ============================================================

export async function fetchPublicShare(token: string, signal?: AbortSignal): Promise<SharePublicInfo> {
  const res = await fetch(apiPath(`/api/share/${encodeURIComponent(token)}`), {
    credentials: "omit",
    signal,
  });
  if (!res.ok) throw await parseError(res, "分享链接不可用");
  return (await res.json()) as SharePublicInfo;
}

/** 读取系列分享中某一卷的只读阅读信息（与单本分享的 SharePublicInfo 同形）。 */
export async function fetchPublicShareItem(
  token: string,
  itemIndex: number,
  signal?: AbortSignal
): Promise<SharePublicInfo> {
  const res = await fetch(
    apiPath(`/api/share/${encodeURIComponent(token)}/item/${itemIndex}`),
    { credentials: "omit", signal }
  );
  if (!res.ok) throw await parseError(res, "该卷暂时无法阅读");
  return (await res.json()) as SharePublicInfo;
}

/** 读取小说章节内容；chapterBase 来自分享信息里的 chapterBase（已含 base path）。 */
export async function fetchShareChapter(
  chapterBase: string,
  chapterIndex: number,
  signal?: AbortSignal
): Promise<ShareChapterContent> {
  const res = await fetch(`${chapterBase}/chapter/${chapterIndex}`, {
    credentials: "omit",
    signal,
  });
  if (!res.ok) throw await parseError(res, "章节加载失败");
  return (await res.json()) as ShareChapterContent;
}

/** 拼接可对外发送的完整分享链接（含 base path）。 */
export function buildShareUrl(token: string): string {
  const origin = typeof window !== "undefined" ? window.location.origin : "";
  return `${origin}${appPath(`/share/${token}`)}`;
}

/** 复制文本；局域网 HTTP 下 navigator.clipboard 不可用时退回到 execCommand。 */
export async function copyToClipboard(text: string): Promise<void> {
  if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      return;
    } catch {
      // fall through to legacy path
    }
  }
  const textarea = document.createElement("textarea");
  textarea.value = text;
  textarea.style.position = "fixed";
  textarea.style.opacity = "0";
  textarea.setAttribute("readonly", "");
  document.body.appendChild(textarea);
  textarea.select();
  textarea.setSelectionRange(0, text.length);
  let copied = false;
  try {
    copied = document.execCommand("copy");
  } finally {
    textarea.remove();
  }
  if (!copied) throw new Error("复制失败，请手动选中链接复制");
}

/** 分享失效/可用状态（前端展示用）。 */
export type ShareState = "active" | "disabled" | "expired" | "missing";

export function getShareState(share: Pick<ComicShare, "enabled" | "expiresAt" | "comicAvailable">): ShareState {
  if (!share.comicAvailable) return "missing";
  if (!share.enabled) return "disabled";
  if (share.expiresAt) {
    const t = new Date(share.expiresAt).getTime();
    if (!Number.isNaN(t) && t <= Date.now()) return "expired";
  }
  return "active";
}
