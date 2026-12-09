import 'package:flutter/material.dart';

/// App 外壳主题配色（P11e）。原型 `APP_ACCENTS` 六套配色，只换 accent 一组
/// 语义色，中性色（bg/card/ink/...）保持统一 —— 落到 Flutter 就是同一份
/// AppColors 里替换四个 accent 字段。默认靛蓝沿用原有色值，老用户视觉不变。
@immutable
class AccentPalette {
  const AccentPalette({
    required this.id,
    required this.name,
    required this.main,
    required this.deep,
    required this.wash,
    required this.light,
    required this.deeper,
  });

  final String id;
  final String name;

  /// 主色（原型 --indigo）：深色模式下的 accent
  final Color main;

  /// 深主色（原型 --indigo-d）：浅色模式下的 accent
  final Color deep;

  /// 浅底（原型 --indigo-w）：选中胶囊 / 图标底
  final Color wash;

  /// 浅主色（原型 --a-light）：渐变起点
  final Color light;

  /// 更深主色（原型 --a-deep）：渐变终点
  final Color deeper;
}

const List<AccentPalette> accentPalettes = <AccentPalette>[
  AccentPalette(
    id: 'indigo', name: '靛蓝',
    main: Color(0xFF6366F1), deep: Color(0xFF4F46E5), wash: Color(0xFFEEF0FF),
    light: Color(0xFF8B90F8), deeper: Color(0xFF4338CA),
  ),
  AccentPalette(
    id: 'teal', name: '青绿',
    main: Color(0xFF14B8A6), deep: Color(0xFF0D9488), wash: Color(0xFFDFF7F3),
    light: Color(0xFF5EEAD4), deeper: Color(0xFF115E59),
  ),
  AccentPalette(
    id: 'amber', name: '琥珀',
    main: Color(0xFFF59E0B), deep: Color(0xFFD97706), wash: Color(0xFFFEF3C7),
    light: Color(0xFFFBBF24), deeper: Color(0xFFB45309),
  ),
  AccentPalette(
    id: 'rose', name: '玫红',
    main: Color(0xFFF43F5E), deep: Color(0xFFE11D48), wash: Color(0xFFFFE4E9),
    light: Color(0xFFFB7185), deeper: Color(0xFF9F1239),
  ),
  AccentPalette(
    id: 'violet', name: '紫罗兰',
    main: Color(0xFF8B5CF6), deep: Color(0xFF7C3AED), wash: Color(0xFFEDE9FE),
    light: Color(0xFFA78BFA), deeper: Color(0xFF5B21B6),
  ),
  AccentPalette(
    id: 'slate', name: '石墨',
    main: Color(0xFF64748B), deep: Color(0xFF475569), wash: Color(0xFFE2E8F0),
    light: Color(0xFF94A3B8), deeper: Color(0xFF334155),
  ),
];

AccentPalette accentById(String id) {
  for (final p in accentPalettes) {
    if (p.id == id) return p;
  }
  return accentPalettes.first;
}

/// 语义色 token。所有页面只引用这里的颜色，不写死色值，
/// 这样以后加阅读器主题（羊皮纸/护眼/纯黑）只改这一处。
/// 色值全部来自原型 `:root` 与 `.dark`，不做主观调整。
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.bg,
    required this.card,
    required this.ink,
    required this.sub,
    required this.line,
    required this.outer,
    required this.fill,
    required this.text2,
    required this.muted,
    required this.accent,
    required this.accentLight,
    required this.accentDeep,
    required this.accentWash,
    required this.dark,
  });

  final Color bg;
  final Color card;
  final Color ink;
  final Color sub;
  final Color line;

  /// 卡片外描边（比 line 更淡）
  final Color outer;

  /// 胶囊 / 图标容器的填充底
  final Color fill;

  /// 比 sub 稍深的正文色
  final Color text2;

  /// 最弱的辅助文字
  final Color muted;

  final Color accent;
  final Color accentLight;
  final Color accentDeep;

  /// 主色的浅底（选中胶囊、图标底）
  final Color accentWash;

  final bool dark;

  static const light = AppColors(
    bg: Color(0xFFF6F7FB),
    card: Color(0xFFFFFFFF),
    ink: Color(0xFF1B1F27),
    sub: Color(0xFF6B7280),
    line: Color(0xFFE9EBF0),
    outer: Color(0xFFEDEFF4),
    fill: Color(0xFFF1F3F8),
    text2: Color(0xFF4B5563),
    muted: Color(0xFF9AA1AE),
    accent: Color(0xFF4F46E5),
    accentLight: Color(0xFF8B90F8),
    accentDeep: Color(0xFF4338CA),
    accentWash: Color(0xFFEEF0FF),
    dark: false,
  );

  /// 深色不用纯黑底 + 纯白字，对比过强刺眼。
  static const darkColors = AppColors(
    bg: Color(0xFF1E222A),
    card: Color(0xFF272C35),
    ink: Color(0xFFC3C9D4),
    sub: Color(0xFF939BA9),
    line: Color(0xFF343A45),
    outer: Color(0xFF14181E),
    fill: Color(0xFF2C323C),
    text2: Color(0xFFAFB7C3),
    muted: Color(0xFF7E8795),
    accent: Color(0xFF6366F1),
    accentLight: Color(0xFF8B90F8),
    accentDeep: Color(0xFF4338CA),
    accentWash: Color(0xFF2F3448),
    dark: true,
  );

  /// 主按钮 / 强调块的渐变（原型 `.btn`：135deg light → d 56% → deep）
  LinearGradient get brandGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[accentLight, accent, accentDeep],
        stops: const <double>[0, 0.56, 1],
      );

  @override
  AppColors copyWith({
    Color? bg,
    Color? card,
    Color? ink,
    Color? sub,
    Color? line,
    Color? outer,
    Color? fill,
    Color? text2,
    Color? muted,
    Color? accent,
    Color? accentLight,
    Color? accentDeep,
    Color? accentWash,
    bool? dark,
  }) {
    return AppColors(
      bg: bg ?? this.bg,
      card: card ?? this.card,
      ink: ink ?? this.ink,
      sub: sub ?? this.sub,
      line: line ?? this.line,
      outer: outer ?? this.outer,
      fill: fill ?? this.fill,
      text2: text2 ?? this.text2,
      muted: muted ?? this.muted,
      accent: accent ?? this.accent,
      accentLight: accentLight ?? this.accentLight,
      accentDeep: accentDeep ?? this.accentDeep,
      accentWash: accentWash ?? this.accentWash,
      dark: dark ?? this.dark,
    );
  }

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    return AppColors(
      bg: Color.lerp(bg, other.bg, t)!,
      card: Color.lerp(card, other.card, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      sub: Color.lerp(sub, other.sub, t)!,
      line: Color.lerp(line, other.line, t)!,
      outer: Color.lerp(outer, other.outer, t)!,
      fill: Color.lerp(fill, other.fill, t)!,
      text2: Color.lerp(text2, other.text2, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentLight: Color.lerp(accentLight, other.accentLight, t)!,
      accentDeep: Color.lerp(accentDeep, other.accentDeep, t)!,
      accentWash: Color.lerp(accentWash, other.accentWash, t)!,
      dark: t < 0.5 ? dark : other.dark,
    );
  }
}

extension AppColorsX on BuildContext {
  AppColors get colors => Theme.of(this).extension<AppColors>()!;
}

/// 按亮度 + 配色生成语义色。深色模式的 accent 用更亮的 main（深底上才看得清），
/// 浅色用 deep；深色 wash 是原型统一的低对比 --indigo-w，不用各配色的浅底。
AppColors appColorsFor(Brightness brightness, String accentId) {
  final p = accentById(accentId);
  final base = brightness == Brightness.dark ? AppColors.darkColors : AppColors.light;
  final dark = brightness == Brightness.dark;
  return base.copyWith(
    accent: dark ? p.main : p.deep,
    accentLight: p.light,
    accentDeep: p.deeper,
    accentWash: dark ? const Color(0xFF2F3448) : p.wash,
  );
}

ThemeData buildAppTheme(Brightness brightness, {String accentId = 'indigo'}) {
  final c = appColorsFor(brightness, accentId);
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(seedColor: c.accent, brightness: brightness),
  );
  return base.copyWith(
    scaffoldBackgroundColor: c.bg,
    extensions: <ThemeExtension<dynamic>>[c],
    textTheme: base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: c.ink,
      elevation: 0,
      centerTitle: false,
    ),
    dividerColor: c.line,
  );
}
