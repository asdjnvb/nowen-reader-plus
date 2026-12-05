/**
 * 阅读页画质压缩：把阅读器选项翻译成后端页面接口的查询参数。
 *
 * 后端参数（都在合法范围内钳制，越界值不会造成异常）：
 *   cz=1        开启压缩
 *   cth=<KB>    触发阈值
 *   cw=<px>     压缩后最大宽度
 *   ct=<KB>     目标体积；ct=0 表示不用目标体积模式
 *   orig=1      强制返回原图（「查看原图」入口）
 */

export interface PageCompressSettings {
  pageCompress: boolean;
  pageCompressThresholdKB: number;
  pageCompressMaxWidth: number;
  /**
   * 目标体积（KB），三态：
   *   -1  跟随站点默认值（默认行为）
   *    0  明确关闭目标体积模式，走「固定宽度 + 固定质量」
   *   >0  指定目标体积
   */
  pageCompressTargetKB: number;
}

/** 站点级默认值（管理员在站点设置里配置）。 */
export interface SiteCompressDefaults {
  enabled: boolean;
  thresholdKB: number;
  maxWidth: number;
  /** 站点默认目标体积（KB），0 表示站点也没启用目标体积模式。 */
  targetKB: number;
}

/** 阈值、宽度与目标体积的取值范围，与后端保持一致。 */
export const PAGE_COMPRESS_LIMITS = {
  minThresholdKB: 64,
  maxThresholdKB: 51200,
  minMaxWidth: 320,
  maxMaxWidth: 4096,
  minTargetKB: 32,
  maxTargetKB: 10240,
} as const;

/** 阅读器「跟随站点默认」的哨兵值。 */
export const TARGET_FOLLOW_SITE = -1;

function clamp(value: number, min: number, max: number, fallback: number): number {
  if (!Number.isFinite(value) || value <= 0) return fallback;
  return Math.min(max, Math.max(min, Math.round(value)));
}

/** 把阅读器的三态目标体积解析成实际要发给后端的值（0 = 不用目标体积模式）。 */
export function resolveTargetKB(
  readerTargetKB: number,
  siteTargetKB: number
): number {
  if (readerTargetKB === TARGET_FOLLOW_SITE || !Number.isFinite(readerTargetKB)) {
    return siteTargetKB > 0
      ? clamp(siteTargetKB, PAGE_COMPRESS_LIMITS.minTargetKB, PAGE_COMPRESS_LIMITS.maxTargetKB, 0)
      : 0;
  }
  if (readerTargetKB <= 0) return 0;
  return clamp(
    readerTargetKB,
    PAGE_COMPRESS_LIMITS.minTargetKB,
    PAGE_COMPRESS_LIMITS.maxTargetKB,
    0
  );
}

/**
 * 生成页面压缩的查询串。
 *
 * @param opts      用户在阅读器里的设置
 * @param site      站点级默认值；站点总开关关闭时返回空串（不压缩）
 * @param original  为 true 时强制取原图
 */
export function buildPageCompressQuery(
  opts: PageCompressSettings,
  site: SiteCompressDefaults,
  original = false
): string {
  // 站点总开关关闭：一律不压缩，后端也会兜底忽略参数。
  if (!site.enabled) return "";
  if (original) return "orig=1";
  if (!opts.pageCompress) return "";

  const thresholdKB = clamp(
    opts.pageCompressThresholdKB,
    PAGE_COMPRESS_LIMITS.minThresholdKB,
    PAGE_COMPRESS_LIMITS.maxThresholdKB,
    site.thresholdKB
  );
  const maxWidth = clamp(
    opts.pageCompressMaxWidth,
    PAGE_COMPRESS_LIMITS.minMaxWidth,
    PAGE_COMPRESS_LIMITS.maxMaxWidth,
    site.maxWidth
  );
  // 目标体积始终显式下发，避免前后端对「跟随站点」的解读出现分歧。
  const targetKB = resolveTargetKB(opts.pageCompressTargetKB, site.targetKB);

  return `cz=1&cth=${thresholdKB}&cw=${maxWidth}&ct=${targetKB}`;
}

/** 给页面 URL 追加查询串，自动处理已有 ? 的情况。 */
export function withCompressQuery(url: string, query: string): string {
  if (!query) return url;
  return url + (url.includes("?") ? "&" : "?") + query;
}
