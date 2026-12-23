import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';

import 'core/app_config.dart';
import 'core/models.dart';
import 'core/progress_sync.dart';
import 'core/session.dart';
import 'core/session_scope.dart';
import 'core/theme.dart';
import 'features/boot/boot_page.dart';
import 'features/collections/collection_detail_page.dart';
import 'features/discover/discover_page.dart';
import 'features/discover/recommend_page.dart';
import 'features/sources/sources_page.dart';
import 'features/collections/collections_page.dart';
import 'features/connect/connect_page.dart';
import 'features/detail/detail_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/detail/metadata_edit_page.dart';
import 'features/first_run/first_run_page.dart';
import 'features/library/continue_page.dart';
import 'features/library/library_manage_page.dart';
import 'features/library/library_directories_page.dart';
import 'features/library/library_filter_page.dart';
import 'features/library/library_search_page.dart';
import 'features/metadata/metadata_manage_page.dart';
import 'features/notifications/notifications_page.dart';
import 'features/offline/offline_bookshelf_page.dart';
import 'features/scrape/scrape_page.dart';
import 'features/manage/file_stats_page.dart';
import 'features/manage/server_logs_page.dart';
import 'features/manage/data_admin_page.dart';
import 'features/manage/data_qa_page.dart';
import 'features/upload/upload_page.dart';
import 'features/resume/resume_page.dart';
import 'features/series/series_detail_page.dart';
import 'features/series/series_page.dart';
import 'features/settings/appearance_page.dart';
import 'features/settings/cache_manager_page.dart';
import 'features/settings/server_settings_page.dart';
import 'features/settings/scan_automation_page.dart';
import 'features/settings/share_manage_page.dart';
import 'features/settings/site_settings_page.dart';
import 'features/login/login_page.dart';
import 'features/shell/home_shell.dart';
import 'features/reader_comic/comic_reader_page.dart';
import 'features/reader_novel/novel_reader_page.dart';

/// 离线书架与本地阅读路由：连不上书库 / 未登录时也允许进入。
bool _isOfflineRoute(String location) =>
    location == '/offline' ||
    location.startsWith('/read/') ||
    location.startsWith('/read-novel/');

/// 跳转规则只由会话状态决定，页面自己不操心去哪。
String? _redirect(
  SessionController session,
  String location, {
  String? launchRoute,
}) {
  const entryRoutes = <String>['/boot', '/connect', '/login', '/first-run'];
  return switch (session.status) {
    // 启动握手期间不把外部唤起的目标页踢掉，让它自己等 session 就绪
    // 外部唤起带 query（title/chapter 等），比较时只看 path
    SessionStatus.booting =>
      location == '/boot' ||
              (launchRoute != null && Uri.parse(launchRoute).path == location)
          ? null
          : '/boot',
    SessionStatus.needsServer =>
      (location == '/connect' || _isOfflineRoute(location)) ? null : '/connect',
    SessionStatus.needsSetup =>
      (location == '/first-run' || _isOfflineRoute(location))
          ? null
          : '/first-run',
    SessionStatus.needsLogin =>
      (location == '/login' || _isOfflineRoute(location)) ? null : '/login',
    SessionStatus.ready => entryRoutes.contains(location) ? '/library' : null,
  };
}

class NowenReaderApp extends StatefulWidget {
  const NowenReaderApp({super.key, required this.config});

  final AppConfig config;

  @override
  State<NowenReaderApp> createState() => _NowenReaderAppState();
}

class _NowenReaderAppState extends State<NowenReaderApp>
    with WidgetsBindingObserver {
  late final SessionController _session;
  late final GoRouter _router;
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  /// 外部唤起的目标路由（没有就是 null）
  String? _launchRoute;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session = SessionController(widget.config);
    _watchConnectivity();
    // 外部唤起：`am start ... -e route "/read-novel/<id>"` 会把路由塞进
    // initial route，这里认领；没有就走正常的 /boot。
    final raw = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    _launchRoute = raw.isEmpty || raw == '/' ? null : raw;
    _router = GoRouter(
      initialLocation: _launchRoute ?? '/boot',
      refreshListenable: _session,
      redirect: (context, state) =>
          _redirect(_session, state.matchedLocation, launchRoute: _launchRoute),
      routes: <RouteBase>[
        GoRoute(path: '/boot', builder: (_, _) => const BootPage()),
        GoRoute(path: '/connect', builder: (_, _) => const ConnectPage()),
        GoRoute(path: '/first-run', builder: (_, _) => const FirstRunPage()),
        GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
        GoRoute(path: '/resume', builder: (_, _) => const ResumePage()),
        GoRoute(
          path: '/library',
          builder: (_, state) =>
              HomeShell(initialFilter: state.extra as ComicFilter?),
        ),
        // 搜索（P4）/ 筛选（P3）都是独立页：筛选页把 ComicFilter 作为返回值 pop 回来
        GoRoute(path: '/recommend', builder: (_, _) => const RecommendPage()),
        GoRoute(
          path: '/search',
          builder: (_, state) => LibrarySearchPage(
            initialDownload: state.uri.queryParameters['mode'] == 'download',
          ),
        ),
        GoRoute(path: '/server', builder: (_, _) => const ServerSettingsPage()),
        GoRoute(path: '/appearance', builder: (_, _) => const AppearancePage()),
        GoRoute(path: '/continue', builder: (_, _) => const ContinuePage()),
        GoRoute(path: '/sources', builder: (_, _) => const SourcesPage()),
        GoRoute(path: '/discover', builder: (_, _) => const DiscoverPage()),
        GoRoute(
          path: '/library-manage',
          builder: (_, _) => const LibraryManagePage(),
        ),
        // 书库「目录分类」：后端按 seriesDepth-1 层目录做虚拟分类导航，
        // 和网页端同一套数据，不创建真实分类记录。
        GoRoute(
          path: '/library/:id/directories',
          builder: (_, state) {
            final extra = state.extra;
            var name = '目录分类';
            var parent = '';
            var crumbs = const <LibraryBreadcrumb>[];
            var pick = false;
            if (extra is LibraryInfo) {
              name = extra.name;
            } else if (extra is Map) {
              name = '${extra['name'] ?? name}';
              parent = '${extra['parent'] ?? ''}';
              pick = extra['pick'] == true;
              final raw = extra['breadcrumbs'];
              if (raw is List<LibraryBreadcrumb>) crumbs = raw;
            }
            return LibraryDirectoriesPage(
              libraryId: state.pathParameters['id'] ?? '',
              libraryName: name,
              parent: parent,
              knownBreadcrumbs: crumbs,
              pickMode: pick,
            );
          },
        ),
        GoRoute(
          path: '/library/:id/directory',
          builder: (_, state) {
            final q = state.uri.queryParameters;
            return LibraryDirectoryComicsPage(
              libraryId: state.pathParameters['id'] ?? '',
              path: q['path'] ?? '',
              title: q['name'] ?? '作品',
            );
          },
        ),
        GoRoute(path: '/downloads', builder: (_, _) => const DownloadsPage()),
        GoRoute(
          path: '/metadata-manage',
          builder: (_, _) => const MetadataManagePage(),
        ),
        GoRoute(
          path: '/notifications',
          builder: (_, _) => const NotificationsPage(),
        ),
        // P13 刮削：带 seriesId 写回系列（可同步全部卷），带 id 写回单本，
        // 都不带时只能搜索预览
        GoRoute(
          path: '/scrape',
          builder: (_, state) {
            final q = state.uri.queryParameters;
            return ScrapePage(
              comicId: (q['id']?.isNotEmpty ?? false) ? q['id'] : null,
              seriesId: (q['seriesId']?.isNotEmpty ?? false)
                  ? q['seriesId']
                  : null,
              initialTitle: q['title'],
            );
          },
        ),
        GoRoute(
          path: '/scan-automation',
          builder: (_, _) => const ScanAutomationPage(),
        ),
        GoRoute(
          path: '/cache-manager',
          builder: (_, _) => const CacheManagerPage(),
        ),
        GoRoute(
          path: '/site-settings',
          builder: (_, _) => const SiteSettingsPage(),
        ),
        GoRoute(
          path: '/offline',
          builder: (_, _) => const OfflineBookshelfPage(),
        ),
        GoRoute(
          path: '/manage/file-stats',
          builder: (_, _) => const FileStatsPage(),
        ),
        GoRoute(
          path: '/manage/logs',
          builder: (_, _) => const ServerLogsPage(),
        ),
        GoRoute(
          path: '/manage/data-admin',
          builder: (_, _) => const DataAdminPage(),
        ),
        GoRoute(path: '/manage/data-qa', builder: (_, _) => const DataQaPage()),
        GoRoute(
          path: '/share-manage',
          builder: (_, _) => const ShareManagePage(),
        ),
        GoRoute(path: '/upload', builder: (_, _) => const UploadPage()),
        // P15 系列：后端按目录自动聚合的「同一部作品的各卷」，不是合集
        GoRoute(path: '/series', builder: (_, _) => const SeriesListPage()),
        GoRoute(
          path: '/series/:id',
          builder: (_, state) =>
              SeriesDetailPage(seriesId: state.pathParameters['id'] ?? ''),
        ),
        // 合集：网页端「合集管理」手动建的书单（可混装），与系列无关
        GoRoute(
          path: '/collections',
          builder: (_, _) => const CollectionsPage(),
        ),
        GoRoute(
          path: '/collections/:id',
          builder: (_, state) => CollectionDetailPage(
            groupId: int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
          ),
        ),
        GoRoute(
          path: '/filter',
          builder: (_, state) => LibraryFilterPage(
            initial: state.extra as ComicFilter? ?? const ComicFilter(),
          ),
        ),
        GoRoute(
          path: '/comic/:id',
          builder: (context, state) => DetailPage(
            comicId: state.pathParameters['id'] ?? '',
            // 从书架带过来的种子数据，能省掉一次「转圈再出内容」
            seed: state.extra is ComicBrief ? state.extra as ComicBrief : null,
          ),
        ),
        GoRoute(
          path: '/comic/:id/edit-meta',
          builder: (_, state) =>
              MetadataEditPage(comicId: state.pathParameters['id'] ?? ''),
        ),
        GoRoute(
          path: '/read/:id',
          builder: (context, state) {
            final q = state.uri.queryParameters;
            return ComicReaderPage(
              comicId: state.pathParameters['id'] ?? '',
              title: q['title'] ?? '',
              startPage: int.tryParse(q['page'] ?? ''),
            );
          },
        ),
        GoRoute(
          path: '/read-novel/:id',
          builder: (context, state) {
            final q = state.uri.queryParameters;
            return NovelReaderPage(
              comicId: state.pathParameters['id'] ?? '',
              title: q['title'] ?? '',
              startChapter: int.tryParse(q['chapter'] ?? ''),
              startRatio: double.tryParse(q['ratio'] ?? ''),
            );
          },
        ),
      ],
    );
    _session.bootstrap();
  }

  /// 网络恢复 / App 回到前台时，把离线期间攒下的阅读进度补传到书库
  void _watchConnectivity() {
    try {
      _connSub = Connectivity().onConnectivityChanged.listen((results) {
        if (results.any((r) => r != ConnectivityResult.none)) {
          _syncPendingProgress();
        }
      });
    } catch (_) {
      // 拿不到网络状态插件时靠会话 ready 与手动同步兜底
    }
  }

  void _syncPendingProgress() {
    if (!mounted) return;
    final api = _session.apiOrNull;
    if (api == null || _session.status != SessionStatus.ready) return;
    if (ProgressSync.instance.pendingCount == 0) return;
    unawaited(ProgressSync.instance.syncAll(api));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncPendingProgress();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connSub?.cancel();
    _router.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SessionScope(
      controller: _session,
      child: ValueListenableBuilder<ThemeMode>(
        valueListenable: widget.config.themeMode,
        builder: (context, mode, _) => ValueListenableBuilder<String>(
          valueListenable: widget.config.accent,
          builder: (context, accentId, _) => MaterialApp.router(
            title: 'NowenReader Plus',
            debugShowCheckedModeBanner: false,
            // 界面文案全是中文，系统级控件（文本选择工具条的剪切/复制/粘贴/
            // 全选/分享/朗读、日期选择器、返回语义）也必须跟着中文走。
            // 不声明 locale 时 Flutter 会退回英文，长按选中文本会弹
            // Cut / Copy / Paste / Share / Select all / Read aloud。
            locale: const Locale('zh', 'CN'),
            supportedLocales: const <Locale>[
              Locale('zh', 'CN'),
              Locale('en', 'US'),
            ],
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: buildAppTheme(Brightness.light, accentId: accentId),
            darkTheme: buildAppTheme(Brightness.dark, accentId: accentId),
            themeMode: mode,
            routerConfig: _router,
            builder: (context, child) {
              final dark = Theme.of(context).brightness == Brightness.dark;
              final colors = Theme.of(context).extension<AppColors>()!;
              // 状态栏/导航栏跟着壳的颜色走，避免夜间模式顶一条白
              SystemChrome.setSystemUIOverlayStyle(
                SystemUiOverlayStyle(
                  statusBarColor: Colors.transparent,
                  statusBarIconBrightness: dark
                      ? Brightness.light
                      : Brightness.dark,
                  statusBarBrightness: dark
                      ? Brightness.dark
                      : Brightness.light,
                  systemNavigationBarColor: colors.bg,
                  systemNavigationBarIconBrightness: dark
                      ? Brightness.light
                      : Brightness.dark,
                ),
              );
              return child ?? const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }
}
