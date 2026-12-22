import 'package:flutter/material.dart';

import '../../core/app_config.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';

/// P11e 外观与主题：只管 App 外壳（首页 / 搜索 / 统计 / 设置）。
/// 小说阅读器的 12 套正文字题在 P9d 单独设置，两套配色互不干扰。
/// 模式（跟随系统 / 浅色 / 深色）× 6 套 accent，切换即时生效并落本机。
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key});

  static void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
      );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final config = SessionScope.of(context).config;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final mode = config.themeMode.value;
    final accentId = config.accent.value;
    final palette = accentById(accentId);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Text(
          '外观与主题',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await config.saveThemeMode(ThemeMode.system);
              await config.saveAccent('indigo');
              if (context.mounted) {
                _toast(context, '已重置为跟随系统 · ${accentById('indigo').name}');
              }
            },
            child: Text('重置', style: TextStyle(fontSize: 13, color: c.sub)),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 30),
        children: <Widget>[
          _intro(c),
          _sectionTitle('实时预览', c, trailing: _tokenStateLabel(mode, dark)),
          _preview(c, palette),
          const SizedBox(height: 18),

          _sectionTitle('外观模式', c),
          _modeSeg(config, mode, c),
          const SizedBox(height: 8),
          Text(
            '跟随系统 = 系统切深色时 App 自动切到下面的深色 token，无需重启页面。',
            style: TextStyle(fontSize: 11.5, height: 1.6, color: c.muted),
          ),
          const SizedBox(height: 18),

          const _SectionTitle('主题配色 · 6 套'),
          _accentGrid(config, accentId, c),
          const SizedBox(height: 8),
          Text(
            '配色只换 accent 一组变量（主色 / 深主色 / 浅底 / 渐变两端），中性色保持统一；'
            '小说阅读器正文配色不受影响。',
            style: TextStyle(fontSize: 11.5, height: 1.6, color: c.muted),
          ),
          const SizedBox(height: 18),

          _sectionTitle('当前语义 token', c),
          _tokenRows(c),
          const SizedBox(height: 18),

          _sectionTitle('范围说明', c),
          _scope(c),
        ],
      ),
    );
  }

  String _tokenStateLabel(ThemeMode mode, bool dark) {
    final base = dark ? '当前：深色 token' : '当前：浅色 token';
    return mode == ThemeMode.system ? '$base（跟随系统）' : base;
  }

  Widget _sectionTitle(String title, AppColors c, {String? trailing}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: <Widget>[
            Text(
              title,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            const Spacer(),
            if (trailing != null)
              Text(trailing, style: TextStyle(fontSize: 11, color: c.sub)),
          ],
        ),
      );

  Widget _intro(AppColors c) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: c.accentWash,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.grid_view_rounded, size: 17, color: c.accentDeep),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 12, height: 1.65, color: c.text2),
              children: <InlineSpan>[
                const TextSpan(text: '这里管 '),
                const TextSpan(
                  text: 'App 外壳',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const TextSpan(text: '（首页 / 搜索 / 统计 / 设置）；'),
                const TextSpan(
                  text: '小说阅读器的 12 套主题在 P9d 单独设置',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const TextSpan(
                  text: '，两套互不干扰。「跟随系统」会随 Android 深浅色自动切换；深色采用低对比柔和灰阶，不用纯黑底 / 纯白字。',
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  /// 实时预览：模拟书架首页的顶栏 + 书库胶囊 + 一张书卡，颜色全部取当前语义 token。
  Widget _preview(AppColors c, AccentPalette palette) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: c.bg,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '首页',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            const Spacer(),
            Text('26,458 本', style: TextStyle(fontSize: 10.5, color: c.muted)),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 26,
          child: ListView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            children: <Widget>[
              for (final (i, label) in ['全部', '主库', '漫画', '在线小说'].indexed)
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: i == 0 ? c.accent : c.fill,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 10,
                      color: i == 0 ? Colors.white : c.text2,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 30,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[c.accentLight, c.accentDeep],
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '雨夜行记',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '林默 · 集英社 · 180 页',
                      style: TextStyle(fontSize: 10, color: c.sub),
                    ),
                    const SizedBox(height: 9),
                    Container(
                      height: 5,
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: 42,
                          decoration: BoxDecoration(
                            color: c.accent,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _modeSeg(AppConfig config, ThemeMode current, AppColors c) =>
      Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: <Widget>[
            for (final m in <ThemeMode>[
              ThemeMode.system,
              ThemeMode.light,
              ThemeMode.dark,
            ])
              Expanded(
                child: GestureDetector(
                  onTap: () => config.saveThemeMode(m),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: m == current ? c.card : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: m == current ? c.line : Colors.transparent,
                      ),
                    ),
                    child: Text(
                      switch (m) {
                        ThemeMode.system => '跟随系统',
                        ThemeMode.light => '浅色',
                        ThemeMode.dark => '深色',
                      },
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: m == current ? c.ink : c.text2,
                        fontWeight: m == current
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  Widget _accentGrid(AppConfig config, String current, AppColors c) =>
      GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        // 3 列起，宽屏（平板横屏）自动多列
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 150,
          mainAxisSpacing: 9,
          crossAxisSpacing: 9,
          childAspectRatio: 1.62,
        ),
        children: <Widget>[
          for (final p in accentPalettes)
            GestureDetector(
              onTap: () => config.saveAccent(p.id),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: p.id == current ? c.accent : c.line,
                    width: p.id == current ? 2 : 1,
                  ),
                ),
                child: Column(
                  children: <Widget>[
                    Container(
                      height: 28,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[p.main, p.deep],
                        ),
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        'Aa',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      p.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: p.id == current ? c.accentDeep : c.text2,
                        fontWeight: p.id == current
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );

  Widget _tokenRows(AppColors c) {
    final rows = <(String, String, Color)>[
      ('--bg', '页面背景', c.bg),
      ('--card', '卡片表面', c.card),
      ('--ink', '主文字', c.ink),
      ('--sub', '次要文字', c.sub),
      ('--line', '描边', c.line),
      ('--fill', '填充层', c.fill),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 4),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: row.$3,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.line),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Text(
                    row.$2,
                    style: TextStyle(fontSize: 11.5, color: c.text2),
                  ),
                  const Spacer(),
                  Text(
                    '${row.$1} · ${_hex(row.$3)}',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.muted,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _hex(Color color) =>
      '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  Widget _scope(AppColors c) => Container(
    padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Text(
      '• 主题与配色只存本机，不上传服务器。\n'
      '• 阅读器正文 / 顶栏 / 底栏由小说阅读器自己的 12 套主题驱动，不受本页影响。\n'
      '• 夜间阅读时若切回首页仍偏亮，可把模式固定为「深色」。',
      style: TextStyle(fontSize: 11.5, height: 1.75, color: c.text2),
    ),
  );
}

/// 带右侧说明的分段标题（避免 build 里访问 late 的 c）。
class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
          color: c.ink,
        ),
      ),
    );
  }
}
