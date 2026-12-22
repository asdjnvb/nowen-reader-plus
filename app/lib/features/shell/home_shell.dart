import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/back_exit.dart';
import '../../core/haptics.dart';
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

  /// 首页的筛选种子：从详情页点标签跳过来时带上；「回默认」后清空
  late ComicFilter? _homeFilter = widget.initialFilter;

  /// 首页重建序号：递增即换 key 强制重建 LibraryPage，
  /// 把筛选 / 书库选择 / 目录分类 / 多选 / 滚动位置等临时状态一次性清零。
  int _homeResetNonce = 0;

  /// 上次按返回的时间：两秒内按两次才真正退出，防止「想撤销个小操作」
  /// 一按就把 App 关了
  DateTime _lastBackAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    // 返回键只允许当前激活页签的处理器消费（首页下钻 / 搜索框焦点）
    BackInterceptor.setActiveScope(_index);
  }

  @override
  void dispose() {
    BackInterceptor.setActiveScope(null);
    super.dispose();
  }

  /// 统一切页签：同步返回键作用域，避免后台页签悄悄吞掉返回键
  void _selectTab(int i) {
    if (_index == i) return;
    Haptics.tap();
    BackInterceptor.setActiveScope(i);
    setState(() => _index = i);
  }

  /// 点底栏「首页」：不在首页时正常切过去；已经在首页时再点一次，
  /// 就退出所有页面、清空临时状态，回到干净的默认书架。
  void _onHomeTap() {
    if (_index != 0) {
      _selectTab(0);
      return;
    }
    Haptics.medium();
    _resetToDefaultHome();
  }

  void _resetToDefaultHome() {
    // 1) 清掉路由栈里压在 /library 之上的所有页面（详情 / 阅读器 / 设置子页…）。
    //    go 会把栈替换成只剩 /library，返回键再也回不到那些页面。
    context.go('/library');
    // 2) 换 key 重建首页 + 清空筛选种子，让书库选择 / 目录分类 / 多选 /
    //    滚动位置 / 顶栏收起状态等全部回到初始值。
    BackInterceptor.setActiveScope(0);
    setState(() {
      _homeFilter = null;
      _homeResetNonce++;
      _index = 0;
    });
  }

  void _onBack(bool didPop, Object? result) {
    if (didPop) return;
    // 页签里有临时状态（多选、输入焦点…）先让它们消费这次返回
    if (BackInterceptor.consume()) return;
    // 带着收窄条件从详情 / 搜索结果跳来的书架是 push 在上级页面之上的：
    // 返回应先退回原来的页面（详情 / 搜索…），而不是提示退出 App
    if (context.canPop()) {
      context.pop();
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastBackAt) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('再按一次返回键退出'),
          behavior: SnackBarBehavior.floating,
          width: 180,
          duration: const Duration(seconds: 2),
          backgroundColor: Theme.of(
            context,
          ).snackBarTheme.backgroundColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          elevation: 4,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onBack,
      child: Scaffold(
      body: IndexedStack(
        index: _index,
        children: <Widget>[
          LibraryPage(
            key: ValueKey<int>(_homeResetNonce),
            initialFilter: _homeFilter,
          ),
          const LibrarySearchPage(),
          const StatsPage(),
          // 设置页的「阅读统计」要能切到统计页签：它是第 3 个 tab（index 2），
          // 没有独立路由，只能由 shell 改 index
          SettingsPage(onOpenStats: () => _selectTab(2)),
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
            // 平板横屏下底栏不拉满整条屏宽，居中限宽
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Row(
              children: <Widget>[
                _Tab(
                  icon: Icons.home_outlined,
                  activeIcon: Icons.home_rounded,
                  label: '首页',
                  active: _index == 0,
                  onTap: _onHomeTap,
                  colors: c,
                ),
                _Tab(
                  icon: Icons.search,
                  activeIcon: Icons.search,
                  label: '搜索',
                  active: _index == 1,
                  onTap: () => _selectTab(1),
                  colors: c,
                ),
                _Tab(
                  icon: Icons.bar_chart_outlined,
                  activeIcon: Icons.bar_chart_rounded,
                  label: '统计',
                  active: _index == 2,
                  onTap: () => _selectTab(2),
                  colors: c,
                ),
                _Tab(
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings_rounded,
                  label: '设置',
                  active: _index == 3,
                  onTap: () => _selectTab(3),
                  colors: c,
                ),
              ],
            ),
              ),
            ),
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
            // 选中时图标背后浮出一枚淡紫胶囊，切换带缩放过渡，比纯变色更有反馈
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              width: 38,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active
                    ? c.accent.withValues(alpha: 0.12)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: AnimatedScale(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                scale: active ? 1.0 : 0.92,
                child: Icon(active ? activeIcon : icon, size: 20, color: color),
              ),
            ),
            const SizedBox(height: 2),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 160),
              style: TextStyle(
                fontSize: 10.5,
                color: color,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
              child: Text(label),
            ),
          ],
        ),
      ),
    );
  }
}
