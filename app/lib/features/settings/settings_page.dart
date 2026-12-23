import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/app_log.dart';
import '../../core/app_version.dart';
import '../../core/cache_usage.dart';
import '../../core/models.dart';
import '../../core/notice_center.dart';
import '../../core/novel_cache.dart';
import '../../core/offline_library.dart';
import '../../core/session_scope.dart';
import '../../core/system_bridge.dart';
import '../../core/theme.dart';
import '../../core/ui_prefs.dart';
import '../../core/update_checker.dart';
import '../reader_comic/comic_settings.dart';
import 'backup_sheet.dart';
import '../../widgets/ui.dart';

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

  /// 小说章节正文磁盘缓存占用
  int _novelCacheBytes = 0;

  /// 离线书架（本机已缓存的书）
  int _offlineCount = 0;

  /// CachedNetworkImage 的职责只是封面，500MB 足够放下几千张缩略图
  static const int _cacheLimit = 500 * 1024 * 1024;

  /// 漫画阅读器设置（预取范围在这里改）
  ComicSettings _comic = const ComicSettings();

  bool _started = false;

  /// 正在检查更新，防止连点
  bool _checkingUpdate = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadAll();
  }

  Future<void> _loadAll() async {
    // 本地缓存占用先算出来，别让整页等网络
    final bytes = await _cacheSize();
    final novelBytes = await NovelDiskCache.instance.totalBytes();
    final offline = await OfflineLibrary.instance.all();
    if (!mounted) return;
    setState(() {
      _cacheBytes = bytes;
      _novelCacheBytes = novelBytes;
      _offlineCount = offline.length;
    });

    // 漫画预取配置是本地 SharedPreferences，顺手读出来
    ComicSettings.load().then((v) {
      if (mounted) setState(() => _comic = v);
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
  Future<int> _cacheSize() => coverCacheBytes();

  /// 打开缓存管理独立页；返回后重算占用，保证设置行上的数字是准的
  Future<void> _openCacheManager() async {
    await context.push('/cache-manager');
    if (!mounted) return;
    final bytes = await _cacheSize();
    final novelBytes = await NovelDiskCache.instance.totalBytes();
    if (!mounted) return;
    setState(() {
      _cacheBytes = bytes;
      _novelCacheBytes = novelBytes;
    });
  }

  Future<void> _logout() async {
    final ok = await _confirm('退出登录', '退出后需要重新输入用户名密码。');
    if (ok != true || !mounted) return;
    SessionScope.of(context).logout();
  }

  /// 漫画预取设置：翻页预取范围（前/后页数）+ 下一话预取页数。
  void _editComicPrecache() {
    var back = _comic.precacheBack;
    var forward = _comic.precacheForward;
    var volume = _comic.volumePrecache;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          final c = context.colors;
          Widget stepper(
            String label,
            String hint,
            int value,
            int min,
            int max,
            ValueChanged<int> set,
          ) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hint,
                        style: TextStyle(fontSize: 11, color: c.muted),
                      ),
                    ],
                  ),
                ),
                _RoundBtn(
                  icon: Icons.remove_rounded,
                  enabled: value > min,
                  c: c,
                  onTap: () => set(value - 1),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    value <= 0 ? '关' : '$value 页',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: value <= 0 ? c.muted : c.accent,
                    ),
                  ),
                ),
                _RoundBtn(
                  icon: Icons.add_rounded,
                  enabled: value < max,
                  c: c,
                  onTap: () => set(value + 1),
                ),
              ],
            ),
          );

          Future<void> persist() async {
            final v = _comic.copyWith(
              precacheBack: back,
              precacheForward: forward,
              volumePrecache: volume,
            );
            await v.save();
            if (mounted) setState(() => _comic = v);
          }

          return Container(
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Text(
                    '漫画预取',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                stepper('翻页预取 · 向后', '已看过方向保留几页缓存', back, 0, 4, (v) async {
                  setSheet(() => back = v);
                  await persist();
                }),
                stepper('翻页预取 · 向前', '即将阅读方向预取几页，翻页不用等', forward, 1, 10, (
                  v,
                ) async {
                  setSheet(() => forward = v);
                  await persist();
                }),
                stepper('下一话预取', '快读完一话时提前拉下一话的前几页', volume, 0, 10, (v) async {
                  setSheet(() => volume = v);
                  await persist();
                }),
                const SizedBox(height: 4),
                Text(
                  '仅对系列漫画生效「下一话预取」；预取只走流量缓存，不占下载空间',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 10),
              ],
            ),
          );
        },
      ),
    );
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

  String _fmtBytes(int bytes) => formatCacheBytes(bytes);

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
              style: TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.4,
              ),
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
      // 平板横屏时不把卡片拉满整屏，限宽居中更好读
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.only(top: 2, bottom: 26),
            children: <Widget>[
          _profileCard(c, dark, user, config.baseUrl),

          // ── 我的阅读 ────────────────────────────────────────────
          _Section(
            title: '我的阅读',
            children: <Widget>[
              _SetRow(
                icon: Icons.layers_outlined,
                tone: _Tone.indigo,
                dark: dark,
                label: '合集',
                hint: '手动编排的书单；另有 $_seriesCount 个系列由目录自动识别',
                value: '$_groupCount 个',
                onTap: () => context.push('/collections'),
              ),
              _SetRow(
                icon: Icons.offline_pin_rounded,
                tone: _Tone.indigo,
                dark: dark,
                label: '离线书架',
                hint: '已缓存的漫画和小说，断网也能读；连上书库自动同步进度',
                value: '$_offlineCount 本',
                onTap: () async {
                  await context.push('/offline');
                  if (!mounted) return;
                  final all = await OfflineLibrary.instance.all();
                  if (!mounted) return;
                  setState(() => _offlineCount = all.length);
                },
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
            ],
          ),

          // ── 内容与书库 ──────────────────────────────────────────
          _Section(
            title: '内容与书库',
            children: <Widget>[
              _SetRow(
                icon: Icons.shelves,
                tone: _Tone.amber,
                dark: dark,
                label: '书库管理',
                hint: '编辑顺序 / 显隐 / 新建，顺序同步到首页',
                value: '$_libCount 个',
                onTap: () => context.push('/library-manage'),
              ),
              if (user?.isAdmin ?? false)
                _SetRow(
                  icon: Icons.share_outlined,
                  tone: _Tone.amber,
                  dark: dark,
                  label: '分享管理',
                  hint: '只读分享链接：启用 / 停用、允许下载、有效期与撤销',
                  onTap: () => context.push('/share-manage'),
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
                icon: Icons.sell_outlined,
                tone: _Tone.amber,
                dark: dark,
                label: '标签 / 分类 / 原作管理',
                hint: '新建 / 重命名 / 合并 / 繁简统一',
                onTap: () => context.push('/metadata-manage'),
              ),
            ],
          ),

          // ── 管理工具（网页端「管理工具」入口；标签与分类保留在内容与书库） ──
          _Section(
            title: '管理工具',
            children: <Widget>[
              _SetRow(
                icon: Icons.auto_fix_high_outlined,
                tone: _Tone.amber,
                dark: dark,
                label: '元数据抓取',
                hint: '在线搜索元数据、逐字段写回，含刮削代理开关',
                onTap: () => context.push('/scrape'),
              ),
              _SetRow(
                icon: Icons.insert_chart_outlined_rounded,
                tone: _Tone.amber,
                dark: dark,
                label: '文件统计',
                hint: '书库格式 / 大小 / 页数分布与文件夹层级统计',
                onTap: () => context.push('/manage/file-stats'),
              ),
              _SetRow(
                icon: Icons.report_problem_outlined,
                tone: _Tone.amber,
                dark: dark,
                label: '错误日志',
                hint: '服务端接口异常记录，支持过滤、导出与清空',
                onTap: () => context.push('/manage/logs'),
              ),
              _SetRow(
                icon: Icons.storage_rounded,
                tone: _Tone.amber,
                dark: dark,
                label: '数据管理',
                hint: '存储概览、缓存清理、数据库维护与缩略图维护',
                onTap: () => context.push('/manage/data-admin'),
              ),
              _SetRow(
                icon: Icons.health_and_safety_outlined,
                tone: _Tone.amber,
                dark: dark,
                label: '数据巡检',
                hint: '检查页数、会话、孤立标签与分类，可预览并修复',
                onTap: () => context.push('/manage/data-qa'),
              ),
            ],
          ),
          // ── 在线小说与书库 ──────────────────────────────────────
          _Section(
            title: '在线小说与书源',
            children: <Widget>[
              // 总开关：关掉之后当纯本地阅读器用，下面三个入口一起收起来
              ValueListenableBuilder<bool>(
                valueListenable: UiPrefs.onlineEnabled,
                builder: (context, on, _) => _SetRow(
                  icon: Icons.wifi_tethering_rounded,
                  tone: _Tone.indigo,
                  dark: dark,
                  label: '在线功能',
                  hint: on ? '在线搜索、发现、书源都可用' : '已关闭：在线小说相关入口全部隐藏',
                  trailing: UiSwitch(
                    value: on,
                    onChanged: UiPrefs.setOnlineEnabled,
                  ),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: UiPrefs.onlineEnabled,
                builder: (context, on, _) {
                  if (!on) return const SizedBox.shrink();
                  return Column(
                    children: <Widget>[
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
                    ],
                  );
                },
              ),
              _SetRow(
                icon: Icons.download_for_offline_outlined,
                tone: _Tone.indigo,
                dark: dark,
                label: '漫画下载',
                hint: '内置哔咔 / 禁漫漫画源，可搜索并下载到本机；不受「在线功能」开关影响',
                onTap: () => context.push('/search?mode=download'),
              ),
            ],
          ),

          // ── 偏好设置 ────────────────────────────────────────────
          _Section(
            title: '偏好设置',
            children: <Widget>[
              ValueListenableBuilder<bool>(
                valueListenable: UiPrefs.coverProgress,
                builder: (context, on, _) => _SetRow(
                  icon: Icons.linear_scale_rounded,
                  tone: _Tone.teal,
                  dark: dark,
                  label: '封面阅读进度',
                  hint: on ? '封面底部那条紫色进度条' : '已关闭，封面底部不显示进度',
                  trailing: UiSwitch(
                    value: on,
                    onChanged: UiPrefs.setCoverProgress,
                  ),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: UiPrefs.haptics,
                builder: (context, on, _) => _SetRow(
                  icon: Icons.vibration_rounded,
                  tone: _Tone.teal,
                  dark: dark,
                  label: '触觉反馈',
                  hint: on ? '翻页、收藏、长按与保存时的轻震动' : '已关闭，所有触觉反馈不再触发',
                  trailing: UiSwitch(
                    value: on,
                    onChanged: UiPrefs.setHaptics,
                  ),
                ),
              ),
              _SetRow(
                icon: Icons.burst_mode_rounded,
                tone: _Tone.teal,
                dark: dark,
                label: '漫画预取',
                hint: '翻页时提前加载后面几页，快读完一话时提前拉下一话',
                value:
                    '后${_comic.precacheBack} · 前${_comic.precacheForward}'
                    '${_comic.volumePrecache > 0 ? ' · 下一话${_comic.volumePrecache}页' : ' · 下一话关'}',
                onTap: _editComicPrecache,
              ),
              _SetRow(
                icon: Icons.auto_mode_outlined,
                tone: _Tone.amber,
                dark: dark,
                label: '扫描自动化',
                hint: '本子命名规则、书名标签繁简、元数据批量翻译与运行记录',
                onTap: () => context.push('/scan-automation'),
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
                    value:
                        '${switch (mode) {
                          ThemeMode.system => '跟随系统',
                          ThemeMode.light => '浅色',
                          ThemeMode.dark => '深色',
                        }} · ${accentById(accentId).name}',
                    onTap: () => context.push('/appearance'),
                  ),
                ),
              ),
              ValueListenableBuilder<List<AppNotice>>(
                valueListenable: NoticeCenter.items,
                builder: (context, list, _) {
                  final unread = list.where((n) => !n.read).length;
                  return _SetRow(
                    icon: Icons.notifications_none_rounded,
                    tone: _Tone.teal,
                    dark: dark,
                    label: '通知',
                    hint: '下载完成、导入完成与刮削结果',
                    value: unread == 0 ? null : '$unread 条未读',
                    onTap: () => context.push('/notifications'),
                  );
                },
              ),
              _SetRow(
                icon: Icons.folder_open_rounded,
                tone: _Tone.teal,
                dark: dark,
                label: '缓存管理',
                hint:
                    '封面 ${_fmtBytes(_cacheBytes)}（上限 ${_fmtBytes(_cacheLimit)}）'
                    ' · 小说 ${_fmtBytes(_novelCacheBytes)}（上限 ${_fmtBytes(NovelDiskCache.maxTotalBytes)}）',
                value: _fmtBytes(_cacheBytes + _novelCacheBytes),
                onTap: _openCacheManager,
                bar:
                    (_cacheBytes + _novelCacheBytes) /
                    (_cacheLimit + NovelDiskCache.maxTotalBytes),
              ),
            ],
          ),

          // ── 系统 ────────────────────────────────────────────────
          _Section(
            title: '系统',
            children: <Widget>[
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
                icon: Icons.language_rounded,
                tone: _Tone.slate,
                dark: dark,
                label: '站点设置',
                hint: '站点名称 / 图标、内容识别、阅读与分享画质，手动同步数据到首页',
                onTap: () => context.push('/site-settings'),
              ),
              _SetRow(
                icon: Icons.refresh_rounded,
                tone: _Tone.slate,
                dark: dark,
                label: '检查更新',
                value: _checkingUpdate ? '检查中…' : AppVersion.label,
                onTap: _checkingUpdate ? null : _checkUpdate,
              ),
              _SetRow(
                icon: Icons.settings_backup_restore_rounded,
                tone: _Tone.slate,
                dark: dark,
                label: '备份与恢复',
                hint: '导出 / 导入主题、阅读偏好、搜索条件与服务器地址',
                value: '导出 / 导入',
                onTap: () => showBackupSheet(context),
              ),
              _SetRow(
                icon: Icons.bug_report_outlined,
                tone: _Tone.slate,
                dark: dark,
                label: '诊断日志',
                hint: '启动与异常记录，出问题时复制给开发者排查',
                onTap: _showLogs,
              ),
              _SetRow(
                icon: Icons.info_outline_rounded,
                tone: _Tone.slate,
                dark: dark,
                label: '关于',
                value: AppVersion.full,
                onTap: _showAbout,
              ),
            ],
          ),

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
                'NowenReader Plus for Android · ${AppVersion.full}',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ),
          ),
        ],
          ),
        ),
      ),
    );
  }

  /// 检查更新：请求 GitHub 最新 Release 并和当前版本比较
  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final info = await UpdateChecker.check();
      if (!mounted) return;
      if (info == null) {
        _toast('已是最新版本 ${AppVersion.label}');
        return;
      }
      final copyLink = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发现新版本 ${info.version}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '当前版本 ${AppVersion.label}',
                style: const TextStyle(fontSize: 12.5),
              ),
              if (info.notes.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: Text(
                      info.notes.trim(),
                      style: const TextStyle(fontSize: 12, height: 1.5),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SelectableText(
                info.url,
                style: TextStyle(
                  fontSize: 11,
                  color: context.colors.sub,
                  height: 1.4,
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('复制链接'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('打开下载页'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (copyLink == true) {
        await Clipboard.setData(ClipboardData(text: info.url));
        if (mounted) _toast('已复制下载链接');
      } else {
        await SystemBridge.openUrl(info.url);
      }
    } on UpdateCheckException catch (e) {
      if (mounted) _toast('检查更新失败：${e.message}');
    } catch (e) {
      if (mounted) _toast('检查更新失败：$e');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// 诊断日志：查看最近日志，可复制给开发者或清空
  Future<void> _showLogs() async {
    final text = await AppLog.read(lines: 200);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('诊断日志'),
        content: SizedBox(
          width: double.maxFinite,
          height: 340,
          child: text.trim().isEmpty
              ? const Center(
                  child: Text('暂无日志', style: TextStyle(fontSize: 13)),
                )
              : SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: const TextStyle(
                      fontSize: 10.5,
                      height: 1.5,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await AppLog.clear();
              if (mounted) _toast('日志已清空');
            },
            child: const Text('清空'),
          ),
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) _toast('日志已复制到剪贴板');
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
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
            Text(
              'NowenReader Plus',
              style: TextStyle(fontSize: 14, color: c.ink),
            ),
            const SizedBox(height: 6),
            Text(
              '${AppVersion.about}\nFlutter 原生安卓客户端，对接自建 NowenReader 服务端。',
              style: TextStyle(fontSize: 12.5, height: 1.6, color: c.sub),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('好'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirm(String title, String body) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(
          body,
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定'),
          ),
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

    // 普通卡片：白底 + 1px 描边 + 柔阴影。之前是紫渐变 + 右上角光斑，
    // 用户要求取消渐变，改成和其他设置卡一致的观感。
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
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
                    color: c.accentWash,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.accent.withValues(alpha: 0.25)),
                  ),
                  child: Text(
                    initial,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: c.accentDeep,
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
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          if (role.isNotEmpty) ...<Widget>[
                            const SizedBox(width: 7),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.accentWash,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                role,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                  color: c.accentDeep,
                                ),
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
                              color: Color(0xFF4ADE80),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              status,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: c.sub),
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: c.fill,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: c.line),
                    ),
                    child: Text(
                      '切换',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: c.text2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(height: 1, color: c.line),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                _statCol(c, _hours, '阅读小时'),
                _statDivider(c),
                _statCol(c, '${_stats?.totalSessions ?? 0}', '阅读场次'),
                _statDivider(c),
                _statCol(c, '$_favCount', '收藏'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 三列统计之间的细竖线，让分列更清楚
  Widget _statDivider(AppColors c) {
    return Container(width: 1, height: 26, color: c.line);
  }

  Widget _statCol(AppColors c, String value, String label) {
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              height: 1.1,
              fontWeight: FontWeight.w600,
              color: c.ink,
              letterSpacing: -0.3,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 3),
          Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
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
                    Divider(
                      height: 0.6,
                      thickness: 0.6,
                      color: c.line.withValues(alpha: 0.8),
                    ),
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
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// 配色系：日间是浅底深字，夜间换成深底亮字（对齐原型的 .i-* 与 body.appdark）
enum _Tone {
  indigo(
    Color(0xFFEEF0FE),
    Color(0xFF4F46E5),
    Color(0xFF2E3350),
    Color(0xFFA8AEFF),
  ),
  amber(
    Color(0xFFFDF3E6),
    Color(0xFFB4740F),
    Color(0xFF3A3324),
    Color(0xFFE9BE72),
  ),
  teal(
    Color(0xFFE9F6F0),
    Color(0xFF2F7A5C),
    Color(0xFF253A34),
    Color(0xFF7FD8B6),
  ),
  slate(
    Color(0xFFF1F3F7),
    Color(0xFF4B5563),
    Color(0xFF333A45),
    Color(0xFFAFB7C3),
  ),
  rose(
    Color(0xFFFDECEF),
    Color(0xFFD9455F),
    Color(0xFF3B2A32),
    Color(0xFFF2A0B3),
  );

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
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 15, color: tone.fg(dark)),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          color: c.ink,
                          height: 1.25,
                        ),
                      ),
                      if (hint != null) ...<Widget>[
                        const SizedBox(height: 3),
                        Text(
                          hint!,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.sub,
                            height: 1.3,
                          ),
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
                  borderRadius: BorderRadius.circular(4),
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

/// 底部弹层里的圆形加减按钮
class _RoundBtn extends StatelessWidget {
  const _RoundBtn({
    required this.icon,
    required this.enabled,
    required this.c,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final AppColors c;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: enabled ? c.accentWash : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(color: enabled ? c.accent : c.line, width: 1),
        ),
        child: Icon(icon, size: 17, color: enabled ? c.accent : c.muted),
      ),
    );
  }
}
