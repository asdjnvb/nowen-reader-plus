import 'package:flutter/material.dart';

/// 设计 token。
///
/// 品牌色是紫色 #6366F1 家族：浅色用 #4F46E5，深色用 #6366F1。
/// 卡片靠「浅底 + 柔阴影 + 细描边」分层；按钮是圆角矩形（不是药丸）；
/// 强调色允许出现在选中态、主按钮和品牌标记上。

/// 圆角刻度
class AppRadii {
  const AppRadii._();

  static const double xs = 6;
  static const double sm = 8;
  static const double md = 10;
  static const double lg = 12;
  static const double xl = 16;
  static const double pill = 999;
}

/// 间距刻度
class AppSpace {
  const AppSpace._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

/// 六套配色。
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
    required this.washDark,
  });

  final String id;
  final String name;

  /// 深色模式下的 accent
  final Color main;

  /// 浅色模式下的 accent
  final Color deep;

  /// 浅色模式下的低对比底（选中胶囊、图标底）
  final Color wash;

  /// 更亮的主色：渐变起点 / hover
  final Color light;

  /// 更深的主色：渐变终点 / pressed
  final Color deeper;

  /// 深色模式下的低对比底
  final Color washDark;
}

const List<AccentPalette> accentPalettes = <AccentPalette>[
  AccentPalette(
    id: 'indigo',
    name: '薰衣草',
    main: Color(0xFF6366F1),
    deep: Color(0xFF4F46E5),
    wash: Color(0xFFEEF0FF),
    light: Color(0xFF8B90F8),
    deeper: Color(0xFF4338CA),
    washDark: Color(0xFF232842),
  ),
  AccentPalette(
    id: 'teal',
    name: '青碧',
    main: Color(0xFF3BA99C),
    deep: Color(0xFF2C8F84),
    wash: Color(0xFFE6F5F2),
    light: Color(0xFF6ECFC3),
    deeper: Color(0xFF1F6F67),
    washDark: Color(0xFF142825),
  ),
  AccentPalette(
    id: 'amber',
    name: '琥珀',
    main: Color(0xFFD9A13B),
    deep: Color(0xFFB8862C),
    wash: Color(0xFFFBF2DF),
    light: Color(0xFFE8BD6B),
    deeper: Color(0xFF8A6420),
    washDark: Color(0xFF2A2114),
  ),
  AccentPalette(
    id: 'rose',
    name: '胭脂',
    main: Color(0xFFD9536F),
    deep: Color(0xFFBF3F5C),
    wash: Color(0xFFFBEAEF),
    light: Color(0xFFE88BA0),
    deeper: Color(0xFF8F2C44),
    washDark: Color(0xFF2B1620),
  ),
  AccentPalette(
    id: 'violet',
    name: '紫罗兰',
    main: Color(0xFF8A63D2),
    deep: Color(0xFF7350B8),
    wash: Color(0xFFF0EAFB),
    light: Color(0xFFAB8CE0),
    deeper: Color(0xFF553A8C),
    washDark: Color(0xFF221A33),
  ),
  AccentPalette(
    id: 'slate',
    name: '石墨',
    main: Color(0xFF64748B),
    deep: Color(0xFF475569),
    wash: Color(0xFFE9EDF3),
    light: Color(0xFF94A3B8),
    deeper: Color(0xFF334155),
    washDark: Color(0xFF232A33),
  ),
];

AccentPalette accentById(String id) {
  for (final p in accentPalettes) {
    if (p.id == id) return p;
  }
  return accentPalettes.first;
}

/// 语义色 token。所有页面只引用这里的颜色，不写死色值。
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

  /// 页面底
  final Color bg;

  /// 卡片底
  final Color card;

  /// 标题与强调正文
  final Color ink;

  /// 次要文字
  final Color sub;

  /// 1px 描边 / 分隔线
  final Color line;

  /// 比 line 更淡的外描边
  final Color outer;

  /// 输入框底 / hover 底
  final Color fill;

  /// 比 sub 更实的正文
  final Color text2;

  /// 最弱的辅助文字
  final Color muted;

  final Color accent;
  final Color accentLight;
  final Color accentDeep;

  /// 主色的低对比底（选中胶囊、图标底）
  final Color accentWash;

  final bool dark;

  /// 卡片柔阴影
  List<BoxShadow> get cardShadow => <BoxShadow>[
    BoxShadow(
      color: const Color(0xFF111827).withValues(alpha: dark ? 0.45 : 0.06),
      offset: const Offset(0, 2),
      blurRadius: 10,
    ),
  ];

  /// 浮层阴影
  List<BoxShadow> get overlayShadow => <BoxShadow>[
    BoxShadow(
      color: const Color(0xFF111827).withValues(alpha: dark ? 0.6 : 0.12),
      offset: const Offset(0, 8),
      blurRadius: 18,
    ),
  ];

  static const light = AppColors(
    bg: Color(0xFFF6F7FB),
    card: Color(0xFFFFFFFF),
    ink: Color(0xFF111827),
    sub: Color(0xFF6B7280),
    line: Color(0xFFE8EAF0),
    outer: Color(0xFFF1F3F8),
    fill: Color(0xFFF2F4F9),
    text2: Color(0xFF374151),
    muted: Color(0xFF9AA1AE),
    accent: Color(0xFF4F46E5),
    accentLight: Color(0xFF8B90F8),
    accentDeep: Color(0xFF4338CA),
    accentWash: Color(0xFFEEF0FF),
    dark: false,
  );

  static const darkColors = AppColors(
    bg: Color(0xFF14161C),
    card: Color(0xFF1E222A),
    ink: Color(0xFFF3F4F6),
    sub: Color(0xFF9CA3AF),
    line: Color(0xFF2F3448),
    outer: Color(0xFF262B33),
    fill: Color(0xFF272C35),
    text2: Color(0xFFD1D5DB),
    muted: Color(0xFF6B7280),
    accent: Color(0xFF6366F1),
    accentLight: Color(0xFF8B90F8),
    accentDeep: Color(0xFF4338CA),
    accentWash: Color(0xFF232842),
    dark: true,
  );

  /// 主按钮 / 品牌块的三段渐变
  LinearGradient get brandGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[accentLight, accent, accentDeep],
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

/// 按亮度 + 配色生成语义色。
AppColors appColorsFor(Brightness brightness, String accentId) {
  final p = accentById(accentId);
  final dark = brightness == Brightness.dark;
  final base = dark ? AppColors.darkColors : AppColors.light;
  return base.copyWith(
    accent: dark ? p.main : p.deep,
    accentLight: p.light,
    accentDeep: p.deeper,
    accentWash: dark ? p.washDark : p.wash,
  );
}

TextTheme _textTheme(Color ink, Color sub, Color muted) {
  return TextTheme(
    displaySmall: TextStyle(
      fontSize: 34,
      fontWeight: FontWeight.w600,
      letterSpacing: -1.1,
      height: 1.15,
      color: ink,
    ),
    headlineMedium: TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.6,
      height: 1.2,
      color: ink,
    ),
    headlineSmall: TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.4,
      height: 1.25,
      color: ink,
    ),
    titleLarge: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
      height: 1.3,
      color: ink,
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      letterSpacing: -0.1,
      height: 1.4,
      color: ink,
    ),
    titleSmall: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      height: 1.4,
      color: ink,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w400,
      letterSpacing: -0.05,
      height: 1.5,
      color: ink,
    ),
    bodyMedium: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 1.5,
      color: sub,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      height: 1.4,
      color: muted,
    ),
    labelLarge: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      height: 1.2,
      color: ink,
    ),
    labelMedium: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 1.3,
      color: sub,
    ),
    labelSmall: TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.4,
      height: 1.3,
      color: muted,
    ),
  );
}

ThemeData buildAppTheme(Brightness brightness, {String accentId = 'indigo'}) {
  final c = appColorsFor(brightness, accentId);
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.accent,
      brightness: brightness,
    ).copyWith(
      primary: c.accent,
      surface: c.bg,
      onSurface: c.ink,
      outline: c.line,
      outlineVariant: c.outer,
    ),
  );

  RoundedRectangleBorder cardShape(double r) => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(r),
    side: BorderSide(color: c.line),
  );

  return base.copyWith(
    scaffoldBackgroundColor: c.bg,
    canvasColor: c.bg,
    extensions: <ThemeExtension<dynamic>>[c],
    textTheme: _textTheme(c.ink, c.sub, c.muted),
    dividerColor: c.line,
    dividerTheme: DividerThemeData(color: c.line, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: c.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: c.ink,
      ),
    ),
    cardTheme: CardThemeData(
      color: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: cardShape(AppRadii.lg),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: cardShape(AppRadii.xl),
      titleTextStyle: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: c.ink,
      ),
      contentTextStyle: TextStyle(fontSize: 14, height: 1.5, color: c.sub),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalBarrierColor: Colors.black.withValues(alpha: 0.55),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadii.xl),
        ),
        side: BorderSide(color: c.line),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: cardShape(AppRadii.lg),
      textStyle: TextStyle(fontSize: 14, color: c.ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: c.accent.withValues(alpha: 0.4),
        disabledForegroundColor: Colors.white.withValues(alpha: 0.7),
        elevation: 0,
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        backgroundColor: c.card,
        side: BorderSide(color: c.line),
        elevation: 0,
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.accent,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: c.text2),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.card,
      hintStyle: TextStyle(fontSize: 14, color: c.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: c.line),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: c.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: c.accent, width: 1.5),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.card,
      selectedColor: c.accentWash,
      side: BorderSide(color: c.line),
      labelStyle: TextStyle(fontSize: 12.5, color: c.text2),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF1F232C),
      contentTextStyle: const TextStyle(fontSize: 13.5, color: Color(0xFFF3F4F6)),
      actionTextColor: c.accentLight,
      elevation: 0,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: c.card,
      selectedItemColor: c.accent,
      unselectedItemColor: c.muted,
      elevation: 0,
      type: BottomNavigationBarType.fixed,
      selectedLabelStyle: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelStyle: const TextStyle(fontSize: 11),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 64,
      indicatorColor: c.accentWash,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final on = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 11,
          fontWeight: on ? FontWeight.w600 : FontWeight.w500,
          color: on ? c.accent : c.muted,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final on = states.contains(WidgetState.selected);
        return IconThemeData(size: 22, color: on ? c.accent : c.muted);
      }),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: c.ink,
      unselectedLabelColor: c.muted,
      indicatorColor: c.accent,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: c.line,
      labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      unselectedLabelStyle: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.line,
      circularTrackColor: Colors.transparent,
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: c.accent,
      inactiveTrackColor: c.line,
      thumbColor: c.accent,
      overlayColor: c.accent.withValues(alpha: 0.12),
      trackHeight: 3,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : c.muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.accent : c.line,
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.accent : Colors.transparent,
      ),
      checkColor: WidgetStateProperty.all(Colors.white),
      side: BorderSide(color: c.line, width: 1.5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.accent : c.line,
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c.sub,
      textColor: c.ink,
      titleTextStyle: TextStyle(
        fontSize: 14.5,
        fontWeight: FontWeight.w500,
        color: c.ink,
      ),
      subtitleTextStyle: TextStyle(fontSize: 12.5, color: c.sub),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xFF1F232C),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      textStyle: const TextStyle(fontSize: 12, color: Color(0xFFF3F4F6)),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(c.line),
      radius: const Radius.circular(AppRadii.pill),
      thickness: WidgetStateProperty.all(4),
    ),
  );
}
