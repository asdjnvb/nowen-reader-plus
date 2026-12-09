import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'core/app_config.dart';
import 'core/models.dart';
import 'core/session.dart';
import 'core/session_scope.dart';
import 'core/theme.dart';
import 'features/boot/boot_page.dart';
import 'features/collections/collection_detail_page.dart';
import 'features/discover/discover_page.dart';
import 'features/sources/sources_page.dart';
import 'features/collections/collections_page.dart';
import 'features/connect/connect_page.dart';
import 'features/detail/detail_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/detail/metadata_edit_page.dart';
import 'features/first_run/first_run_page.dart';
import 'features/library/continue_page.dart';
import 'features/library/library_manage_page.dart';
import 'features/library/library_filter_page.dart';
import 'features/library/library_search_page.dart';
import 'features/metadata/metadata_manage_page.dart';
import 'features/upload/upload_page.dart';
import 'features/resume/resume_page.dart';
import 'features/series/series_detail_page.dart';
import 'features/series/series_page.dart';
import 'features/settings/appearance_page.dart';
import 'features/settings/server_settings_page.dart';
import 'features/login/login_page.dart';
import 'features/shell/home_shell.dart';
import 'features/reader_comic/comic_reader_page.dart';
import 'features/reader_novel/novel_reader_page.dart';

/// 跳转规则只由会话状态决定，页面自己不操心去哪。
String? _redirect(SessionController session, String location, {String? launchRoute}) {
  const entryRoutes = <String>['/boot', '/connect', '/login', '/first-run'];
  return switch (session.status) {
    // 启动握手期间不把外部唤起的目标页踢掉，让它自己等 session 就绪
    // 外部唤起带 query（title/chapter 等），比较时只看 path
    SessionStatus.booting => location == '/boot' ||
            (launchRoute != null && Uri.parse(launchRoute).path == location)
        ? null
        : '/boot',
    SessionStatus.needsServer => location == '/connect' ? null : '/connect',
    SessionStatus.needsSetup => location == '/first-run' ? null : '/first-run',
    SessionStatus.needsLogin => location == '/login' ? null : '/login',
    SessionStatus.ready => entryRoutes.contains(location) ? '/library' : null,
  };
}

class NowenReaderApp extends StatefulWidget {
  const NowenReaderApp({super.key, required this.config});

  final AppConfig config;

  @override
  State<NowenReaderApp> createState() => _NowenReaderAppState();
}

class _NowenReaderAppState extends State<NowenReaderApp> {
  late final SessionController _session;
  late final GoRouter _router;

  /// 外部唤起的目标路由（没有就是 null）
  String? _launchRoute;

  @override
  void initState() {
    super.initState();
    _session = SessionController(widget.config);
    // 外部唤起：`am start ... -e route "/read-novel/<id>"` 会把路由塞进
    // initial route，这里认领；没有就走正常的 /boot。
    final raw = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    _launchRoute = raw.isEmpty || raw == '/' ? null : raw;
    _router = GoRouter(
      initialLocation: _launchRoute ?? '/boot',
      refreshListenable: _session,
      redirect: (context, state) => _redirect(
        _session,
        state.matchedLocation,
        launchRoute: _launchRoute,
      ),
      routes: <RouteBase>[
        GoRoute(path: '/boot', builder: (_, _) => const BootPage()),
        GoRoute(path: '/connect', builder: (_, _) => const ConnectPage()),
        GoRoute(path: '/first-run', builder: (_, _) => const FirstRunPage()),
        GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
        GoRoute(path: '/resume', builder: (_, _) => const ResumePage()),
        GoRoute(
          path: '/library',
          builder: (_, state) => HomeShell(initialFilter: state.extra as ComicFilter?),
        ),
        // 搜索（P4）/ 筛选（P3）都是独立页：筛选页把 ComicFilter 作为返回值 pop 回来
        GoRoute(path: '/search', builder: (_, _) => const LibrarySearchPage()),
        GoRoute(path: '/server', builder: (_, _) => const ServerSettingsPage()),
        GoRoute(path: '/appearance', builder: (_, _) => const AppearancePage()),
        GoRoute(path: '/continue', builder: (_, _) => const ContinuePage()),
        GoRoute(path: '/sources', builder: (_, _) => const SourcesPage()),
        GoRoute(path: '/discover', builder: (_, _) => const DiscoverPage()),
        GoRoute(path: '/library-manage', builder: (_, _) => const LibraryManagePage()),
        GoRoute(path: '/downloads', builder: (_, _) => const DownloadsPage()),
        GoRoute(path: '/metadata-manage', builder: (_, _) => const MetadataManagePage()),
        GoRoute(path: '/upload', builder: (_, _) => const UploadPage()),
        // P15 系列：后端按目录自动聚合的「同一部作品的各卷」，不是合集
        GoRoute(path: '/series', builder: (_, _) => const SeriesListPage()),
        GoRoute(
          path: '/series/:id',
          builder: (_, state) => SeriesDetailPage(seriesId: state.pathParameters['id'] ?? ''),
        ),
        // 合集：网页端「合集管理」手动建的书单（可混装），与系列无关
        GoRoute(path: '/collections', builder: (_, _) => const CollectionsPage()),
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
          builder: (_, state) => MetadataEditPage(
            comicId: state.pathParameters['id'] ?? '',
          ),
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

  @override
  void dispose() {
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
            title: 'NowenReader PRO',
            debugShowCheckedModeBanner: false,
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
                  statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
                  statusBarBrightness: dark ? Brightness.dark : Brightness.light,
                  systemNavigationBarColor: colors.bg,
                  systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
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
