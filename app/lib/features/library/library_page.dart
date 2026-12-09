import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/comic_row.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/cover.dart';
import '../../widgets/cover_progress.dart';
import '../../widgets/library_strip.dart';
import '../../widgets/popover.dart';
import '../../widgets/ui.dart';

/// 书架。M2 的验收点：
/// 滚动分页不重复不丢项、筛选/搜索/排序真的打到后端、点封面能进详情。
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, this.initialFilter});

  /// 从详情页点「作者 / 分类 / 标签」跳过来时带上收窄条件
  final ComicFilter? initialFilter;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final ScrollController _scroll = ScrollController();

  bool _started = false;

  late ComicFilter _filter = widget.initialFilter ?? const ComicFilter();

  /// 可访问的书库（P2「浏览书库」）。空表示还没拉到或后端没有多书库。
  List<LibraryInfo> _libs = const <LibraryInfo>[];

  /// 当前选中的书库（可多选）；空 = 全部书库
  List<String> _libIds = const <String>[];

  /// 「在线小说」虚拟书库：和本地书库互斥，走 `contentType=online`，
  /// 不占 libraryIds。对应原型 P2 书库条最后的 `.ol` 芯片 / 浮层的在线行。
  bool _onlineMode = false;
  int _onlineCount = 0;

  /// 各书库在「按系列折叠」后的条目数。后端 `libraries` 给的是单本数，
  /// 直接用它当芯片数字会和网格条目数对不上。
  Map<String, int> _libCounts = const <String, int>{};

  /// 网格 / 列表视图（原型顶栏那个切换按钮）
  bool _listView = false;

  /// 「选择书库」浮层有两个入口，各自贴着点下去的地方展开：
  /// 顶栏书名（左对齐）和「浏览书库 · 展开全部」（右对齐）。
  final GlobalKey _libTitleKey = GlobalKey();
  final GlobalKey _libStripKey = GlobalKey();

  List<ComicBrief> _items = const <ComicBrief>[];
  List<ComicBrief> _continue = const <ComicBrief>[];
  int _total = 0;
  int _page = 1;

  /// 副标题里的「漫画 X / 小说 Y」（原型 `26,458 本 · 漫画 4,302 / 小说 1,208`）
  int? _comicTotal;
  int? _novelTotal;
  bool _hasMore = false;

  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  Map<String, String> _headers = const <String, String>{};

  /// 请求序号：搜索框快速输入会连发多次请求，
  /// 只允许最后一次的结果落地，否则会出现「搜 A 显示 B 的结果」。
  int _seq = 0;

  /// 书库芯片计数的独立序号：改筛选会连续重算，同样只认最后一次
  int _countSeq = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _refresh();
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    // 距底部 600px 就开始拉下一页，避免用户看到「白一下再出图」
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      if (_hasMore && !_loadingMore && !_loading && _error == null) {
        _fetch(reset: false);
      }
    }
  }

  Future<void> _refresh() async {
    await Future.wait(<Future<void>>[
      _loadLibraries(),
      _fetch(reset: true),
      _loadContinue(),
    ]);
    // 在线计数单独拉：失败不影响主列表
    _loadOnlineCount();
  }

  /// 在线书架本数（书库条 / 浮层里的「在线小说 N」）
  Future<void> _loadOnlineCount() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    try {
      final count = await api.onlineLibraryCount();
      if (!mounted) return;
      setState(() => _onlineCount = count);
    } on ApiException {
      // 忽略
    }
  }


  /// 书库列表自己做失败兜底：拉不到就只显示「全部」，不影响主列表
  Future<void> _loadLibraries() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    try {
      final list = await api.libraries();
      if (!mounted) return;
      setState(() {
        _libs = list;
        // 选中的书库被删了，回到全部
        // 后端书库列表变了：把已经不存在的选择丢掉，免得筛选一直空
        _libIds = _libIds.where((id) => list.any((l) => l.id == id)).toList(growable: false);
      });
      _loadLibraryCounts(api, list);
    } on ApiException {
      // 忽略
    }
  }

  /// 逐个书库取一次折叠后的条目数，好让芯片数字和网格对得上。
  /// 库数量不多（个位数），并发一次就够；失败的退回后端的单本数。
  ///
  /// 必须带上当前生效的收窄条件，否则筛完之后「漫画 8 / 书 1」还挂着全库的数，
  /// 和旁边的「N 本」互相打架。
  Future<void> _loadLibraryCounts(ApiClient api, List<LibraryInfo> list) async {
    final counts = <String, int>{};
    final seq = ++_countSeq;
    await Future.wait(list.map((l) async {
      try {
        final page = await api.comics(
          page: 1,
          pageSize: 1,
          filter: _filter.copyWith(libraryIds: <String>[l.id]),
          seriesView: true,
        );
        counts[l.id] = page.total;
      } on ApiException {
        counts[l.id] = l.comicCount ?? 0;
      }
    }));
    if (!mounted || seq != _countSeq) return;
    setState(() => _libCounts = counts);
  }

  Future<void> _loadContinue() async {
    if (_onlineMode || _filter != const ComicFilter()) return;
    try {
      final list = await SessionScope.of(context).api.continueReading(limit: 10);
      if (!mounted) return;
      setState(() => _continue = list);
    } on ApiException {
      // 继续阅读只是锦上添花，失败了不影响主列表
    }
  }

  Future<void> _fetch({required bool reset}) async {
    final session = SessionScope.of(context);
    final seq = ++_seq;
    final targetPage = reset ? 1 : _page + 1;

    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });

    try {
      final api = session.api;
      // 在线书架是独立的一张表：不能带 libraryIds（那会把在线书全滤掉），
      // 也不走 seriesView（在线书没有系列结构）。其余筛选条件沿用。
      final fetchFilter = _onlineMode
          ? _filter.copyWith(libraryIds: const <String>[])
          : _filter;
      final result = await api.comics(
        page: targetPage,
        pageSize: 30,
        filter: fetchFilter,
        // 书架按系列折叠：同系列合成一条，点进去才是单卷
        seriesView: !_onlineMode,
        contentTypeOverride: _onlineMode ? 'online' : null,
      );
      final headers = await api.cookieHeaders();
      if (!mounted || seq != _seq) return;

      // 按 id 去重：翻页时后端数据有新增会导致同一条出现在两页
      final merged = <String, ComicBrief>{};
      if (!reset) {
        for (final c in _items) {
          merged[c.id] = c;
        }
      }
      for (final c in result.items) {
        merged[c.id] = c;
      }

      setState(() {
        _items = merged.values.toList(growable: false);
        _total = result.total;
        _page = targetPage;
        _hasMore = result.hasMore && result.items.isNotEmpty;
        _headers = headers;
        _loading = false;
        _loadingMore = false;
      });
      // 副标题的类型分布跟着条件走，只在首页刷新时重算
      if (reset) _countKinds();
    } on ApiException catch (e) {
      if (!mounted || seq != _seq) return;
      if (e.isUnauthorized) {
        session.handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = '加载失败：$e';
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _applyFilter(ComicFilter next) {
    if (next == _filter) return;
    setState(() => _filter = next);
    _fetch(reset: true);
    // 类型分布和书库芯片都得跟着新条件重算，否则数字互相打架
    final api = SessionScope.of(context).apiOrNull;
    if (api != null && _libs.isNotEmpty) _loadLibraryCounts(api, _libs);
  }

  /// 从详情页返回后，进度和收藏可能变了，静默对一次
  Future<void> _onResume() async {
    await _fetch(reset: true);
    await _loadContinue();
  }

  /// 当前书库的中文名（「全部书库」是客户端虚拟项，多选时显示个数）
  String get _libName {
    if (_onlineMode) return '在线小说';
    if (_libIds.isEmpty) return '全部书库';
    if (_libIds.length > 1) return '${_libIds.length} 个书库';
    for (final l in _libs) {
      if (l.id == _libIds.first) return l.name;
    }
    return '全部书库';
  }

  static bool _sameLibs(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 整组替换书库选择（空列表 = 全部书库）。选本地库就退出在线模式。
  void _setLibraries(List<String> ids) {
    final wasOnline = _onlineMode;
    final libsChanged = !_sameLibs(ids, _libIds);
    if (!libsChanged && !wasOnline) return;
    setState(() {
      _libIds = ids;
      _onlineMode = false;
    });
    // 从在线切回「全部」时 filter 没变，_applyFilter 会被相等判断挡掉，
    // 必须自己刷一次，否则副标题/网格还停在在线那 6 本。
    if (wasOnline && !libsChanged) {
      _fetch(reset: true);
      _loadContinue();
    } else {
      _applyFilter(_filter.copyWith(libraryIds: ids));
    }
  }

  /// 「在线小说」与本地书库互斥：切进来清掉 libraryIds，切出去恢复。
  void _toggleOnline() {
    setState(() {
      _onlineMode = !_onlineMode;
      if (_onlineMode) _libIds = const <String>[];
    });
    // filter 本身没变，_applyFilter 会被相等判断挡掉，这里直接走加载链路
    _fetch(reset: true);
    _loadOnlineCount();
  }

  /// 芯片「全部」= 清空选择
  void _pickLibrary(String? id) => _setLibraries(id == null ? const <String>[] : <String>[id]);

  /// 芯片上的某个库：点一下就只选它，再点一下就取消
  void _toggleLibrary(String id) {
    if (_libIds.contains(id) && _libIds.length == 1) {
      _setLibraries(const <String>[]);
    } else {
      _setLibraries(<String>[id]);
    }
  }

  /// 书库管理（P11c）：跳独立页管理排序 / 显隐 / 新建，返回后刷新书库列表
  Future<void> _manageLibraries() async {
    await context.push('/library-manage');
    if (!mounted) return;
    await _loadLibraries();
    await _fetch(reset: true);
  }

  /// [fromStrip] = 从「浏览书库 · 展开全部」点开：
  /// 浮层贴那一行右对齐展开；否则从顶栏书名往下、左对齐展开。
  Future<void> _openLibrarySheet({bool fromStrip = false}) async {
    if (_libs.isEmpty) return;
    final picked = await showLibrarySheet(
      context,
      anchor: fromStrip ? _libStripKey : _libTitleKey,
      align: fromStrip ? PopoverAlign.right : PopoverAlign.left,
      libraries: _libs,
      selectedIds: _libIds,
      counts: _libCounts,
      onlineSelected: _onlineMode,
      onlineCount: _onlineCount,
      onToggleOnline: _toggleOnline,
      onManage: _manageLibraries,
      onChanged: _setLibraries,
    );
    if (picked == null) return;
    _pickLibrary(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // 标题 = 当前书库名，点一下弹「选择书库」（原型 P2 的 libsheet）
            GestureDetector(
              key: _libTitleKey,
              behavior: HitTestBehavior.opaque,
              onTap: () => _openLibrarySheet(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      _libName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(Icons.expand_more, size: 20, color: c.sub),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _subtitle(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
          ],
        ),
        actions: <Widget>[
          // 原型 P2 顶栏第一个图标（i-shelf）。这里放的是**合集**，
          // 不是系列：合集 = 网页端手动编排的书单，系列 = 同一部作品的各卷。
          IconButton(
            tooltip: '合集',
            onPressed: () => context.push('/collections'),
            icon: Icon(Icons.collections_bookmark_outlined, size: 20, color: c.sub),
          ),
          IconButton(
            tooltip: _filter.favoritesOnly ? '取消收藏筛选' : '只看收藏',
            onPressed: () => _applyFilter(
              _filter.copyWith(favoritesOnly: !_filter.favoritesOnly),
            ),
            icon: Icon(
              _filter.favoritesOnly ? Icons.favorite : Icons.favorite_border,
              size: 20,
              color: _filter.favoritesOnly ? const Color(0xFFF43F5E) : c.sub,
            ),
          ),
          IconButton(
            tooltip: _listView ? '切换为网格' : '切换为列表',
            onPressed: () => setState(() => _listView = !_listView),
            icon: Icon(
              _listView ? Icons.grid_view_rounded : Icons.view_list_rounded,
              size: 20,
              color: c.sub,
            ),
          ),
          // 筛选：页面式（原型 P3），选完把条件带回来
          Stack(
            alignment: Alignment.center,
            children: <Widget>[
              IconButton(
                tooltip: '筛选',
                onPressed: () async {
                  final next = await context.push<ComicFilter>(
                    '/filter',
                    extra: _filter,
                  );
                  if (next != null && mounted) _applyFilter(next);
                },
                icon: Icon(Icons.tune_rounded, size: 20, color: c.sub),
              ),
              if (_filter.kind != ComicKind.all || _filter.status != null || _filter.hasScope)
                Positioned(
                  right: 8,
                  top: 10,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                  ),
                ),
            ],
          ),
          // 服务器设置 / 退出登录已经收在底部「设置」页，顶栏保持原型那四个图标
          const SizedBox(width: 2),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: c.accent,
        child: Column(
          children: <Widget>[
            if (_filter.hasScope || _filter.favoritesOnly || _filter.status != null)
              _FilterBar(filter: _filter, onChanged: _applyFilter),
            Expanded(child: _buildContent(c)),
          ],
        ),
      ),
    );
  }

  /// 副标题：书库本数 + 当前生效的收窄条件（原型 `26,458 本 · 漫画 4,302 / 小说 1,208`）
  String _subtitle() {
    if (_onlineMode) return '$_total 本 · 来自在线书源';
    final buf = StringBuffer('$_total 本');
    final comics = _comicTotal;
    final novels = _novelTotal;
    if (comics != null && novels != null && comics + novels > 0) {
      // 筛选后可能只剩一类，这时别再写「/ 小说 0」
      if (comics > 0 && novels > 0) {
        buf.write(' · 漫画 $comics / 小说 $novels');
      } else if (comics > 0) {
        buf.write(' · 漫画 $comics');
      } else {
        buf.write(' · 小说 $novels');
      }
    } else {
      // 只选了一个库时才值得写它的类型（「· 漫画库」这种）
      if (_libIds.length == 1) {
        for (final l in _libs) {
          if (l.id == _libIds.first && l.typeLabel.isNotEmpty) {
            buf.write(' · ${l.typeLabel}');
            break;
          }
        }
      }
    }
    if (_filter.favoritesOnly) buf.write(' · 只看收藏');
    if (_filter.status != null) buf.write(' · ${_filter.status!.label}');
    if (_filter.kind != ComicKind.all) buf.write(' · ${_filter.kind.label}');
    return buf.toString();
  }

  /// 只为副标题取一次类型分布，失败就静默放弃，不影响主列表。
  ///
  /// 基础条件必须继承当前所有筛选（分类 / 标签 / 收藏 / 在读…），
  /// 只把 `kind` 换成 comic / novel——否则筛完 3 本，副标题还写「漫画 8 / 小说 1」。
  Future<void> _countKinds() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _onlineMode) return;
    final base = _filter;
    final seq = _seq;
    try {
      final res = await Future.wait(<Future<ComicPage>>[
        api.comics(
          page: 1,
          pageSize: 1,
          filter: base.copyWith(kind: ComicKind.comic),
          seriesView: true,
        ),
        api.comics(
          page: 1,
          pageSize: 1,
          filter: base.copyWith(kind: ComicKind.novel),
          seriesView: true,
        ),
      ]);
      if (!mounted || seq != _seq) return;
      setState(() {
        _comicTotal = res[0].total;
        _novelTotal = res[1].total;
      });
    } on ApiException {
      // 副标题是装饰信息，拿不到就只显示总数
    }
  }

  Widget _buildContent(AppColors c) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    if (_error != null && _items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
        children: <Widget>[
          ErrorBanner(_error!),
          const SizedBox(height: 16),
          PrimaryButton(label: '重试', onPressed: _refresh),
        ],
      );
    }

    if (_items.isEmpty) {
      final filtered = _filter != const ComicFilter();
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
        children: <Widget>[
          Icon(filtered ? Icons.filter_alt_off_outlined : Icons.auto_stories_outlined,
              size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text(
            filtered ? '当前筛选条件下没有书' : '这个书架还是空的',
            style: TextStyle(fontSize: 15, color: c.ink),
          ),
          const SizedBox(height: 8),
          Text(
            filtered ? '放宽一下条件，或去搜索页按书名找。' : '去网页端上传几本书，回来下拉刷新。',
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.6),
          ),
        ],
      );
    }

    return CustomScrollView(
      controller: _scroll,
      slivers: <Widget>[
        // 有筛选条件时不显示：继续阅读里是全库的书，跟筛选结果混在一起会让人以为筛漏了
        if (!_onlineMode && _continue.isNotEmpty && _filter == const ComicFilter())
          SliverToBoxAdapter(
            child: _ContinueRow(
              items: _continue,
              headers: _headers,
              onSeeAll: () => context.push('/continue'),
            ),
          ),
        // 原型 P2：「浏览书库」在「继续阅读」下面，不在顶部
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SectionTitle(
                '浏览书库',
                key: _libStripKey,
                fontSize: 13,
                action: '展开全部 ›',
                onAction: () => _openLibrarySheet(fromStrip: true),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
              ),
              LibraryStrip(
                libraries: _libs,
                selectedIds: _libIds,
                onPick: _pickLibrary,
                onToggle: _toggleLibrary,
                allCount: _total,
                counts: _libCounts,
                onlineSelected: _onlineMode,
                onlineCount: _onlineCount,
                onToggleOnline: _toggleOnline,
              ),
            ],
          ),
        ),
        if (_listView)
          SliverPadding(
            padding: const EdgeInsets.only(top: 4),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final comic = _items[index];
                  return ComicRow(
                    comic: comic,
                    headers: _headers,
                    onTap: () => _openComic(comic),
                  );
                },
                childCount: _items.length,
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            sliver: SliverGrid(
              // 不写死列数：按「单张卡片最宽 132dp」反推列数。
              // 手机竖屏仍是 3 列（≈115dp），平板竖屏 6 列、横屏 9 列，
              // 转屏时自动重排，不需要另外判断设备类型。
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.54,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final comic = _items[index];
                  return ComicTile(
                    comic: comic,
                    headers: _headers,
                    onTap: () => _openComic(comic),
                  );
                },
                childCount: _items.length,
              ),
            ),
          ),
        SliverToBoxAdapter(child: _ListFooter(loading: _loadingMore, hasMore: _hasMore, total: _total)),
      ],
    );
  }

  Future<void> _openComic(ComicBrief comic) async {
    // 系列折叠视图里，同系列合成一条，点它进 P15 系列详情
    if (comic.isSeries) {
      await context.push('/series/${Uri.encodeComponent(comic.seriesId)}');
      if (mounted) _onResume();
      return;
    }
    await context.push(
      '/comic/${Uri.encodeComponent(comic.id)}',
      extra: comic,
    );
    if (mounted) _onResume();
  }
}

/// 生效中的筛选条件条：只在真有收窄条件时出现，每个胶囊点一下就地取消。
/// 类型（漫画 / 小说）不在这里放快捷芯片 —— 原型把它并进了「浏览书库」，
/// 需要按类型收窄时走筛选页（P3）。
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.filter, required this.onChanged});

  final ComicFilter filter;
  final ValueChanged<ComicFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
        children: <Widget>[
          // 从详情页带过来的收窄条件，一眼能看出「为什么只剩这几本」
          if (filter.hasScope) _ScopeChip(
            label: filter.scopeLabel!,
            onClear: () => onChanged(filter.clearScope()),
            colors: c,
          ),
          if (filter.kind != ComicKind.all)
            _Chip(
              label: filter.kind.label,
              active: true,
              onTap: () => onChanged(filter.copyWith(kind: ComicKind.all)),
              colors: c,
            ),
          if (filter.favoritesOnly)
            _Chip(
              label: '只看收藏',
              icon: Icons.favorite,
              active: true,
              onTap: () => onChanged(filter.copyWith(favoritesOnly: false)),
              colors: c,
            ),
          if (filter.status != null)
            _Chip(
              label: filter.status!.label,
              active: true,
              onTap: () => onChanged(filter.copyWith(status: null)),
              colors: c,
            ),
        ],
      ),
    );
  }
}

/// 收窄条件的胶囊：颜色跟主色走，末尾一个 ✕ 清掉
class _ScopeChip extends StatelessWidget {
  const _ScopeChip({required this.label, required this.onClear, required this.colors});

  final String label;
  final VoidCallback onClear;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return GestureDetector(
      onTap: onClear,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.accentWash,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.accent.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.accent),
            ),
            const SizedBox(width: 4),
            Icon(Icons.close, size: 14, color: c.accent),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.active,
    required this.onTap,
    required this.colors,
    this.icon,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final AppColors colors;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.accent : c.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: active ? c.accent : c.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: 13, color: active ? const Color(0xFFFFFFFF) : c.sub),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? const Color(0xFFFFFFFF) : c.sub,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.items, required this.headers, required this.onSeeAll});

  final List<ComicBrief> items;
  final Map<String, String> headers;
  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          '继续阅读',
          action: '全部 ›',
          onAction: onSeeAll,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 9),
        ),
        // 原型 .hcard：86 宽、封面 2:3、标题单行 11.5
        SizedBox(
          height: 154,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, i) => _ContinueCard(comic: items[i], headers: headers),
          ),
        ),
      ],
    );
  }
}

/// 继续阅读小卡：封面右上角「当前/总数」，底部进度条，下面只有一行标题。
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.comic, required this.headers});

  final ComicBrief comic;
  final Map<String, String> headers;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = api == null
        ? ''
        : (comic.coverUrl.isNotEmpty ? api.absolute(comic.coverUrl) : api.thumbnailUrl(comic.id));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _resume(context),
      child: SizedBox(
        width: 86,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (coverUrl.isEmpty)
                    Container(
                      decoration: BoxDecoration(
                        color: c.line.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(11),
                      ),
                    )
                  else
                    CoverImage(url: coverUrl, headers: headers, radius: 11),
                  if (comic.isNovel)
                    const Positioned(left: 4, top: 4, child: CoverBadge(label: '小说')),
                  if (_pageLabel.isNotEmpty)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0x8C0F1115),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _pageLabel,
                          style: const TextStyle(fontSize: 9.5, height: 1.1, color: Colors.white),
                        ),
                      ),
                    ),
                  if (comic.progress > 0.001)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(11)),
                        // 86 宽的小卡：4dp、不要把手、最小可见 8dp
                        child: CoverProgressBar(
                          progress: comic.progress,
                          height: 4,
                          showThumb: false,
                          minVisible: 8,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              comic.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.ink),
            ),
          ],
        ),
      ),
    );
  }

  /// 点继续阅读直接进阅读器（原型 P2 的 hcard 就是 go('p8') / go('p9')）
  Future<void> _resume(BuildContext context) async {
    if (comic.isNovel) {
      await context.push(
        '/read-novel/${Uri.encodeComponent(comic.id)}'
        '?title=${Uri.encodeComponent(comic.title)}'
        '&chapter=${comic.lastReadPage ?? 0}'
        '&ratio=${(comic.positionRatio ?? 0).toStringAsFixed(4)}',
      );
      return;
    }
    await context.push(
      '/read/${Uri.encodeComponent(comic.id)}'
      '?title=${Uri.encodeComponent(comic.title)}'
      '&page=${comic.lastReadPage ?? 0}',
    );
  }

  /// 「24/180」：小说按章节，漫画按页
  String get _pageLabel {
    final total = comic.isNovel ? (comic.chapterCount ?? 0) : (comic.pageCount ?? 0);
    if (total <= 0) return '';
    final current = (comic.lastReadPage ?? 0) + 1;
    return '$current/$total';
  }
}

class _ListFooter extends StatelessWidget {
  const _ListFooter({required this.loading, required this.hasMore, required this.total});

  final bool loading;
  final bool hasMore;
  final int total;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      child: Center(
        child: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(
                hasMore ? '加载更多…' : (total > 0 ? '已全部加载 · 共 $total 本' : ''),
                style: TextStyle(fontSize: 12, color: c.sub),
              ),
      ),
    );
  }
}
