/**
 * 阅读页画质压缩：档位预设 + 页面接口查询参数。
 *
 * 站点设置和阅读器面板都只选档位，不再暴露具体数值；
 * 档位统一映射到后端的压缩参数（后端仍会钳制越界值）：
 *   cz=1        开启压缩
 *   cth=<KB>    触发阈值
 *   cw=<px>     压缩后最大宽度
 *   cq=<1-100>  质量
 *   ct=<KB>     目标体积
 *   orig=1      强制返回原图（「查看原图」入口）
 */

export type CompressQualityMode = "original" | "clarity" | "balanced" | "saver";
/** 阅读器个人档位：follow 表示跟随站点的默认档。 */
export type CompressQualitySelection = CompressQualityMode | "follow";

export interface CompressPreset {
  value: CompressQualityMode;
  /** 中文标签与说明（站点设置使用；阅读器面板使用多语言文案）。 */
  label: string;
  desc: string;
  thresholdKB: number;
  maxWidth: number;
  quality: number;
  targetKB: number;
}

/** 四档预设，与公开分享页的画质档位完全一致。 */
export const COMPRESS_QUALITY_PRESETS: CompressPreset[] = [
  {
    value: "original",
    label: "原图",
    desc: "完全不压缩，画质最好、流量最大",
    thresholdKB: 1024,
    maxWidth: 1600,
    quality: 75,
    targetKB: 0,
  },
  {
    value: "clarity",
    label: "高清",
    desc: "最大宽 2000px，目标 300KB / 页",
    thresholdKB: 64,
    maxWidth: 2000,
    quality: 85,
    targetKB: 300,
  },
  {
    value: "balanced",
    label: "均衡",
    desc: "最大宽 1600px，目标 150KB / 页（默认）",
    thresholdKB: 64,
    maxWidth: 1600,
    quality: 75,
    targetKB: 150,
  },
  {
    value: "saver",
    label: "省流",
    desc: "最大宽 1100px，目标 80KB / 页",
    thresholdKB: 64,
    maxWidth: 1100,
    quality: 60,
    targetKB: 80,
  },
];

export const DEFAULT_COMPRESS_QUALITY_MODE: CompressQualityMode = "balanced";

export function isCompressQualityMode(value: unknown): value is CompressQualityMode {
  return COMPRESS_QUALITY_PRESETS.some((preset) => preset.value === value);
}

/** 非法或缺失的档位归一到「均衡」。 */
export function normalizeCompressQualityMode(
  value: unknown,
  fallback: CompressQualityMode = DEFAULT_COMPRESS_QUALITY_MODE
): CompressQualityMode {
  return isCompressQualityMode(value) ? value : fallback;
}

export function getCompressPreset(mode: CompressQualityMode): CompressPreset {
  return (
    COMPRESS_QUALITY_PRESETS.find((preset) => preset.value === mode) ??
    COMPRESS_QUALITY_PRESETS[2]
  );
}

export interface PageCompressSettings {
  pageCompress: boolean;
  /** follow = 使用站点默认档；其余为具体档位。 */
  pageCompressMode: CompressQualitySelection;
}

export interface SiteCompressDefaults {
  enabled: boolean;
  /** 站点默认画质档位。 */
  mode: CompressQualityMode;
}

/**
 * 生成页面压缩的查询串。
 *
 * @param opts      用户在阅读器里的开关与档位
 * @param site      站点级总开关与默认档；站点总开关关闭时返回空串（不压缩）
 * @param original  为 true 时强制取原图
 */
export function buildPageCompressQuery(
  opts: PageCompressSettings,
  site: SiteCompressDefaults,
  original = false
): string {
  if (!site.enabled || original || !opts.pageCompress) return "";

  const siteMode = normalizeCompressQualityMode(site.mode);
  const mode =
    opts.pageCompressMode === "follow"
      ? siteMode
      : normalizeCompressQualityMode(opts.pageCompressMode, siteMode);
  if (mode === "original") return "";

  const preset = getCompressPreset(mode);
  return `cz=1&cth=${preset.thresholdKB}&cw=${preset.maxWidth}&cq=${preset.quality}&ct=${preset.targetKB}`;
}

/** 给页面 URL 追加查询串，自动处理已有 ? 的情况。 */
export function withCompressQuery(url: string, query: string): string {
  if (!query) return url;
  return url + (url.includes("?") ? "&" : "?") + query;
}
