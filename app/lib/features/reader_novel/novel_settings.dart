import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 小说阅读主题（原型 `READER_THEMES`，12 套，按日间 / 护眼 / 夜间分组）。
///
/// 一套主题只有 7 个色：底 / 正文 / 工具条底 / 分隔线 / 次要文字 / 控件 / 卡片。
/// 切主题只换这几个值，正文、底部状态行、呼出菜单一起跟随。
class NovelTheme {
  const NovelTheme({
    required this.name,
    required this.group,
    required this.bg,
    required this.ink,
    required this.bar,
    required this.line,
    required this.sub,
    required this.ctrl,
    required this.card,
  });

  final String name;
  final String group;
  final Color bg;
  final Color ink;
  final Color bar;
  final Color line;
  final Color sub;
  final Color ctrl;
  final Color card;

  bool get isNight => group == '夜间';

  /// 状态栏图标亮暗：夜间主题要浅色图标
  Brightness get statusIconBrightness =>
      isNight ? Brightness.light : Brightness.dark;

  static const List<NovelTheme> all = <NovelTheme>[
    NovelTheme(
      name: '羊皮纸',
      group: '日间',
      bg: Color(0xFFF5EFE0),
      ink: Color(0xFF2B241C),
      bar: Color(0xFFF7F4EC),
      line: Color(0xFFE4DCCB),
      sub: Color(0xFF8A7E6A),
      ctrl: Color(0xFF3E4653),
      card: Color(0xFFFFFDF8),
    ),
    NovelTheme(
      name: '纯白',
      group: '日间',
      bg: Color(0xFFFFFFFF),
      ink: Color(0xFF1F2328),
      bar: Color(0xFFF7F8FA),
      line: Color(0xFFE4E6EC),
      sub: Color(0xFF8A919E),
      ctrl: Color(0xFF3E4653),
      card: Color(0xFFFFFFFF),
    ),
    NovelTheme(
      name: '米白',
      group: '日间',
      bg: Color(0xFFFAF6EE),
      ink: Color(0xFF3A342B),
      bar: Color(0xFFF4F1E9),
      line: Color(0xFFE3DDD0),
      sub: Color(0xFF8C8371),
      ctrl: Color(0xFF4A4740),
      card: Color(0xFFFFFDF8),
    ),
    NovelTheme(
      name: '淡杏',
      group: '日间',
      bg: Color(0xFFFDF1E3),
      ink: Color(0xFF4A3527),
      bar: Color(0xFFFAEEDC),
      line: Color(0xFFEBD9C0),
      sub: Color(0xFF9B7E62),
      ctrl: Color(0xFF4E3B2E),
      card: Color(0xFFFFFAF2),
    ),
    NovelTheme(
      name: '薄荷绿',
      group: '护眼',
      bg: Color(0xFFC7EDCC),
      ink: Color(0xFF203A29),
      bar: Color(0xFFD6F2DA),
      line: Color(0xFFA8CDB0),
      sub: Color(0xFF5C8A68),
      ctrl: Color(0xFF2F5C40),
      card: Color(0xFFE6F8E9),
    ),
    NovelTheme(
      name: '豆沙绿',
      group: '护眼',
      bg: Color(0xFFDCE9D5),
      ink: Color(0xFF2F4230),
      bar: Color(0xFFE7F0E1),
      line: Color(0xFFC3D4B9),
      sub: Color(0xFF728C69),
      ctrl: Color(0xFF3E5940),
      card: Color(0xFFF0F6EB),
    ),
    NovelTheme(
      name: '晴空蓝',
      group: '护眼',
      bg: Color(0xFFE3EDF8),
      ink: Color(0xFF24364A),
      bar: Color(0xFFEDF3FB),
      line: Color(0xFFC6D7EA),
      sub: Color(0xFF6D87A3),
      ctrl: Color(0xFF365272),
      card: Color(0xFFF4F8FE),
    ),
    NovelTheme(
      name: '浅灰',
      group: '护眼',
      bg: Color(0xFFECEEF1),
      ink: Color(0xFF2A2E35),
      bar: Color(0xFFF3F4F7),
      line: Color(0xFFD5D8DF),
      sub: Color(0xFF7B8290),
      ctrl: Color(0xFF3E4450),
      card: Color(0xFFFAFBFC),
    ),
    NovelTheme(
      name: '暮紫',
      group: '护眼',
      bg: Color(0xFFEDE8F5),
      ink: Color(0xFF332B45),
      bar: Color(0xFFF3EFFA),
      line: Color(0xFFD6CBE6),
      sub: Color(0xFF8877A3),
      ctrl: Color(0xFF574A70),
      card: Color(0xFFF8F5FD),
    ),
    NovelTheme(
      name: '深灰',
      group: '夜间',
      bg: Color(0xFF1B1D21),
      ink: Color(0xFFC9CDD4),
      bar: Color(0xFF25282D),
      line: Color(0xFF353A42),
      sub: Color(0xFF8B929E),
      ctrl: Color(0xFFC9CDD4),
      card: Color(0xFF2E3238),
    ),
    NovelTheme(
      name: '夜棕',
      group: '夜间',
      bg: Color(0xFF2A241E),
      ink: Color(0xFFD8C9AE),
      bar: Color(0xFF332C24),
      line: Color(0xFF463C31),
      sub: Color(0xFFA4917A),
      ctrl: Color(0xFFD8C9AE),
      card: Color(0xFF3A3229),
    ),
    NovelTheme(
      name: '纯黑',
      group: '夜间',
      bg: Color(0xFF000000),
      ink: Color(0xFFB9BCC4),
      bar: Color(0xFF111214),
      line: Color(0xFF2A2C30),
      sub: Color(0xFF7E828C),
      ctrl: Color(0xFFB9BCC4),
      card: Color(0xFF1B1D20),
    ),
  ];

  static NovelTheme at(int index) =>
      (index >= 0 && index < all.length) ? all[index] : all.first;
}

/// 正文字体。不打包字体文件，靠系统族名回退。
enum NovelFont {
  system('系统', null),
  serif('宋体', 'serif'),
  sans('黑体', 'sans-serif');

  const NovelFont(this.label, this.family);

  final String label;
  final String? family;

  static NovelFont fromName(String? name) => NovelFont.values.firstWhere(
    (e) => e.name == name,
    orElse: () => NovelFont.system,
  );
}

/// 翻页动效。`none` 直接跳（省电），`cover` 覆盖，`slide` 联动滑动，
/// `flip` 立体翻转，`fade` 淡入。名字是持久化 key，改名会让老用户的设置回默认。
enum NovelPageEffect {
  cover('覆盖'),
  slide('滑动'),
  flip('立体'),
  fade('淡入'),
  none('无');

  const NovelPageEffect(this.label);
  final String label;

  static NovelPageEffect fromName(String? name) => NovelPageEffect.values
      .firstWhere((e) => e.name == name, orElse: () => NovelPageEffect.cover);
}

/// 小说阅读器偏好。只作用于小说阅读器，和漫画阅读设置互不影响（原型 P9d）。
/// 小说阅读器九宫格点击区的单格动作（原型 P9b）。
enum NovelTapAction {
  prevPage('上一页'),
  nextPage('下一页'),
  prevChapter('上一章'),
  nextChapter('下一章'),
  menu('菜单'),
  toc('目录'),
  speak('朗读'),
  bookmark('书签'),
  none('无');

  const NovelTapAction(this.label);

  final String label;

  static NovelTapAction byName(String? name, [NovelTapAction fallback = none]) {
    for (final a in NovelTapAction.values) {
      if (a.name == name) return a;
    }
    return fallback;
  }
}

/// 九宫格默认：左右两列翻页、中列呼出菜单。
const List<NovelTapAction> kDefaultNovelTapGrid = <NovelTapAction>[
  NovelTapAction.prevPage,
  NovelTapAction.menu,
  NovelTapAction.nextPage,
  NovelTapAction.prevPage,
  NovelTapAction.menu,
  NovelTapAction.nextPage,
  NovelTapAction.prevPage,
  NovelTapAction.menu,
  NovelTapAction.nextPage,
];

class NovelSettings {
  const NovelSettings({
    this.theme = 0,
    this.fontSize = 17,
    this.lineHeight = 1.95,
    this.paraSpacing = 1.1,
    this.marginH = 26,
    this.indent = true,
    this.align = TextAlign.left,
    this.font = NovelFont.system,
    this.effect = NovelPageEffect.cover,
    this.volumeKeys = true,
    this.autoSeconds = 0,
    this.showBattery = false,
    this.dayTheme = 0,
    this.nightTheme = 9,
    this.tapGrid = kDefaultNovelTapGrid,
  });

  /// 主题下标，见 [NovelTheme.all]
  final int theme;

  /// 正文字号 px，12~32（对齐网页版可同步范围）
  final double fontSize;

  /// 行距倍数 1.3~2.4
  final double lineHeight;

  /// 段间距，单位 em（相对字号）
  final double paraSpacing;

  /// 左右页边距 dp 14~44
  final double marginH;

  /// 首行缩进 2em
  final bool indent;

  final TextAlign align;
  final NovelFont font;
  final NovelPageEffect effect;

  /// 音量键翻页
  final bool volumeKeys;

  /// 自动翻页间隔（秒），0 = 关
  final int autoSeconds;

  /// 页脚显示电量与时间
  final bool showBattery;

  /// 夜间按钮切回日间时恢复的主题下标（记住用户在日间里挑的那套）
  final int dayTheme;

  /// 夜间按钮切过去用的主题下标（必须落在「夜间」组里）
  final int nightTheme;

  /// 九宫格点击区：9 格从左到右、从上到下，每格一个动作（原型 P9b）。
  final List<NovelTapAction> tapGrid;

  NovelTheme get palette => NovelTheme.at(theme);

  double get paraGap => paraSpacing * fontSize;

  /// 只影响排版的指纹。主题变了不用重排（只是换颜色），
  /// 但 TextPainter 里烘进了颜色，所以实际仍按 [signature] 重排。
  String get layoutSignature => [
    fontSize.toStringAsFixed(1),
    lineHeight.toStringAsFixed(2),
    paraSpacing.toStringAsFixed(2),
    marginH.toStringAsFixed(1),
    indent ? 1 : 0,
    align.index,
    font.index,
  ].join('|');

  /// 排版指纹：变了就要重新分页
  String get signature => [
    theme,
    fontSize.toStringAsFixed(1),
    lineHeight.toStringAsFixed(2),
    paraSpacing.toStringAsFixed(2),
    marginH.toStringAsFixed(1),
    indent ? 1 : 0,
    align.index,
    font.index,
  ].join('|');

  NovelSettings copyWith({
    int? theme,
    double? fontSize,
    double? lineHeight,
    double? paraSpacing,
    double? marginH,
    bool? indent,
    TextAlign? align,
    NovelFont? font,
    NovelPageEffect? effect,
    bool? volumeKeys,
    int? autoSeconds,
    bool? showBattery,
    int? dayTheme,
    int? nightTheme,
    List<NovelTapAction>? tapGrid,
  }) => NovelSettings(
    theme: theme ?? this.theme,
    fontSize: fontSize ?? this.fontSize,
    lineHeight: lineHeight ?? this.lineHeight,
    paraSpacing: paraSpacing ?? this.paraSpacing,
    marginH: marginH ?? this.marginH,
    indent: indent ?? this.indent,
    align: align ?? this.align,
    font: font ?? this.font,
    effect: effect ?? this.effect,
    volumeKeys: volumeKeys ?? this.volumeKeys,
    autoSeconds: autoSeconds ?? this.autoSeconds,
    showBattery: showBattery ?? this.showBattery,
    dayTheme: dayTheme ?? this.dayTheme,
    nightTheme: nightTheme ?? this.nightTheme,
    tapGrid: tapGrid ?? this.tapGrid,
  );

  /// 下一次点「夜间」会切到的主题下标。
  ///
  /// 当前是夜间 → 回 [_dayTheme]（若它自己也是夜间，退回第一套日间）；
  /// 当前是日间 → 直接用 [_nightTheme]。
  int toggledTheme() {
    if (palette.isNight) {
      final day = NovelTheme.at(dayTheme);
      return day.isNight ? 0 : dayTheme.clamp(0, NovelTheme.all.length - 1);
    }
    final night = NovelTheme.at(nightTheme);
    if (night.isNight) return nightTheme.clamp(0, NovelTheme.all.length - 1);
    for (var i = 0; i < NovelTheme.all.length; i++) {
      if (NovelTheme.all[i].isNight) return i;
    }
    return theme;
  }

  /// 点一次「夜间」后的设置：切主题 + 记住本次落在哪一边，
  /// 下次点回来才能回到用户自己挑的那套。
  NovelSettings toggleNight() {
    final next = toggledTheme();
    if (palette.isNight) {
      return copyWith(theme: next, dayTheme: next);
    }
    return copyWith(theme: next, nightTheme: next);
  }

  static const _kTheme = 'novel.reader.theme';
  static const _kFontSize = 'novel.reader.fontSize';
  static const _kLineHeight = 'novel.reader.lineHeight';
  static const _kParaSpacing = 'novel.reader.paraSpacing';
  static const _kMarginH = 'novel.reader.marginH';
  static const _kIndent = 'novel.reader.indent';
  static const _kAlign = 'novel.reader.align';
  static const _kFont = 'novel.reader.font';
  static const _kEffect = 'novel.reader.effect';
  static const _kVolumeKeys = 'novel.reader.volumeKeys';
  static const _kAutoSeconds = 'novel.reader.autoSeconds';
  static const _kShowBattery = 'novel.reader.showBattery';
  static const _kDayTheme = 'novel.reader.dayTheme';
  static const _kNighTheme = 'novel.reader.nightTheme';
  static const _kTapGrid = 'novel.reader.tapGrid';

  static List<NovelTapAction> _parseTapGrid(String? raw) {
    if (raw == null || raw.isEmpty) return kDefaultNovelTapGrid;
    final parts = raw.split(',');
    if (parts.length != 9) return kDefaultNovelTapGrid;
    return <NovelTapAction>[
      for (final p in parts) NovelTapAction.byName(p.trim()),
    ];
  }

  static Future<NovelSettings> load() async {
    final sp = await SharedPreferences.getInstance();
    const def = NovelSettings();
    return NovelSettings(
      theme: sp.getInt(_kTheme) ?? def.theme,
      fontSize: sp.getDouble(_kFontSize) ?? def.fontSize,
      lineHeight: sp.getDouble(_kLineHeight) ?? def.lineHeight,
      paraSpacing: sp.getDouble(_kParaSpacing) ?? def.paraSpacing,
      marginH: sp.getDouble(_kMarginH) ?? def.marginH,
      indent: sp.getBool(_kIndent) ?? def.indent,
      align:
          TextAlign.values[(sp.getInt(_kAlign) ?? def.align.index).clamp(
            0,
            TextAlign.values.length - 1,
          )],
      font: NovelFont.fromName(sp.getString(_kFont)),
      effect: NovelPageEffect.fromName(sp.getString(_kEffect)),
      volumeKeys: sp.getBool(_kVolumeKeys) ?? def.volumeKeys,
      autoSeconds: sp.getInt(_kAutoSeconds) ?? def.autoSeconds,
      showBattery: sp.getBool(_kShowBattery) ?? def.showBattery,
      dayTheme: sp.getInt(_kDayTheme) ?? def.dayTheme,
      nightTheme: sp.getInt(_kNighTheme) ?? def.nightTheme,
      tapGrid: _parseTapGrid(sp.getString(_kTapGrid)),
    );
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_kTheme, theme);
    await sp.setDouble(_kFontSize, fontSize);
    await sp.setDouble(_kLineHeight, lineHeight);
    await sp.setDouble(_kParaSpacing, paraSpacing);
    await sp.setDouble(_kMarginH, marginH);
    await sp.setBool(_kIndent, indent);
    await sp.setInt(_kAlign, align.index);
    await sp.setString(_kFont, font.name);
    await sp.setString(_kEffect, effect.name);
    await sp.setBool(_kVolumeKeys, volumeKeys);
    await sp.setInt(_kAutoSeconds, autoSeconds);
    await sp.setBool(_kShowBattery, showBattery);
    await sp.setInt(_kDayTheme, dayTheme);
    await sp.setInt(_kNighTheme, nightTheme);
    await sp.setString(
      _kTapGrid,
      tapGrid.map((a) => a.name).join(','),
    );
  }
}
