import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/theme.dart';
import '../library/library_page.dart';
import '../library/library_search_page.dart';
import '../settings/settings_page.dart';
import '../stats/stats_page.dart';

/// P2 的底部四页壳：首页（书架）/ 搜索 / 统计 / 设置。
///
/// 用 IndexedStack 而不是 go_router 的 StatefulShellRoute：
/// 四个页签各自持有滚动位置和筛选条件，切回来不该重新加载。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.initialFilter, this.initialIndex = 0});

  /// 从详情页点标签/分类跳过来时带上的收窄条件
  final ComicFilter? initialFilter;
  final int initialIndex;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int _index = widget.initialIndex;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: <Widget>[
          LibraryPage(initialFilter: widget.initialFilter),
          const LibrarySearchPage(),
          const StatsPage(),
          // 设置页的「阅读统计」要能切到统计页签：它是第 3 个 tab（index 2），
          // 没有独立路由，只能由 shell 改 index
          SettingsPage(onOpenStats: () => setState(() => _index = 2)),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: c.bg,
          border: Border(top: BorderSide(color: c.line, width: 0.6)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 52,
            child: Row(
              children: <Widget>[
                _Tab(
                  icon: Icons.home_outlined,
                  activeIcon: Icons.home_rounded,
                  label: '首页',
                  active: _index == 0,
                  onTap: () => setState(() => _index = 0),
                  colors: c,
                ),
                _Tab(
                  icon: Icons.search,
                  activeIcon: Icons.search,
                  label: '搜索',
                  active: _index == 1,
                  onTap: () => setState(() => _index = 1),
                  colors: c,
                ),
                _Tab(
                  icon: Icons.bar_chart_outlined,
                  activeIcon: Icons.bar_chart_rounded,
                  label: '统计',
                  active: _index == 2,
                  onTap: () => setState(() => _index = 2),
                  colors: c,
                ),
                _Tab(
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings_rounded,
                  label: '设置',
                  active: _index == 3,
                  onTap: () => setState(() => _index = 3),
                  colors: c,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    required this.onTap,
    required this.colors,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final color = active ? c.accent : c.sub;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(active ? activeIcon : icon, size: 21, color: color),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                color: color,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
