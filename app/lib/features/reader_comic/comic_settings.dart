import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/compress_settings.dart';
import '../../core/orientation.dart';

export '../../core/compress_settings.dart' show ComicQuality;

/// 页面模式（原型 P8b「页面模式」）。
///
/// - [single] 单页：一次一张
/// - [double] 双页：两页拼一屏（默认）
/// - [strip] 长条：竖向连续滚动，像看长图一样往下拉
enum ComicPageMode {
  single('单页'),
  double('双页'),
  strip('长条');

  const ComicPageMode(this.label);

  final String label;

  bool get isDouble => this == ComicPageMode.double;

  static ComicPageMode fromName(String? name) => ComicPageMode.values
      .firstWhere((e) => e.name == name, orElse: () => ComicPageMode.single);
}

/// 翻页方向。`rtl` 是国漫/日漫习惯（右→左），PageView 用 reverse 实现。
enum ComicDirection {
  rtl('右→左'),
  ltr('左→右');

  const ComicDirection(this.label);
  final String label;

  static ComicDirection fromName(String? name) => ComicDirection.values
      .firstWhere((e) => e.name == name, orElse: () => ComicDirection.rtl);
}

/// 阅读背景。漫画以图为主，背景只在留白和长条页缝里露出来，
/// 但深色看久了闷、米白适合白底扫图，给三档够用。
enum ComicBackdrop {
  ink('纯黑', Color(0xFF000000)),
  graphite('深灰', Color(0xFF0E1014)),
  paper('米白', Color(0xFFF1EDE4));

  const ComicBackdrop(this.label, this.color);
  final String label;
  final Color color;

  /// 米白底上要反过来用深色文字/图标
  bool get isLight => this == ComicBackdrop.paper;

  static ComicBackdrop fromName(String? name) => ComicBackdrop.values
      .firstWhere((e) => e.name == name, orElse: () => ComicBackdrop.graphite);
}

/// 阅读方向锁。全局默认锁竖屏，只在漫画阅读器里按需放开：
/// 双页 / 宽图横过来看更舒服，退出阅读器会恢复竖屏锁定。
enum ComicOrientation {
  portrait('竖屏'),
  landscape('横屏'),
  auto('自动旋转');

  const ComicOrientation(this.label);
  final String label;

  static ComicOrientation fromName(String? name) => ComicOrientation.values
      .firstWhere((e) => e.name == name, orElse: () => ComicOrientation.portrait);
}

/// 漫画阅读器偏好。只作用于漫画阅读器，和小说阅读设置互不影响（原型 P8b 的要求）。
class ComicSettings {
  const ComicSettings({
    this.doublePage = false,
    this.pageMode = ComicPageMode.single,
    this.direction = ComicDirection.rtl,
    this.quality = ComicQuality.balanced,
    this.brightness = 1,
    this.backdrop = ComicBackdrop.graphite,
    this.autoSeconds = 0,
    this.immersive = true,
    this.precacheBack = 2,
    this.precacheForward = 4,
    this.volumePrecache = 4,
    this.orientation = ComicOrientation.portrait,
    this.volumeKeys = true,
  });

  final bool doublePage;

  /// 页面模式。[ComicPageMode.strip] 是长条竖向滚动。
  /// [doublePage] 是老字段，保留是为了兼容已存的偏好值。
  final ComicPageMode pageMode;
  final ComicDirection direction;
  final ComicQuality quality;

  /// 内容亮度 0.45–1。用一层黑色遮罩实现，不动系统亮度（不用申请权限）。
  /// 取代了原来的「夜间减亮」开关：那个只有开/关两档，太粗。
  final double brightness;

  final ComicBackdrop backdrop;

  /// 自动翻页间隔（秒），0 = 关
  final int autoSeconds;

  /// 沉浸阅读：隐藏状态栏和导航栏
  final bool immersive;

  /// 翻页预取：当前屏**后方**（已看过方向）保留几页
  final int precacheBack;

  /// 翻页预取：当前屏**前方**（即将阅读方向）预取几页
  final int precacheForward;

  /// 章节级预取：快读完一话时，提前拉下一话的前 N 页。0 = 关
  final int volumePrecache;

  /// 屏幕方向：默认竖屏，可切横屏或自动旋转（只影响阅读器）
  final ComicOrientation orientation;

  /// 音量键翻页：音量下 = 下一页，音量上 = 上一页
  final bool volumeKeys;

  /// 遮罩不透明度：亮度越低盖得越黑
  double get dimOpacity => (1 - brightness).clamp(0.0, 0.55);

  ComicSettings copyWith({
    bool? doublePage,
    ComicPageMode? pageMode,
    ComicDirection? direction,
    ComicQuality? quality,
    double? brightness,
    ComicBackdrop? backdrop,
    int? autoSeconds,
    bool? immersive,
    int? precacheBack,
    int? precacheForward,
    int? volumePrecache,
    ComicOrientation? orientation,
    bool? volumeKeys,
  }) => ComicSettings(
    doublePage: doublePage ?? this.doublePage,
    pageMode: pageMode ?? this.pageMode,
    direction: direction ?? this.direction,
    quality: quality ?? this.quality,
    brightness: brightness ?? this.brightness,
    backdrop: backdrop ?? this.backdrop,
    autoSeconds: autoSeconds ?? this.autoSeconds,
    immersive: immersive ?? this.immersive,
    precacheBack: precacheBack ?? this.precacheBack,
    precacheForward: precacheForward ?? this.precacheForward,
    volumePrecache: volumePrecache ?? this.volumePrecache,
    orientation: orientation ?? this.orientation,
    volumeKeys: volumeKeys ?? this.volumeKeys,
  );

  static const _kDouble = 'comic.reader.doublePage';
  static const _kPageMode = 'comic.reader.pageMode';
  static const _kDirection = 'comic.reader.direction';
  static const _kQuality = 'comic.reader.quality';
  static const _kBrightness = 'comic.reader.brightness';
  static const _kBackdrop = 'comic.reader.backdrop';
  static const _kAuto = 'comic.reader.autoSeconds';
  static const _kImmersive = 'comic.reader.immersive';
  static const _kPrecacheBack = 'comic.reader.precacheBack';
  static const _kPrecacheForward = 'comic.reader.precacheForward';
  static const _kVolumePrecache = 'comic.reader.volumePrecache';
  static const _kOrientation = 'comic.reader.orientation';
  static const _kVolumeKeys = 'comic.reader.volumeKeys';

  /// 老版本只有「夜间减亮」开关，迁移成 0.62 的亮度
  static const _kNightLegacy = 'comic.reader.nightDim';

  static Future<ComicSettings> load() async {
    final sp = await SharedPreferences.getInstance();
    const def = ComicSettings();
    final legacyNight = sp.getBool(_kNightLegacy) ?? false;
    return ComicSettings(
      doublePage: sp.getBool(_kDouble) ?? def.doublePage,
      pageMode: ComicPageMode.fromName(sp.getString(_kPageMode)),
      direction: ComicDirection.fromName(sp.getString(_kDirection)),
      quality: ComicQuality.fromName(sp.getString(_kQuality)),
      brightness:
          (sp.getDouble(_kBrightness) ?? (legacyNight ? 0.62 : def.brightness))
              .clamp(0.45, 1.0),
      backdrop: ComicBackdrop.fromName(sp.getString(_kBackdrop)),
      autoSeconds: sp.getInt(_kAuto) ?? def.autoSeconds,
      immersive: sp.getBool(_kImmersive) ?? def.immersive,
      precacheBack:
          (sp.getInt(_kPrecacheBack) ?? def.precacheBack).clamp(0, 4),
      precacheForward:
          (sp.getInt(_kPrecacheForward) ?? def.precacheForward).clamp(1, 10),
      volumePrecache:
          (sp.getInt(_kVolumePrecache) ?? def.volumePrecache).clamp(0, 10),
      orientation: _savedOrientation(sp.getString(_kOrientation)),
      volumeKeys: sp.getBool(_kVolumeKeys) ?? def.volumeKeys,
    );
  }

  /// 没保存过方向偏好时：平板默认「自动旋转」（方便横屏看跨页），手机仍默认竖屏
  static ComicOrientation _savedOrientation(String? saved) {
    if (saved != null &&
        ComicOrientation.values.any((e) => e.name == saved)) {
      return ComicOrientation.fromName(saved);
    }
    return isTabletDevice() ? ComicOrientation.auto : ComicOrientation.portrait;
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kDouble, doublePage);
    await sp.setString(_kPageMode, pageMode.name);
    await sp.setString(_kDirection, direction.name);
    await sp.setString(_kQuality, quality.name);
    await sp.setDouble(_kBrightness, brightness);
    await sp.setString(_kBackdrop, backdrop.name);
    await sp.setInt(_kAuto, autoSeconds);
    await sp.setBool(_kImmersive, immersive);
    await sp.setInt(_kPrecacheBack, precacheBack);
    await sp.setInt(_kPrecacheForward, precacheForward);
    await sp.setInt(_kVolumePrecache, volumePrecache);
    await sp.setString(_kOrientation, orientation.name);
    await sp.setBool(_kVolumeKeys, volumeKeys);
    // 老 key 清掉，免得以后又被读回来
    await sp.remove(_kNightLegacy);
  }
}
