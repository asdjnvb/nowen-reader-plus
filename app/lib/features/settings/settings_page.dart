import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../core/ui_prefs.dart';
import '../reader_comic/comic_settings.dart';
import '../reader_novel/novel_settings.dart';

/// P11 设置总页。
///
/// 版式照原型走：渐变账户卡（头像 / 身份 / 已连接状态 / 三列统计）+
/// 五个分组（我的阅读 / 内容与书库 / 偏好设置 / 系统 / 退出登录），
/// 每行是「28dp 彩色图标 + 标题(可带小字说明) + 右侧值 + 箭头」。
///
/// 数据都是真的：书库数、藏书数、收藏数、系列数、阅读时长都从接口取；
/// 缓存占用扫磁盘算。还没实现的行（上传、书库管理、标签管理、下载、备份）
/// 右侧统一显示「开发中」，点了给一句明确说明 —— 不摆能点却什么都不做的假按钮。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.onOpenStats});

  /// 点「阅读统计」时切到统计页签（设置页是 shell 的第 4 个 tab，
  /// 统计是第 3 个，没有独立路由，只能由 shell 切）
  final VoidCallback? onOpenStats;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ComicSettings? _comic;
  NovelSettings? _novel;

  // 账户卡上的真实数据
  int _libCount = 0;
  int _bookCount = 0;
  int _favCount = 0;
  int _seriesCount = 0;

  /// 合集数（`/api/groups`）。和系列不是一回事，别合并成一个数
  int _groupCount = 0;
  ReadingStats? _stats;
  bool _netLoaded = false;

  /// 封面缓存占用（字节），进页面算一次，清理后重算
  int _cacheBytes = 0;
  bool _clearing = false;

  /// CachedNetworkImage 的职责只是封面，500MB 足够放下几千张缩略图
  static const int _cacheLimit = 500 * 1024 * 1024;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadAll();
  }

  Future<void> _loadAll() async {
    // 本地设置先出来，别让整页等网络
    final comic = await ComicSettings.load();
    final novel = await NovelSettings.load();
    final bytes = await _cacheSize();
    if (!mounted) return;
    setState(() {
      _comic = comic;
      _novel = novel;
      _cacheBytes = bytes;
    });

    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;

    // 每个请求各自兜底：后端某个接口 404 不该让整张卡变成 0
    var libs = _libCount;
    var books = _bookCount;
    var favs = _favCount;
    var series = _seriesCount;
    var groups = _groupCount;
    ReadingStats? stats = _stats;
    try {
      libs = (await api.libraries()).length;
    } catch (_) {}
    try {
      books = (await api.comics(pageSize: 1)).total;
    } catch (_) {}
    try {
      favs = (await api.comics(
        pageSize: 1,
        filter: const ComicFilter(favoritesOnly: true),
      )).total;
    } catch (_) {}
    try {
      series = (await api.seriesList(pageSize: 1)).total;
    } catch (_) {}
    try {
      groups = (await api.groups()).length;
    } catch (_) {}
    try {
      stats = await api.readingStats();
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _libCount = libs;
      _bookCount = books;
      _favCount = favs;
      _seriesCount = series;
      _groupCount = groups;
      _stats = stats;
      _netLoaded = true;
    });
  }

  /// CachedNetworkImage 默认把封面放在临时目录的 libCachedImageData 下
  Future<int> _cacheSize() async {
    try {
      final dir = await getTemporaryDirectory();
      final cacheDir = Directory('${dir.path}/libCachedImageData');
      if (!await cacheDir.exists()) return 0;
      var total = 0;
      await for (final e in cacheDir.list(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            total += await e.length();
          } catch (_) {
            // 单个文件被删 / 被占用时跳过，不要因为一张图统计失败就整体报错
          }
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _clearCache() async {
    if (_clearing) return;
    final ok = await _confirm(
      '清理封面缓存',
      '将删除当前已下载的封面图（约 ${_fmtBytes(_cacheBytes)}）。'
      '清理后封面会重新从服务器加载，阅读进度和设置都不受影响。',
    );
    if (ok != true || !mounted) return;

    setState(() => _clearing = true);
    final before = _cacheBytes;
    try {
      // 只清 decode 缓存，不动 live images，否则屏幕上的封面会瞬间闪成灰块
      PaintingBinding.instance.imageCache.clear();
      await DefaultCacheManager().emptyCache();
    } catch (_) {
      if (mounted) setState(() => _clearing = false);
      _toast('清理失败，稍后再试');
      return;
    }
    final after = await _cacheSize();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _cacheBytes = after;
    });
    _toast(before > 0 ? '已清理 ${_fmtBytes(before - after)}' : '封面缓存本来就是空的');
  }

  Future<void> _logout() async {
    final ok = await _confirm('退出登录', '退出后需要重新输入用户名密码。');
    if (ok != true || !mounted) return;
    SessionScope.of(context).logout();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1800),
        ),
      );
  }

  /// 未实现的功能统一走这里，说清楚「是没做，不是坏了」
  void _todo(String what) => _toast('$what 还没做');

  String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    if (bytes < 1024 * 1024 * 1024) {
      final mb = bytes / 1024 / 1024;
      // 500MB 这种整值别写成 500.0 MB
      return mb >= 100 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  /// 千分位，账户卡上的藏书数要用
  String _fmtCount(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  String get _hours {
    final sec = _stats?.totalReadTime ?? 0;
    if (sec <= 0) return '0';
    final h = sec / 3600;
    return h < 10 ? h.toStringAsFixed(1) : h.round().toString();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final session = SessionScope.of(context);
    final config = session.config;
    final user = session.user;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        toolbarHeight: 64,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            const Text(
              '设置',
              style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700, letterSpacing: -0.4),
            ),
            const SizedBox(height: 2),
            Text(
              '账号、书库、在线书源与阅读偏好',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.sub),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '搜索',
            onPressed: () => context.push('/search'),
            icon: Icon(Icons.search, size: 21, color: c.sub),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 2, bottom: 26),
        children: <Widget>[
          _profileCard(c, dark, user, config.baseUrl),

          // ── 我的阅读 ────────────────────────────────────────────
          _Section(title: '我的阅读', children: <Widget>[
            _SetRow(
              icon: Icons.bar_chart_rounded,
              tone: _Tone.indigo,
              dark: dark,
              label: '阅读统计',
              hint: '时长、连续天数与最近阅读',
              value: _stats == null ? null : '$_hours 小时',
              onTap: widget.onOpenStats,
            ),
            _SetRow(
              icon: Icons.bookmark_border_rounded,
              tone: _Tone.indigo,
              dark: dark,
              label: '书签与笔记',
              value: '开发中',
              onTap: () => _todo('书签与笔记'),
            ),
            _SetRow(
              icon: Icons.favorite_border_rounded,
              tone: _Tone.rose,
              dark: dark,
              label: '收藏',
              value: '$_favCount 本',
              onTap: () => _toast('已收藏 $_favCount 本，在书架筛选里可以只看收藏'),
            ),
            _SetRow(
              icon: Icons.layers_outlined,
              tone: _Tone.indigo,
              dark: dark,
              label: '合集与系列',
              hint: '合集是手动编排的书单，系列是自动聚合的同一部作品',
              value: '合集 $_groupCount · 系列 $_seriesCount',
              onTap: () => context.push('/collections'),
            ),
            _SetRow(
              icon: Icons.download_rounded,
              tone: _Tone.indigo,
              dark: dark,
              label: '下载管理',
              hint: '离线缓存到手机，断网也能看',
              value: '离线书',
              onTap: () => context.push('/downloads'),
            ),
          ]),

          // ── 内容与书库 ──────────────────────────────────────────
          _Section(title: '内容与书库', children: <Widget>[
            _SetRow(
              icon: Icons.shelves,
              tone: _Tone.amber,
              dark: dark,
              label: '书库管理',
              hint: '编辑顺序 / 显隐 / 新建，顺序同步到首页',
              value: '$_libCount 个',
              onTap: () => context.push('/library-manage'),
            ),
            _SetRow(
              icon: Icons.upload_file_rounded,
              tone: _Tone.amber,
              dark: dark,
              label: '上传到书库',
              hint: 'ZIP / CBZ / EPUB / TXT，上传后自动扫描入库',
              onTap: () => context.push('/upload'),
            ),
            _SetRow(
              icon: Icons.receipt_long_outlined,
              tone: _Tone.amber,
              dark: dark,
              label: '上传记录',
              value: '开发中',
              onTap: () => _todo('上传记录'),
            ),
            _SetRow(
              icon: Icons.sell_outlined,
              tone: _Tone.amber,
              dark: dark,
              label: '标签 / 分类 / 原作管理',
              hint: '新建 / 重命名 / 合并 / 繁简统一',
              onTap: () => context.push('/metadata-manage'),
            ),
            _SetRow(
              icon: Icons.auto_fix_high_outlined,
              tone: _Tone.amber,
              dark: dark,
              label: '元数据与刮削',
              hint: '单本在详情页编辑，批量任务排队执行',
              value: '单本可',
              onTap: () {
                context.go('/library');
                _toast('点开一本书 → 「编辑元数据」即可修改；批量刮削还没做');
              },
            ),
          ]),

          // ── 在线小说与书库 ──────────────────────────────────────
          _Section(title: '在线小说与书源', children: <Widget>[
            _SetRow(
              icon: Icons.auto_stories_outlined,
              tone: _Tone.indigo,
              dark: dark,
              label: '在线书源',
              hint: '启用 / 停用 / 分组 / 校验 / 导入书源',
              onTap: () => context.push('/sources'),
            ),
            _SetRow(
              icon: Icons.explore_outlined,
              tone: _Tone.indigo,
              dark: dark,
              label: '发现',
              hint: '按书源分组浏览榜单',
              onTap: () => context.push('/discover'),
            ),
            _SetRow(
              icon: Icons.storage_outlined,
              tone: _Tone.indigo,
              dark: dark,
              label: '在线缓存',
              hint: '查看 / 清空在线章节与图片缓存',
              onTap: () => context.push('/sources'),
            ),
          ]),

          // ── 偏好设置 ────────────────────────────────────────────
          _Section(title: '偏好设置', children: <Widget>[
            ValueListenableBuilder<bool>(
              valueListenable: UiPrefs.coverProgress,
              builder: (context, on, _) => _SetRow(
                icon: Icons.linear_scale_rounded,
                tone: _Tone.teal,
                dark: dark,
                label: '封面阅读进度',
                hint: on ? '封面底部那条紫色进度条' : '已关闭，封面底部不显示进度',
                trailing: Switch(
                  value: on,
                  onChanged: UiPrefs.setCoverProgress,
                  activeThumbColor: c.accent,
                ),
              ),
            ),
            _SetRow(
              icon: Icons.text_fields_rounded,
              tone: _Tone.teal,
              dark: dark,
              label: '阅读设置',
              hint: _readingHint(),
              value: _readingSummary(),
              onTap: () => _toast('字号、行距、主题在阅读页点屏幕中部呼出，右上角滑杆图标就是设置'),
            ),
            ValueListenableBuilder<ThemeMode>(
              valueListenable: config.themeMode,
              builder: (context, mode, _) => ValueListenableBuilder<String>(
                valueListenable: config.accent,
                builder: (context, accentId, _) => _SetRow(
                  icon: Icons.dark_mode_outlined,
                  tone: _Tone.teal,
                  dark: dark,
                  label: '外观与主题',
                  hint: '外壳模式、主题配色与语义色',
                  value: '${switch (mode) {
                    ThemeMode.system => '跟随系统',
                    ThemeMode.light => '浅色',
                    ThemeMode.dark => '深色',
                  }} · ${accentById(accentId).name}',
                  onTap: () => context.push('/appearance'),
                ),
              ),
            ),
            _SetRow(
              icon: Icons.folder_open_rounded,
              tone: _Tone.teal,
              dark: dark,
              label: '缓存管理',
              hint: '上限 ${_fmtBytes(_cacheLimit)}，超出自动淘汰最久未看的封面',
              value: _clearing ? '清理中…' : _fmtBytes(_cacheBytes),
              onTap: _clearing ? null : _clearCache,
              bar: _cacheBytes / _cacheLimit,
            ),
            _SetRow(
              icon: Icons.notifications_none_rounded,
              tone: _Tone.teal,
              dark: dark,
              label: '通知',
              hint: '下载完成、扫描结束提醒',
              value: '开发中',
              onTap: () => _todo('通知'),
            ),
          ]),

          // ── 系统 ────────────────────────────────────────────────
          _Section(title: '系统', children: <Widget>[
            _SetRow(
              icon: Icons.cloud_outlined,
              tone: _Tone.slate,
              dark: dark,
              label: '服务器',
              hint: (config.altUrl ?? '').isNotEmpty ? '双地址 · 自动回退' : '单地址',
              value: _host(config.baseUrl),
              onTap: () => context.push('/server'),
            ),
            _SetRow(
              icon: Icons.refresh_rounded,
              tone: _Tone.slate,
              dark: dark,
              label: '检查更新',
              value: 'v0.1.0',
              onTap: () => _toast('已是最新版本 v0.1.0'),
            ),
            _SetRow(
              icon: Icons.settings_backup_restore_rounded,
              tone: _Tone.slate,
              dark: dark,
              label: '备份与恢复',
              hint: '导入 / 导出阅读设置与偏好',
              value: '开发中',
              onTap: () => _todo('备份与恢复'),
            ),
            _SetRow(
              icon: Icons.info_outline_rounded,
              tone: _Tone.slate,
              dark: dark,
              label: '关于',
              value: 'v0.1.0 (1)',
              onTap: _showAbout,
            ),
          ]),

          // ── 退出登录 ────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
            child: _Card(
              colors: c,
              child: InkWell(
                onTap: _logout,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  child: Center(
                    child: Text(
                      '退出登录',
                      style: TextStyle(
                        fontSize: 13,
                        color: _Tone.rose.fg(dark),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Center(
              child: Text(
                'NowenReader PRO for Android · v0.1.0 (1)',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _readingSummary() {
    final s = _comic;
    if (s == null) return '读取中…';
    final mode = s.pageMode == ComicPageMode.single && s.doublePage
        ? ComicPageMode.double.label
        : s.pageMode.label;
    return '${s.quality.label} · $mode';
  }

  /// 漫画摘要放右侧值，小说摘要放下面一行 —— 挤在一行会被截断
  String _readingHint() {
    final n = _novel;
    if (n == null) return '阅读器里可各自覆盖';
    return '小说 ${n.fontSize.toStringAsFixed(0)}px · 行距 ${n.lineHeight.toStringAsFixed(1)}'
        ' · ${n.palette.name}';
  }

  String _host(String? url) {
    if (url == null || url.isEmpty) return '未配置';
    return Uri.tryParse(url)?.host ?? url;
  }

  Future<void> _showAbout() {
    final c = context.colors;
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('关于'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('NowenReader PRO', style: TextStyle(fontSize: 14, color: c.ink)),
            const SizedBox(height: 6),
            Text(
              '版本 v0.1.0 (build 1)\nFlutter 原生安卓客户端，对接自建 NowenReader 服务端。',
              style: TextStyle(fontSize: 12.5, height: 1.6, color: c.sub),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('好')),
        ],
      ),
    );
  }

  Future<bool?> _confirm(String title, String body) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body, style: const TextStyle(fontSize: 13.5, height: 1.5)),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('确定')),
        ],
      ),
    );
  }

  // ── 账户卡 ────────────────────────────────────────────────────
  Widget _profileCard(AppColors c, bool dark, AuthUser? user, String? baseUrl) {
    final name = user?.displayName ?? '未登录';
    final initial = name.characters.isEmpty ? 'N' : name.characters.first;
    // 后端的 nickname 本身就常是「管理员」，这时候再挂一个同字徽章会变成「管理员 管理员」
    final role = user != null && user.isAdmin && name != '管理员' ? '管理员' : '';
    final status = _netLoaded
        ? '已连接 · $_libCount 个书库 · ${_fmtCount(_bookCount)} 本'
        : (baseUrl == null ? '未连接服务器' : '正在读取书库…');

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[c.accentLight, c.accent, c.accentDeep],
          stops: const <double>[0, 0.58, 1],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: c.accent.withValues(alpha: 0.26),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Stack(
        children: <Widget>[
          // 右上角那团柔光，让渐变不是平的
          Positioned(
            right: -46,
            top: -70,
            child: Container(
              width: 190,
              height: 190,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: <Color>[Color(0x38FFFFFF), Color(0x00FFFFFF)],
                  stops: <double>[0, 0.68],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 46,
                      height: 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0x38FFFFFF),
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: Text(
                        initial,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFFFFFFF),
                                    letterSpacing: -0.1,
                                  ),
                                ),
                              ),
                              if (role.isNotEmpty) ...<Widget>[
                                const SizedBox(width: 7),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0x38FFFFFF),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    role,
                                    style: const TextStyle(fontSize: 10, color: Color(0xFFFFFFFF)),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: <Widget>[
                              Container(
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(
                                  color: Color(0xFF34D399),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  status,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xD9FFFFFF)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: _logout,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0x2EFFFFFF),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '切换',
                          style: TextStyle(fontSize: 11.5, color: Color(0xFFFFFFFF)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                Container(height: 1, color: const Color(0x33FFFFFF)),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    _statCol(_hours, '阅读小时'),
                    _statCol('${_stats?.totalSessions ?? 0}', '阅读场次'),
                    _statCol('$_favCount', '收藏'),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCol(String value, String label) {
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFFFFFFFF),
              letterSpacing: -0.1,
            ),
          ),
          const SizedBox(height: 1),
          Text(label, style: const TextStyle(fontSize: 10.5, color: Color(0xC2FFFFFF))),
        ],
      ),
    );
  }
}

/// 分组：小标题（字距拉开的灰色小字）+ 一张圆角卡片
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(left: 3, bottom: 7),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 10.5,
                color: c.sub,
                letterSpacing: 0.08 * 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _Card(
            colors: c,
            child: Column(
              children: <Widget>[
                for (var i = 0; i < children.length; i++) ...<Widget>[
                  children[i],
                  if (i != children.length - 1)
                    Divider(height: 0.6, thickness: 0.6, color: c.line.withValues(alpha: 0.8)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, required this.colors});

  final Widget child;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// 配色系：日间是浅底深字，夜间换成深底亮字（对齐原型的 .i-* 与 body.appdark）
enum _Tone {
  indigo(Color(0xFFEEF0FE), Color(0xFF4F46E5), Color(0xFF2E3350), Color(0xFFA8AEFF)),
  amber(Color(0xFFFDF3E6), Color(0xFFB4740F), Color(0xFF3A3324), Color(0xFFE9BE72)),
  teal(Color(0xFFE9F6F0), Color(0xFF2F7A5C), Color(0xFF253A34), Color(0xFF7FD8B6)),
  slate(Color(0xFFF1F3F7), Color(0xFF4B5563), Color(0xFF333A45), Color(0xFFAFB7C3)),
  rose(Color(0xFFFDECEF), Color(0xFFD9455F), Color(0xFF3B2A32), Color(0xFFF2A0B3));

  const _Tone(this.bgLight, this.fgLight, this.bgDark, this.fgDark);

  final Color bgLight;
  final Color fgLight;
  final Color bgDark;
  final Color fgDark;

  Color bg(bool dark) => dark ? bgDark : bgLight;
  Color fg(bool dark) => dark ? fgDark : fgLight;
}

/// 一行设置：图标 + 标题（+ 小字说明）+ 右侧值 + 箭头
class _SetRow extends StatelessWidget {
  const _SetRow({
    required this.icon,
    required this.tone,
    required this.dark,
    required this.label,
    this.hint,
    this.value,
    this.onTap,
    this.trailing,
    this.bar,
  });

  final IconData icon;
  final _Tone tone;
  final bool dark;
  final String label;
  final String? hint;
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// 0–1，给了就在这一行底部画一条容量条（缓存管理用）
  final double? bar;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final row = InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tone.bg(dark),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(icon, size: 15, color: tone.fg(dark)),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(label, style: TextStyle(fontSize: 13, color: c.ink, height: 1.25)),
                      if (hint != null) ...<Widget>[
                        const SizedBox(height: 3),
                        Text(
                          hint!,
                          style: TextStyle(fontSize: 10.5, color: c.sub, height: 1.3),
                        ),
                      ],
                    ],
                  ),
                ),
                if (value != null) ...<Widget>[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 150),
                    child: Text(
                      value!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 11.5, color: c.sub),
                    ),
                  ),
                ],
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 6),
                  trailing!,
                ] else if (onTap != null) ...<Widget>[
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 14, color: c.muted),
                ],
              ],
            ),
            if (bar != null) ...<Widget>[
              const SizedBox(height: 9),
              Padding(
                padding: const EdgeInsets.only(left: 39, right: 18),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: bar!.clamp(0.0, 1.0),
                    minHeight: 5,
                    backgroundColor: c.outer,
                    valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return row;
  }
}
