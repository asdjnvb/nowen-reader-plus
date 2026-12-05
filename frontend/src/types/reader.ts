// Comic reading modes (no "text" — novels use a dedicated reader)
export type ComicReadingMode = "single" | "double" | "webtoon";

// Legacy alias — kept for backward compatibility
export type ReadingMode = ComicReadingMode | "text";

export type ReadingDirection = "ltr" | "rtl" | "ttb"; // left-to-right, right-to-left (manga), top-to-bottom (webtoon scroll)

// 适应显示模式
export type FitMode = "container" | "width" | "height";

// 阅读器完整选项（持久化到 localStorage）
export interface ReaderOptions {
  // 适应显示
  fitMode: FitMode;
  // 容器宽度（像素或百分比，如 "1200px" 或 "90%"）
  containerWidth: string;
  // 页面渲染模式
  mode: ComicReadingMode;
  // 双页模式：封面单独显示（错页 1 页），日漫见开页对齐用
  doubleCoverAlone: boolean;
  // 双页模式：贴合（去除中间缝），两页在屏幕中央拼接
  doublePageNoGap: boolean;  // 阅读方向
  direction: ReadingDirection;
  // 预加载图片数量
  preloadCount: number;
  // 头部可见性
  headerVisible: boolean;
  // 默认显示档案覆盖层
  defaultOverlay: boolean;
  // 进度跟踪
  progressTracking: boolean;
  // 无限滚动（webtoon 模式）
  infiniteScroll: boolean;
  // 自动翻页间隔（秒），0 表示禁用
  autoPageInterval: number;
  // 图片滤镜
  imageBrightness: number;
  imageContrast: number;
  imageGrayscale: number;
  // 滤镜预设名称（null 表示自定义/手动调整）
  imageFilterPreset: string | null;
  // 真实翻页效果
  pageFlipEffect: "none" | "realistic";
  // 画质压缩：单页原始体积超过阈值时，由后端等比缩小并重编码为 WebP
  pageCompress: boolean;
  // 触发压缩的单页体积阈值（KB）
  pageCompressThresholdKB: number;
  // 压缩后的最大宽度（像素）
  pageCompressMaxWidth: number;
  // 目标体积（KB）：-1 跟随站点默认，0 关闭目标体积模式，>0 指定目标体积
  pageCompressTargetKB: number;
}

export const defaultReaderOptions: ReaderOptions = {
  fitMode: "container",
  containerWidth: "",
  mode: "single",
  doubleCoverAlone: false,
  doublePageNoGap: true,
  direction: "ltr",
  preloadCount: 2,
  headerVisible: true,
  defaultOverlay: false,
  progressTracking: true,
  infiniteScroll: false,
  autoPageInterval: 10,
  imageBrightness: 100,
  imageContrast: 100,
  imageGrayscale: 0,
  imageFilterPreset: null,
  pageFlipEffect: "none",
  pageCompress: true,
  pageCompressThresholdKB: 1024,
  pageCompressMaxWidth: 1600,
  pageCompressTargetKB: -1,
};

export interface ReaderSettings {
  mode: ComicReadingMode;
  direction: ReadingDirection;
  fitMode: "width" | "height" | "contain";
  showPageNumber: boolean;
}

export const defaultReaderSettings: ReaderSettings = {
  mode: "single",
  direction: "ltr",
  fitMode: "contain",
  showPageNumber: true,
};
