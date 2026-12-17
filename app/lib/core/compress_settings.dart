import 'package:flutter/foundation.dart';

/// 阅读页画质档位（与后端 `page-compress.ts` / `config.GetCompressQualityPreset`
/// 的四档预设保持一致）。
///
/// - [original]：原图，不压缩（`orig=1`）
/// - [clarity]：高清，最大宽 2000px / 质量 85 / 目标 300KB
/// - [balanced]：均衡，最大宽 1600px / 质量 75 / 目标 150KB（默认）
/// - [saver]：省流，最大宽 1100px / 质量 60 / 目标 80KB
///
/// 触发阈值统一 64KB。显式档位直传后端 `parsePageCompressOptions`：
/// `cz=1&cth=<阈值KB>&cw=<最大宽>&cq=<质量>&ct=<目标KB>`。
/// 是否真正压缩由站点总开关 `pageCompressEnabled` 决定（关闭时后端返回原图）。
enum ComicQuality {
  original('原图', '完全不压缩，画质最好、流量最大', null, null, null, null),
  clarity('高清', '最大宽 2000px，目标 300KB / 页', 64, 2000, 85, 300),
  balanced('均衡', '最大宽 1600px，目标 150KB / 页（默认）', 64, 1600, 75, 150),
  saver('省流', '最大宽 1100px，目标 80KB / 页', 64, 1100, 60, 80);

  const ComicQuality(
    this.label,
    this.desc,
    this.thresholdKB,
    this.maxWidth,
    this.quality,
    this.targetKB,
  );

  final String label;
  final String desc;
  final int? thresholdKB;
  final int? maxWidth;
  final int? quality;
  final int? targetKB;

  /// 是否走压缩参数；原图为 false。
  bool get isCompressed =>
      thresholdKB != null && maxWidth != null && quality != null;

  /// 发给后端的查询参数（展示用同款）。
  String get queryLabel => isCompressed
      ? 'cz=1&cth=$thresholdKB&cw=$maxWidth&cq=$quality&ct=$targetKB'
      : 'orig=1';

  /// 读取本地偏好；兼容旧版枚举名（dataSaver / high）。
  static ComicQuality fromName(String? name) => ComicQuality.values.firstWhere(
    (e) => e.name == name,
    orElse: () => ComicQuality.balanced,
  );
}

/// 站点级画质压缩配置（`GET /api/site-settings` 的相关字段）。
///
/// - `pageCompressEnabled`：阅读页压缩总开关，关闭时所有压缩请求返回原图
/// - `pageCompressMode`：站内网页阅读器的默认档位（App 用本地选择的档位）
/// - `sharePageCompressMode`：公开分享页在线阅读画质（不影响下载，下载始终原文件）
class SiteCompressSettings {
  const SiteCompressSettings({
    this.pageCompressEnabled = true,
    this.pageCompressMode = ComicQuality.balanced,
    this.sharePageCompressMode = ComicQuality.balanced,
  });

  final bool pageCompressEnabled;
  final ComicQuality pageCompressMode;
  final ComicQuality sharePageCompressMode;

  factory SiteCompressSettings.fromJson(Map<String, dynamic> json) =>
      SiteCompressSettings(
        pageCompressEnabled: json['pageCompressEnabled'] != false,
        pageCompressMode: ComicQuality.fromName(
          json['pageCompressMode'] as String?,
        ),
        sharePageCompressMode: ComicQuality.fromName(
          json['sharePageCompressMode'] as String?,
        ),
      );

  SiteCompressSettings copyWith({
    bool? pageCompressEnabled,
    ComicQuality? pageCompressMode,
    ComicQuality? sharePageCompressMode,
  }) => SiteCompressSettings(
    pageCompressEnabled: pageCompressEnabled ?? this.pageCompressEnabled,
    pageCompressMode: pageCompressMode ?? this.pageCompressMode,
    sharePageCompressMode: sharePageCompressMode ?? this.sharePageCompressMode,
  );
}

/// 站点画质配置的内存缓存（不落盘，进入站点设置时刷新）。
///
/// 站点设置保存后直接更新这里，同一进程内立即生效。
class SiteCompressStore {
  SiteCompressStore._();

  static final ValueNotifier<SiteCompressSettings> current =
      ValueNotifier<SiteCompressSettings>(const SiteCompressSettings());

  static void apply(SiteCompressSettings next) {
    current.value = next;
  }
}
