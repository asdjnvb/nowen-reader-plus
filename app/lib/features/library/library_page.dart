import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/back_exit.dart';
import '../../core/haptics.dart';
import '../../core/session_scope.dart';
import '../../core/site_branding.dart';
import '../../core/ui_prefs.dart';
import '../../core/theme.dart';
import '../../widgets/comic_row.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/cover.dart';
import '../../widgets/directory_picker_dialog.dart';
import '../../widgets/cover_progress.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/library_strip.dart';
import '../../widgets/move_to_library_dialog.dart';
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

  /// 顶栏高度（不含状态栏）。上滑时整条滑出屏幕，下滑或回到顶部时滑回。
  static const double _barHeight = 52;

  bool _barHidden = false;
  double _lastPx = 0;

  /// 多选模式：长按封面进入，支持点选 / 滑动选择 / 全选后批量删除、收藏
  bool _selecting = false;
  final Set<String> _selected = <String>{};

  /// 多选滑动选择时按 id 反查卡片的矩形，只有可见项在树里
  final Map<String, GlobalKey> _tileKeys = <String, GlobalKey>{};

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

  /// 目录分类筛选：当前选中的目录（书库相对路径）和它的名字。
  /// 只有「作品深度 ≥ 2」的书库才有分类层，选完目录就按它过滤网格。
  String _dirPath = '';

  /// 当前这一层的分类节点、面包屑、最深可选层，以及目录数据属于哪个库
  List<LibraryDirectoryNode> _dirNodes = const <LibraryDirectoryNode>[];
  List<LibraryBreadcrumb> _dirCrumbs = const <LibraryBreadcrumb>[];
  String _dirLibId = '';
  bool _dirLoading = false;
  int _dirSeq = 0;

  /// 分类卡是否展开成多行：横排一次只看得到两三张，展开后一屏看全
  bool _dirExpandCats = false;

  /// 「选择书库」浮层的锚点：「浏览书库 · 展开全部」右对齐展开。
  final GlobalKey _libStripKey = GlobalKey();

  /// 顶栏书库类型下拉的锚点：浮层贴着这个按钮下方展开
  final GlobalKey _kindAnchorKey = GlobalKey();

  /// 排序浮窗锚点：贴着排序图标下方展开（不用底部弹窗）。
  final GlobalKey _sortAnchorKey = GlobalKey();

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
    UiPrefs.onlineEnabled.addListener(_onOnlinePrefChanged);
    // 返回键优先撤销多选模式，而不是退出 App
    // 作用域 0 = 首页页签：只有当前激活在首页时才会被 HomeShell 询问
    BackInterceptor.register(this, _consumeBack, scope: 0);
  }

  bool _consumeBack() {
    if (_selecting) {
      setState(() {
        _selecting = false;
        _selected.clear();
      });
      return true;
    }
    // 在目录分类里下钻过子目录时，返回键先回上级目录，而不是提示退出 App
    if (_dirPath.isNotEmpty) {
      _dirGoUp();
      return true;
    }
    return false;
  }

  /// 在设置里把「在线功能」关掉时，如果正停在线模式就退回本地书架，
  /// 否则会卡在一个入口已经消失的状态里
  void _onOnlinePrefChanged() {
    if (UiPrefs.onlineEnabled.value || !_onlineMode) return;
    setState(() => _onlineMode = false);
    _fetch(reset: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      // 只读上次「同步数据」存下的品牌缓存，不主动请求后端
      unawaited(SiteBrandingStore.loadCached());
      _refresh();
    }
  }

  @override
  void dispose() {
    BackInterceptor.unregister(this);
    UiPrefs.onlineEnabled.removeListener(_onOnlinePrefChanged);
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;

    // 顶栏跟随滚动方向：往上滑（看后面的书）就收起，往下滑就露出来；
    // 离顶部很近时无条件展开，避免回顶后顶栏还藏着。
    final delta = pos.pixels - _lastPx;
    _lastPx = pos.pixels;
    if (pos.pixels <= 24) {
      if (_barHidden) setState(() => _barHidden = false);
    } else if (delta > 8 && !_barHidden) {
      setState(() => _barHidden = true);
    } else if (delta < -8 && _barHidden) {
      setState(() => _barHidden = false);
    }

    // 距底部 600px 就开始拉下一页，避免用户看到「白一下再出图」
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      if (_hasMore && !_loadingMore && !_loading && _error == null) {
        _fetch(reset: false);
      }
    }
  }

  Future<void> _refresh() async {
    // 下拉刷新时把顶栏带回来，否则刷完还藏着头顶空一块
    if (_barHidden) setState(() => _barHidden = false);
    // 站点名称 / 图标只在「设置 → 站点设置 → 同步数据」里手动拉取，
    // 首页下拉刷新不再请求它们，避免重复占用资源
    await Future.wait(<Future<void>>[
      _loadLibraries(),
      _fetch(reset: true),
      _loadContinue(),
    ]);
    // 在线计数单独拉：失败不影响主列表
    _loadOnlineCount();
  }

  // ---------------------------------------------------------------- 多选

  void _enterSelection(String id) {
    Haptics.medium();
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(id);
    });
  }

  void _toggleSelect(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
      // 全部取消后自动退出，省得留一条空的操作栏
      if (_selected.isEmpty) _selecting = false;
    });
  }

  void _exitSelection() {
    if (!_selecting) return;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _selectAll() {
    setState(() {
      if (_selected.length == _items.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(_items.map((e) => e.id));
      }
    });
  }

  /// 多选模式下手指滑过哪张就选哪张。
  ///
  /// 用 [Listener] 而不是手势识别器：它不参与手势竞争，所以一边滚动一边选
  /// 不会打架。卡片矩形靠 [_tileKeys] 反查，只有当前可见的卡片在树里，
  /// 滚出屏幕的自然不会误选。
  void _onPointerMove(PointerMoveEvent e) {
    if (!_selecting) return;
    for (final entry in _tileKeys.entries) {
      if (_selected.contains(entry.key)) continue;
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final local = box.globalToLocal(e.position);
      if (local.dx < 0 || local.dy < 0) continue;
      if (local.dx > box.size.width || local.dy > box.size.height) continue;
      setState(() => _selected.add(entry.key));
      break;
    }
  }

  /// 删除确认。返回 null = 取消；false = 只删记录；true = 连文件一起删。
  Future<bool?> _askDelete(int count) {
    var withFiles = false;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('删除 $count 本'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                '删除后书架里不再显示，这个操作不能撤销。',
                style: TextStyle(fontSize: 13, height: 1.6),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                value: withFiles,
                onChanged: (v) => setLocal(() => withFiles = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                title: const Text('同时删除磁盘文件', style: TextStyle(fontSize: 13)),
                subtitle: const Text(
                  '勾选后源文件也会被删掉，无法恢复',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, withFiles),
              child: const Text(
                '删除',
                style: TextStyle(color: Color(0xFFE5484D)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteSelected() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _selected.isEmpty) return;
    final ids = _selected.toList(growable: false);
    final withFiles = await _askDelete(ids.length);
    if (withFiles == null || !mounted) return;
    try {
      final n = await api.batchDelete(ids, deleteFiles: withFiles);
      if (!mounted) return;
      _exitSelection();
      _toast('已删除 $n 本${withFiles ? '（含源文件）' : ''}');
      await _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  Future<void> _favoriteSelected() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _selected.isEmpty) return;
    try {
      await api.batchFavorite(_selected.toList(growable: false), true);
      if (!mounted) return;
      final n = _selected.length;
      _exitSelection();
      _toast('已收藏 $n 本');
      await _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  /// 批量转移书库：拉可写书库，排除选中项所在的源库，确认后整批转移。
  Future<void> _moveSelectedToLibrary() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _selected.isEmpty) return;
    final ids = _selected.toList(growable: false);
    // 在线书不能转移
    if (ids.any((id) => id.startsWith('online:'))) {
      _toast('在线书籍不能转移到书库');
      return;
    }
    // 选中项所在的源库集合（用 ComicBrief.libraryId，列表接口同样带）
    final sourceIds = <String>{
      for (final item in _items)
        if (_selected.contains(item.id) && item.libraryId.isNotEmpty)
          item.libraryId,
    };
    List<LibraryInfo> libs;
    try {
      libs = await api.libraries();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('读取书库失败：${e.message}');
      return;
    }
    if (!mounted) return;
    final targets = <LibraryRef>[
      for (final l in libs)
        if (!sourceIds.contains(l.id) && l.canManage && !l.locked && l.enabled)
          LibraryRef(id: l.id, name: l.name, typeLabel: l.typeLabel),
    ];
    if (targets.isEmpty) {
      _toast('没有可转移到的书库');
      return;
    }
    final choice = await showMoveToLibraryDialog(
      context,
      title: '转移书库',
      libraries: targets,
      count: ids.length,
    );
    if (choice == null || !mounted) return;
    try {
      final result = await api.moveComicsToLibrary(
        ids,
        choice.libraryId,
        conflictStrategy: choice.conflictStrategy,
      );
      if (!mounted) return;
      _exitSelection();
      final parts = <String>['已转移 ${result.count} 本'];
      if (result.skippedCount > 0) parts.add('跳过 ${result.skippedCount} 本');
      _toast('${parts.join('，')}到「${choice.libraryName}」');
      await _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.isUnauthorized ? '登录已过期，请重新登录' : '转移失败：${e.message}');
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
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
        _libIds = _libIds
            .where((id) => list.any((l) => l.id == id))
            .toList(growable: false);
      });
      _loadLibraryCounts(api, list);
      // 书库列表变了（可能刚把某个库调成多层），目录分类要跟着重读
      final dirLib = _dirLibrary;
      if (dirLib != null && _dirLibId != dirLib.id) {
        _loadDirs(_dirPath);
      } else if (dirLib == null && _dirLibId.isNotEmpty) {
        _resetDirs(reload: false);
      }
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
    await Future.wait(
      list.map((l) async {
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
      }),
    );
    if (!mounted || seq != _countSeq) return;
    setState(() => _libCounts = counts);
  }

  /// 除「类型（全部 / 漫画 / 小说）」与排序外没有别的筛选条件。
  /// 类型切换不再把继续阅读藏掉；只有指定书库 / 收藏 / 标签 / 阅读状态等
  /// 收窄条件生效时才让位，免得和筛选结果混在一起让人以为筛漏了。
  bool get _onlyKindFilter =>
      !_filter.favoritesOnly &&
      _filter.status == null &&
      _filter.tags.isEmpty &&
      _filter.category == null &&
      _filter.author == null &&
      _filter.publisher == null &&
      _filter.libraryIds.isEmpty;

  Future<void> _loadContinue() async {
    if (_onlineMode || !_onlyKindFilter) return;
    try {
      final list = await SessionScope.of(context).api
          .continueReading(limit: 10);
      if (!mounted) return;
      setState(() => _continue = list);
    } on ApiException {
      // 继续阅读只是锦上添花，失败了不影响主列表
    }
  }

  /// 继续阅读长按：贴着被按住的卡片弹出浮动菜单（查看详情 / 删除阅读记录）
  Future<void> _showContinueActions(ComicBrief comic, Rect anchor) async {
    await showFloatingPopover<void>(
      context,
      anchor: anchor,
      width: 208,
      builder: (view, close, maxHeight) {
        final c = view.colors;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        comic.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        comic.isSeries ? '继续阅读 · 系列' : '继续阅读',
                        style: TextStyle(fontSize: 10.5, color: c.sub),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 0.6, color: c.line),
                _ContinueAction(
                  icon: Icons.info_outline_rounded,
                  label: '查看详情',
                  onTap: () {
                    close(null);
                    unawaited(_openComicDetail(comic));
                  },
                ),
                _ContinueAction(
                  icon: Icons.delete_outline_rounded,
                  label: '删除阅读记录',
                  color: const Color(0xFFE5484D),
                  onTap: () {
                    close(null);
                    unawaited(_deleteContinueRecord(comic));
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openComicDetail(ComicBrief comic) async {
    if (comic.isSeries) {
      await context.push('/series/${Uri.encodeComponent(comic.seriesId)}');
      if (mounted) _onResume();
      return;
    }
    await context.push('/comic/${Uri.encodeComponent(comic.id)}', extra: comic);
    if (mounted) _onResume();
  }

  Future<void> _deleteContinueRecord(ComicBrief comic) async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除阅读记录'),
        content: Text(
          comic.isSeries
              ? '将删除《${comic.title}》整个系列的阅读记录与进度，书架里的书不受影响。'
              : '将删除《${comic.title}》的阅读记录与进度，书架里的书不受影响。',
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    try {
      if (comic.isSeries) {
        // 系列折叠卡：逐卷清掉有进度的那几本
        final detail = await api.seriesDetail(comic.seriesId);
        final ids = detail.volumes
            .where((v) => v.comic.hasProgress)
            .map((v) => v.comic.id)
            .toList(growable: false);
        for (final id in ids) {
          await api.deleteReadingHistory(id);
        }
      } else {
        await api.deleteReadingHistory(comic.id);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      _toast(e.message);
      return;
    } catch (_) {
      if (!mounted) return;
      _toast('删除失败，稍后再试');
      return;
    }
    if (!mounted) return;
    setState(() {
      _continue = _continue
          .where((item) => item.id != comic.id)
          .toList(growable: false);
    });
    _toast('已删除阅读记录');
  }

  Future<void> _fetch({
    required bool reset,
    bool silent = false,
    int? upToPage,
  }) async {
    final session = SessionScope.of(context);
    final seq = ++_seq;
    final targetPage = reset ? 1 : _page + 1;
    final endPage = upToPage ?? targetPage;

    if (!silent) {
      setState(() {
        if (reset) {
          _loading = true;
          _error = null;
        } else {
          _loadingMore = true;
        }
      });
    }

    try {
      final api = session.api;
      // 在线书架是独立的一张表：不能带 libraryIds（那会把在线书全滤掉），
      // 也不走 seriesView（在线书没有系列结构）。其余筛选条件沿用。
      final fetchFilter = _onlineMode
          ? _filter.copyWith(libraryIds: const <String>[])
          : _filter;
      final headers = await api.cookieHeaders();

      // 静默刷新返回书架时，按已加载页数把 1..N 页重新拉一遍，
      // 列表条数不变，滚动位置才不会被截断回顶部
      final collected = <ComicBrief>[];
      ComicPage? last;
      var loadedPage = targetPage;
      for (var p = targetPage; p <= endPage; p++) {
        final r = await api.comics(
          page: p,
          pageSize: 30,
          filter: fetchFilter,
          // 书架按系列折叠：同系列合成一条，点进去才是单卷
          seriesView: !_onlineMode,
          contentTypeOverride: _onlineMode ? 'online' : null,
          directoryPath: _dirPath.isEmpty ? null : _dirPath,
        );
        if (!mounted || seq != _seq) return;
        last = r;
        loadedPage = p;
        collected.addAll(r.items);
        if (!r.hasMore || r.items.isEmpty) break;
      }
      if (last == null) return;
      final result = last;

      // 按 id 去重：翻页时后端数据有新增会导致同一条出现在两页
      final merged = <String, ComicBrief>{};
      if (!reset) {
        for (final c in _items) {
          merged[c.id] = c;
        }
      }
      for (final c in collected) {
        merged[c.id] = c;
      }

      setState(() {
        _items = merged.values.toList(growable: false);
        _total = result.total;
        _page = loadedPage;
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
      // 静默刷新失败就保持原列表，别把已展示的书换成错误页
      if (silent) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      if (silent) return;
      setState(() {
        _error = '加载失败：$e';
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  /// 独立排序入口：贴着排序图标展开的单选浮窗（不用底部弹窗）。
  Future<void> _pickSort() async {
    final picked = await showAnchorPopover<PopoverPick<ComicSort>>(
      context,
      anchor: _sortAnchorKey,
      align: PopoverAlign.right,
      width: 208,
      gap: 6,
      builder: (view, close, maxHeight) {
        final c = view.colors;
        final accent = c.dark ? c.accentLight : c.accent;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '排序方式',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: c.muted,
                      ),
                    ),
                  ),
                ),
                for (final sort in ComicSort.values)
                  InkWell(
                    onTap: () => close(PopoverPick<ComicSort>(sort)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              sort.label,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: _filter.sort == sort
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: _filter.sort == sort ? accent : c.ink,
                              ),
                            ),
                          ),
                          if (_filter.sort == sort)
                            Icon(Icons.check_rounded, size: 20, color: accent)
                          else
                            const SizedBox(width: 20),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted || picked.value == _filter.sort) return;
    _applyFilter(_filter.copyWith(sort: picked.value));
  }

  void _applyFilter(ComicFilter next) {
    if (next == _filter) return;
    // 类型（筛选页也能改）可能和已选书库不兼容：把不匹配的书库去掉，
    // 否则会出现「漫画 + 小说库」这种必然为空的组合；在线小说只属于小说。
    final allowed = _libsForKind(next.kind).map((l) => l.id).toSet();
    final kept = next.libraryIds
        .where(allowed.contains)
        .toList(growable: false);
    if (kept.length != next.libraryIds.length) {
      next = next.copyWith(libraryIds: kept);
    }
    final libsChanged = !_sameLibs(kept, _libIds);
    final exitOnline = _onlineMode && next.kind == ComicKind.comic;
    setState(() {
      _filter = next;
      if (libsChanged) _libIds = kept;
      if (exitOnline) _onlineMode = false;
    });
    if (libsChanged) _resetDirs();
    _fetch(reset: true);
    // 类型分布和书库芯片都得跟着新条件重算，否则数字互相打架
    final api = SessionScope.of(context).apiOrNull;
    if (api != null && _libs.isNotEmpty) _loadLibraryCounts(api, _libs);
    if (_onlyKindFilter) _loadContinue();
  }

  /// 从详情页返回后，进度和收藏可能变了，静默对一次。
  /// 不能整页 reset：那会清空列表、掉回第一页、滚动位置被截到顶部。
  /// 静默刷新不会卸载列表，ScrollPosition 自己保留偏移，不要再手动 jumpTo：
  /// 原先挂在网络请求之后的跳转会把你滑动后的位置拽回原处。
  Future<void> _onResume() async {
    final pages = _page < 1 ? 1 : _page;
    await _fetch(reset: true, silent: true, upToPage: pages);
    await _loadContinue();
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
    // 换书库时目录筛选一定失效（路径是相对某个书库的），重新读根目录
    _resetDirs();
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
    _resetDirs();
    // filter 本身没变，_applyFilter 会被相等判断挡掉，这里直接走加载链路
    _fetch(reset: true);
    _loadOnlineCount();
  }

  /// 芯片「全部」= 清空选择
  void _pickLibrary(String? id) =>
      _setLibraries(id == null ? const <String>[] : <String>[id]);

  /// 书库类型是否与当前类型切换兼容。混合库 / 未标注类型都算兼容，
  /// 这样历史书库不会因为 type 缺失被藏掉。
  static bool _libFitsKind(LibraryInfo lib, ComicKind kind) {
    final t = lib.type.toLowerCase();
    if (kind == ComicKind.comic) return t != 'novel';
    if (kind == ComicKind.novel) return t != 'comic';
    return true;
  }

  List<LibraryInfo> _libsForKind(ComicKind kind) {
    if (kind == ComicKind.all) return _libs;
    return _libs.where((l) => _libFitsKind(l, kind)).toList(growable: false);
  }

  /// 顶栏「全部 / 漫画 / 小说」切换：改 filter.kind，同时把下面「浏览书库」
  /// 里不再匹配当前类型的书库选择清掉，避免出现「选了小说库却看漫画」的空结果。
  void _setKind(ComicKind kind) {
    if (kind == _filter.kind) return;
    final visible = _libsForKind(kind);
    final allowed = visible.map((l) => l.id).toSet();
    final kept = _libIds.where(allowed.contains).toList(growable: false);
    final libsChanged = !_sameLibs(kept, _libIds);
    final exitOnline = _onlineMode && kind == ComicKind.comic;
    setState(() {
      _libIds = kept;
      if (exitOnline) _onlineMode = false;
    });
    if (libsChanged || exitOnline) _resetDirs();
    _applyFilter(_filter.copyWith(kind: kind, libraryIds: kept));
    if (exitOnline) _loadOnlineCount();
    _loadContinue();
  }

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

  /// 只选了一个书库、且它是多层结构（作品深度 ≥ 2）时，才谈得上目录分类。
  /// 单层书库每个子目录就是一部作品，没有分类层，不显示这一条。
  LibraryInfo? get _dirLibrary {
    if (_onlineMode || _libIds.length != 1) return null;
    for (final l in _libs) {
      if (l.id != _libIds.first) continue;
      if (l.isCalibre || l.seriesDepth <= 1) return null;
      return l;
    }
    return null;
  }

  /// 读某一层的目录分类（parent 为空就是书库根）。后端把前
  /// `seriesDepth - 1` 层目录当虚拟分类返回，节点自带作品数和封面。
  Future<void> _loadDirs(String parent) async {
    final lib = _dirLibrary;
    if (lib == null) return;
    final seq = ++_dirSeq;
    setState(() => _dirLoading = true);
    try {
      final api = SessionScope.of(context).api;
      final page = await api.libraryDirectories(lib.id, parent: parent);
      if (!mounted || seq != _dirSeq) return;
      setState(() {
        _dirLibId = lib.id;
        _dirPath = parent;
        _dirNodes = page.directories;
        _dirCrumbs = page.breadcrumbs;
        _dirLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != _dirSeq) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _dirLoading = false;
        _dirNodes = const <LibraryDirectoryNode>[];
      });
    }
  }

  /// 书库 / 在线模式切换后目录筛选一定失效，清干净再按需重读根目录
  void _resetDirs({bool reload = true}) {
    _dirPath = '';
    _dirExpandCats = false;
    _dirNodes = const <LibraryDirectoryNode>[];
    _dirCrumbs = const <LibraryBreadcrumb>[];
    _dirLibId = '';
    if (reload && _dirLibrary != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _dirLibrary != null) _loadDirs('');
      });
    }
  }

  /// 点分类卡：下钻一层（或到作品层），网格跟着按这个目录过滤
  void _pickDirNode(LibraryDirectoryNode node) {
    setState(() {
      _dirPath = node.path;
      _dirExpandCats = false;
    });
    _loadDirs(node.path);
    _fetch(reset: true);
  }

  /// 点面包屑：回到某一级，`null` = 全部作品
  void _jumpDir(LibraryBreadcrumb? crumb) {
    final path = crumb?.path ?? '';
    if (path == _dirPath) return;
    Haptics.tap();
    setState(() {
      _dirPath = path;
      _dirExpandCats = false;
    });
    _loadDirs(path);
    _fetch(reset: true);
  }

  /// 返回键在目录分类里往上退一级。面包屑含当前目录自身，
  /// 上一级 = 倒数第二段；只剩一级就回「全部作品」根。
  void _dirGoUp() {
    final crumbs = _dirCrumbs;
    if (crumbs.length <= 1) {
      _jumpDir(null);
    } else {
      _jumpDir(crumbs[crumbs.length - 2]);
    }
  }

  /// 打开目录分类弹窗，选一层后按路径原地筛选书架。
  Future<void> _openDirectoryPicker() async {
    final lib = _dirLibrary;
    final api = SessionScope.of(context).apiOrNull;
    if (lib == null || api == null) return;
    final picked = await showDirectoryPicker(
      context: context,
      api: api,
      libraryId: lib.id,
      libraryName: lib.name,
      initialPath: _dirPath,
      initialCrumbs: _dirCrumbs,
    );
    if (picked == null || !mounted) return;
    if (picked.path == _dirPath) return;
    setState(() {
      _dirPath = picked.path;
      _dirExpandCats = false;
    });
    _loadDirs(picked.path);
    _fetch(reset: true);
  }

  /// 书库页上的「目录分类」卡：面包屑一行 + 当前层的分类卡横排
  Widget _dirSection(AppColors c) {
    final crumbs = _dirCrumbs;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            height: 26,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(left: 9),
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        margin: const EdgeInsets.only(right: 7),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.accentWash,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.account_tree_outlined,
                              size: 11,
                              color: c.accentDeep,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              '目录分类',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.accentDeep,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _dirCrumb(c, '全部作品', null),
                      for (final b in crumbs) ...<Widget>[
                        Icon(Icons.chevron_right, size: 13, color: c.muted),
                        _dirCrumb(c, b.name, b),
                      ],
                    ],
                  ),
                ),
                if (_dirNodes.isNotEmpty) _dirExpandButton(c),
              ],
            ),
          ),
          if (_dirLoading)
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: SizedBox(
                height: 2,
                child: LinearProgressIndicator(minHeight: 2),
              ),
            )
          else if (_dirNodes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            if (_dirExpandCats)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final w = (box.maxWidth - 8) / 2;
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final n in _dirNodes)
                          _DirNodeCard(
                            node: n,
                            colors: c,
                            headers: _headers,
                            coverUrl: _absCover(n),
                            width: w,
                            onTap: () => _pickDirNode(n),
                          ),
                      ],
                    );
                  },
                ),
              )
            else
              SizedBox(
                height: 70,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  itemCount: _dirNodes.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => _DirNodeCard(
                    node: _dirNodes[i],
                    colors: c,
                    headers: _headers,
                    coverUrl: _absCover(_dirNodes[i]),
                    onTap: () => _pickDirNode(_dirNodes[i]),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// 目录节点的封面是 `/api/...` 相对路径，必须拼成完整地址再交给图片控件
  String _absCover(LibraryDirectoryNode node) {
    if (node.coverUrl.isEmpty) return '';
    return SessionScope.of(context).api.absolute(node.coverUrl);
  }

  /// 面包屑行右侧的「全部分类」键：点开目录分类弹窗（搜索/排序/无限加载）
  Widget _dirExpandButton(AppColors c) {
    return GestureDetector(
      onTap: _openDirectoryPicker,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(left: 2, right: 9),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.grid_view_rounded, size: 12, color: c.sub),
            const SizedBox(width: 3),
            Text(
              '全部分类',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: c.sub,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dirCrumb(AppColors c, String label, LibraryBreadcrumb? crumb) {
    final path = crumb?.path ?? '';
    final active = path == _dirPath;
    return GestureDetector(
      onTap: active ? null : () => _jumpDir(crumb),
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        margin: const EdgeInsets.only(right: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? c.accentWash : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? c.accentDeep : c.text2,
          ),
        ),
      ),
    );
  }

  /// 从「浏览书库 · 展开全部」点开：浮层贴那一行右对齐展开，
  /// 只列当前类型（全部 / 漫画 / 小说）下的书库。
  Future<void> _openLibrarySheet() async {
    final visible = _libsForKind(_filter.kind);
    if (visible.isEmpty) return;
    final picked = await showLibrarySheet(
      context,
      anchor: _libStripKey,
      align: PopoverAlign.right,
      libraries: visible,
      selectedIds: _libIds,
      counts: _libCounts,
      onlineSelected: _onlineMode,
      onlineCount: _onlineCount,
      onToggleOnline:
          UiPrefs.onlineEnabled.value && _filter.kind != ComicKind.comic
          ? _toggleOnline
          : null,
      onManage: _manageLibraries,
      onChanged: _setLibraries,
    );
    if (picked == null) return;
    _pickLibrary(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    final statusTop = MediaQuery.of(context).padding.top;
    final hasFilterBar =
        _filter.hasScope || _filter.favoritesOnly || _filter.status != null;

    return Scaffold(
      body: Stack(
        children: <Widget>[
          RefreshIndicator(
            onRefresh: _refresh,
            color: c.accent,
            child: Column(
              children: <Widget>[
                // 筛选条不在滚动区里，所以它自己让出顶栏高度；
                // 让了之后下面的列表就不用再让一次。
                if (hasFilterBar)
                  Padding(
                    padding: EdgeInsets.only(top: _topInset),
                    child: _FilterBar(filter: _filter, onChanged: _applyFilter),
                  ),
                Expanded(child: _buildContent(c, hasFilterBar ? 0 : _topInset)),
              ],
            ),
          ),
          // 顶栏浮在内容上：往上滑整条滑出屏幕，往下滑或回到顶部再滑回来。
          // 内容顶部留的这块空白在 sliver 里，会跟着一起滚走，所以顶栏收起后
          // 列表自然补到状态栏下面，不会留一条空带。
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            top: _barHidden ? -(statusTop + _barHeight) : 0,
            left: 0,
            right: 0,
            child: _buildTopBar(c, statusTop),
          ),
          // 多选操作栏贴底（在底部导航之上），有它时列表底部要让出高度
          if (_selecting)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildSelectionActions(c),
            ),
        ],
      ),
    );
  }

  /// 多选模式顶栏：关闭 + 已选数量 + 全选
  Widget _buildSelectionBar(AppColors c, double statusTop) {
    final all = _items.isNotEmpty && _selected.length == _items.length;
    return Container(
      height: statusTop + _barHeight,
      padding: EdgeInsets.only(top: statusTop),
      color: c.bg,
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: '退出多选',
            onPressed: _exitSelection,
            icon: Icon(Icons.close_rounded, size: 20, color: c.sub),
          ),
          Expanded(
            child: Text(
              '已选 ${_selected.length} 本',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
          ),
          TextButton(
            onPressed: _selectAll,
            child: Text(
              all ? '取消全选' : '全选',
              style: TextStyle(fontSize: 13, color: c.accent),
            ),
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }

  /// 多选操作栏：收藏 / 删除
  Widget _buildSelectionActions(AppColors c) {
    final empty = _selected.isEmpty;
    return Container(
      padding: EdgeInsets.only(
        top: 8,
        bottom: 8 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _SelectionAction(
              icon: Icons.favorite_border,
              label: '收藏',
              colors: c,
              onTap: empty ? null : _favoriteSelected,
            ),
          ),
          Expanded(
            child: _SelectionAction(
              icon: Icons.drive_file_move_outlined,
              label: '转移书库',
              colors: c,
              onTap: empty ? null : _moveSelectedToLibrary,
            ),
          ),
          Expanded(
            child: _SelectionAction(
              icon: Icons.delete_outline,
              label: '删除',
              colors: c,
              danger: true,
              onTap: empty ? null : _deleteSelected,
            ),
          ),
        ],
      ),
    );
  }

  /// 顶栏：单行。左侧站点图标 + 两行文字（上：站点名称，下：当前书库类型），
  /// 右侧推荐 / 合集 / 收藏 / 视图 / 排序 / 筛选；整条随滚动滑走。
  Widget _buildTopBar(AppColors c, double statusTop) {
    if (_selecting) return _buildSelectionBar(c, statusTop);
    final kind = _filter.kind;
    final accent = c.dark ? c.accentLight : c.accent;
    final kindCount = switch (kind) {
      ComicKind.all => _allCountForSwitch,
      ComicKind.comic => _onlineMode ? 0 : _comicTotal,
      ComicKind.novel => _onlineMode ? _total : _novelTotal,
    };
    return Container(
      height: statusTop + _barHeight,
      padding: EdgeInsets.only(top: statusTop),
      color: c.bg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 1, 4, 2),
        child: Row(
          children: <Widget>[
            // 站点品牌：只读全局缓存（由「站点设置 → 同步数据」手动写入），
            // 首页自己不发任何站点设置请求
            ValueListenableBuilder<SiteBrandingData>(
              valueListenable: SiteBrandingStore.current,
              builder: (context, brand, _) =>
                  _SiteMark(icon: brand.icon, size: 32),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // 上半：站点名称（上次手动同步存下的 siteName）
                  ValueListenableBuilder<SiteBrandingData>(
                    valueListenable: SiteBrandingStore.current,
                    builder: (context, brand, _) => Text(
                      brand.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        height: 1.2,
                        color: c.ink,
                      ),
                    ),
                  ),
                  const SizedBox(height: 1),
                  // 下半：当前类型，点击展开「全部 / 漫画 / 小说」下拉
                  GestureDetector(
                    key: _kindAnchorKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: _openKindMenu,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        right: 10,
                        top: 2,
                        bottom: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            kind.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.15,
                              color: accent,
                            ),
                          ),
                          if (kindCount != null) ...<Widget>[
                            const SizedBox(width: 4),
                            Text(
                              '$kindCount',
                              style: TextStyle(
                                fontSize: 11,
                                height: 1.15,
                                color: c.muted,
                              ),
                            ),
                          ],
                          const SizedBox(width: 1),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 16,
                            color: accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 收藏移回顶栏
            _barAction(
              c,
              icon: _filter.favoritesOnly
                  ? Icons.favorite
                  : Icons.favorite_border,
              tooltip: _filter.favoritesOnly ? '取消收藏筛选' : '只看收藏',
              color: _filter.favoritesOnly ? const Color(0xFFF43F5E) : null,
              onTap: () => _applyFilter(
                _filter.copyWith(favoritesOnly: !_filter.favoritesOnly),
              ),
            ),
            // 后端有推荐接口（GET /api/recommendations）
            _barAction(
              c,
              icon: Icons.auto_awesome_outlined,
              tooltip: '推荐',
              onTap: () => context.push('/recommend'),
            ),
            // 合集 = 网页端手动编排的书单（不是系列）
            _barAction(
              c,
              icon: Icons.collections_bookmark_outlined,
              tooltip: '合集',
              onTap: () => context.push('/collections'),
            ),
            _barAction(
              c,
              icon: _listView
                  ? Icons.grid_view_rounded
                  : Icons.view_list_rounded,
              tooltip: _listView ? '切换为网格' : '切换为列表',
              onTap: () => setState(() => _listView = !_listView),
            ),
            // 排序（从筛选页分离出来）：独立入口
            _barAction(
              c,
              icon: Icons.swap_vert_rounded,
              tooltip: '排序 · ${_filter.sort.label}',
              onTap: _pickSort,
              dot: !_filter.isDefaultSort,
              anchorKey: _sortAnchorKey,
            ),
            // 筛选：页面式，选完把条件带回来
            _barAction(
              c,
              icon: Icons.tune_rounded,
              tooltip: '筛选',
              onTap: () async {
                final next = await context.push<ComicFilter>(
                  '/filter',
                  extra: _filter,
                );
                if (next != null && mounted) _applyFilter(next);
              },
              dot:
                  _filter.favoritesOnly ||
                  _filter.status != null ||
                  _filter.hasScope,
            ),
          ],
        ),
      ),
    );
  }

  /// 类型下拉菜单：贴着「当前类型」文字展开，
  /// 只保留 全部 / 漫画 / 小说（收藏已移回顶栏图标）。
  Future<void> _openKindMenu() async {
    final picked = await showAnchorPopover<PopoverPick<ComicKind>>(
      context,
      anchor: _kindAnchorKey,
      align: PopoverAlign.left,
      width: 212,
      gap: 6,
      builder: (view, close, maxHeight) {
        final c = view.colors;
        final accent = c.dark ? c.accentLight : c.accent;
        final counts = <ComicKind, int?>{
          ComicKind.all: _allCountForSwitch,
          ComicKind.comic: _onlineMode ? 0 : _comicTotal,
          ComicKind.novel: _onlineMode ? _total : _novelTotal,
        };
        final icons = <ComicKind, IconData>{
          ComicKind.all: Icons.grid_view_rounded,
          ComicKind.comic: Icons.photo_library_outlined,
          ComicKind.novel: Icons.menu_book_rounded,
        };

        Widget item(ComicKind kind) {
          final selected = _filter.kind == kind;
          final count = counts[kind];
          return InkWell(
            onTap: () => close(PopoverPick<ComicKind>(kind)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: <Widget>[
                  Icon(icons[kind], size: 22, color: selected ? accent : c.sub),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Text(
                      kind.label,
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected ? accent : c.ink,
                      ),
                    ),
                  ),
                  if (count != null) ...<Widget>[
                    Text(
                      '$count',
                      style: TextStyle(fontSize: 12.5, color: c.muted),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (selected)
                    Icon(Icons.check_rounded, size: 21, color: accent)
                  else
                    const SizedBox(width: 21),
                ],
              ),
            ),
          );
        }

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final kind in ComicKind.values) item(kind),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    _setKind(picked.value);
  }

  /// 顶栏小图标按钮：统一 38×38 点击区，比 Material 默认 40/48 更紧凑
  Widget _barAction(
    AppColors c, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color? color,
    bool dot = false,
    GlobalKey? anchorKey,
  }) {
    return SizedBox(
      key: anchorKey,
      width: 38,
      height: 38,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          IconButton(
            tooltip: tooltip,
            onPressed: onTap,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(38, 38),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: Icon(icon, size: 21, color: color ?? c.sub),
          ),
          if (dot)
            Positioned(
              right: 6,
              top: 5,
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.accent,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    );
  }

  int? get _allCountForSwitch {
    if (_onlineMode) return _total;
    final comics = _comicTotal;
    final novels = _novelTotal;
    if (comics != null && novels != null) return comics + novels;
    if (_filter.kind == ComicKind.all) return _total;
    return null;
  }

  /// 类型切换分段上的计数（全部 / 漫画 / 小说），失败就静默放弃，不影响主列表。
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

  /// 顶栏占位高度（含状态栏）。内容首屏要给浮层顶栏让位，
  /// 这块留白放在 sliver 里，滚动时会跟着一起走掉。
  double get _topInset => MediaQuery.of(context).padding.top + _barHeight;

  Widget _buildContent(AppColors c, double topInset) {
    // 首屏才铺满转圈；切书库/改筛选时旧内容先留着，只在顶部挂一条细进度，
    // 否则每点一下书库芯片就整屏空白闪一下。
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    if (_error != null && _items.isEmpty) {
      return ListView(
        padding: EdgeInsets.only(top: topInset),
        children: <Widget>[
          EmptyState(
            icon: Icons.cloud_off_rounded,
            title: '书架没加载出来',
            message: _error!,
            error: true,
            action: Column(
              children: <Widget>[
                PrimaryButton(label: '重试', onPressed: _refresh),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () => context.push('/offline'),
                  icon: const Icon(Icons.offline_pin_outlined, size: 18),
                  label: const Text('进入离线书架'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_items.isEmpty) {
      final filtered = _filter != const ComicFilter();
      return ListView(
        padding: EdgeInsets.only(top: topInset),
        children: <Widget>[
          EmptyState(
            icon: filtered
                ? Icons.filter_alt_off_outlined
                : Icons.auto_stories_outlined,
            title: filtered ? '当前筛选条件下没有书' : '这个书架还是空的',
            message: filtered ? '放宽一下条件，或去搜索页按书名找。' : '去网页端上传几本书，回来下拉刷新。',
          ),
        ],
      );
    }

    return Listener(
      // 多选时手指划过即选中；Listener 不抢手势，滚动照常
      onPointerMove: _selecting ? _onPointerMove : null,
      child: CustomScrollView(
        controller: _scroll,
        slivers: <Widget>[
          // 浮层顶栏的让位块：随滚动一起走，顶栏收起后列表补到状态栏下
          SliverToBoxAdapter(child: SizedBox(height: topInset)),
          if (_loading)
            SliverToBoxAdapter(
              child: LinearProgressIndicator(
                minHeight: 2,
                backgroundColor: Colors.transparent,
                color: c.accentLight,
              ),
            ),
          // 类型切到漫画 / 小说也照常显示；只有加了收窄条件才让位
          if (!_onlineMode && _continue.isNotEmpty && _onlyKindFilter)
            SliverToBoxAdapter(
              child: _ContinueRow(
                items: _continue,
                headers: _headers,
                onSeeAll: () => context.push('/continue'),
                onLongPress: _showContinueActions,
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
                  action: '展开全部',
                  onAction: _openLibrarySheet,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                ),
                // 在线功能总开关关掉后，书库条里不再出「在线小说」芯片；
                // 书库列表跟着顶栏类型切换（漫画下不显示小说库与在线小说）
                ValueListenableBuilder<bool>(
                  valueListenable: UiPrefs.onlineEnabled,
                  builder: (context, online, _) {
                    final visible = _libsForKind(_filter.kind);
                    return LibraryStrip(
                      libraries: visible,
                      selectedIds: _libIds,
                      onPick: _pickLibrary,
                      onToggle: _toggleLibrary,
                      allCount: _total,
                      counts: _libCounts,
                      onlineSelected: online && _onlineMode,
                      onlineCount: _onlineCount,
                      onToggleOnline: online && _filter.kind != ComicKind.comic
                          ? _toggleOnline
                          : null,
                    );
                  },
                ),
                // 目录分类只对「作品深度 ≥ 2」的单库视图有意义
                if (_dirLibrary != null) _dirSection(c),
              ],
            ),
          ),

          if (_listView)
            SliverPadding(
              padding: const EdgeInsets.only(top: 4),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  final comic = _items[index];
                  return KeyedSubtree(
                    key: _tileKeys.putIfAbsent(comic.id, () => GlobalKey()),
                    child: ComicRow(
                      comic: comic,
                      headers: _headers,
                      selecting: _selecting,
                      selected: _selected.contains(comic.id),
                      onTap: () => _selecting
                          ? _toggleSelect(comic.id)
                          : _openComic(comic),
                      onLongPress: () => _enterSelection(comic.id),
                    ),
                  );
                }, childCount: _items.length),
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
                delegate: SliverChildBuilderDelegate((context, index) {
                  final comic = _items[index];
                  return KeyedSubtree(
                    key: _tileKeys.putIfAbsent(comic.id, () => GlobalKey()),
                    child: ComicTile(
                      comic: comic,
                      headers: _headers,
                      selecting: _selecting,
                      selected: _selected.contains(comic.id),
                      onTap: () => _selecting
                          ? _toggleSelect(comic.id)
                          : _openComic(comic),
                      onLongPress: () => _enterSelection(comic.id),
                    ),
                  );
                }, childCount: _items.length),
              ),
            ),
          SliverToBoxAdapter(
            child: _ListFooter(
              loading: _loadingMore,
              hasMore: _hasMore,
              total: _total,
            ),
          ),
          // 多选操作栏是浮层，列表底部让出它的高度
          if (_selecting)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 64 + MediaQuery.of(context).padding.bottom,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openComic(ComicBrief comic) async {
    // 系列折叠视图里，同系列合成一条，点它进 P15 系列详情
    if (comic.isSeries) {
      await context.push('/series/${Uri.encodeComponent(comic.seriesId)}');
      if (mounted) _onResume();
      return;
    }
    await context.push('/comic/${Uri.encodeComponent(comic.id)}', extra: comic);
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
    final scope = filter.scopeLabel;
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
        children: <Widget>[
          // 从详情页带过来的分类/作者/原作收窄条件。
          // 这里不能用 hasScope 判断：它把 tags 也算进去，而 scopeLabel 不覆盖标签，
          // 用 scopeLabel! 会在「只按标签筛选」时抛空断言，整页白屏。
          if (scope != null)
            _ScopeChip(
              label: scope,
              // 只清分类/作者/原作，保留标签
              onClear: () => onChanged(
                filter.withScope(category: null, author: null, publisher: null),
              ),
              colors: c,
            ),
          // 标签单独一条，点掉只清标签
          if (filter.tags.isNotEmpty)
            _ScopeChip(
              label: filter.tagLabel ?? '标签',
              onClear: () => onChanged(filter.withTags(const <String>[])),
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
  const _ScopeChip({
    required this.label,
    required this.onClear,
    required this.colors,
  });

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
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: c.accent.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: c.accent,
              ),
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
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: active ? c.accent : c.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(
                  icon,
                  size: 13,
                  color: active ? const Color(0xFFFFFFFF) : c.sub,
                ),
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
  const _ContinueRow({
    required this.items,
    required this.headers,
    required this.onSeeAll,
    required this.onLongPress,
  });

  final List<ComicBrief> items;
  final Map<String, String> headers;
  final VoidCallback onSeeAll;
  final void Function(ComicBrief comic, Rect anchor) onLongPress;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          '继续阅读',
          action: '全部',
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
            itemBuilder: (context, i) => _ContinueCard(
              comic: items[i],
              headers: headers,
              onLongPress: (rect) => onLongPress(items[i], rect),
            ),
          ),
        ),
      ],
    );
  }
}

/// 继续阅读小卡：封面右上角「当前/总数」，底部进度条，下面只有一行标题。
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.comic,
    required this.headers,
    this.onLongPress,
  });

  final ComicBrief comic;
  final Map<String, String> headers;
  final ValueChanged<Rect>? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = api == null
        ? ''
        : (comic.coverUrl.isNotEmpty
              ? api.absolute(comic.coverUrl)
              : api.thumbnailUrl(comic.id));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _resume(context),
      onLongPress: onLongPress == null
          ? null
          : () {
              final box = context.findRenderObject() as RenderBox?;
              if (box == null || !box.hasSize) return;
              onLongPress!(box.localToGlobal(Offset.zero) & box.size);
            },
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
                        borderRadius: BorderRadius.circular(8),
                      ),
                    )
                  else
                    CoverImage(url: coverUrl, headers: headers, radius: 11),
                  if (comic.isNovel)
                    const Positioned(
                      left: 4,
                      top: 4,
                      child: CoverBadge(label: '小说'),
                    ),
                  if (_pageLabel.isNotEmpty)
                    Positioned(
                      right: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x8C0F1115),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _pageLabel,
                          style: const TextStyle(
                            fontSize: 9.5,
                            height: 1.1,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  if (comic.progress > 0.001)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(8),
                        ),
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
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: c.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 点继续阅读：系列卡进系列详情（跟书架一致），单本直接进阅读器
  Future<void> _resume(BuildContext context) async {
    if (comic.isSeries) {
      await context.push('/series/${Uri.encodeComponent(comic.seriesId)}');
      return;
    }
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
    final total = comic.isNovel
        ? (comic.chapterCount ?? 0)
        : (comic.pageCount ?? 0);
    if (total <= 0) return '';
    final current = (comic.lastReadPage ?? 0) + 1;
    return '$current/$total';
  }
}

/// 继续阅读长按弹层里的一行操作
class _ContinueAction extends StatelessWidget {
  const _ContinueAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = color ?? c.ink;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 17, color: color ?? c.sub),
            const SizedBox(width: 10),
            Text(label, style: TextStyle(fontSize: 13.5, color: fg)),
          ],
        ),
      ),
    );
  }
}

class _ListFooter extends StatelessWidget {
  const _ListFooter({
    required this.loading,
    required this.hasMore,
    required this.total,
  });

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

/// 多选操作栏里的单个按钮：图标 + 文字，禁用时整体变灰。
class _SelectionAction extends StatelessWidget {
  const _SelectionAction({
    required this.icon,
    required this.label,
    required this.colors,
    this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final AppColors colors;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final color = !enabled
        ? colors.muted
        : (danger ? const Color(0xFFE5484D) : colors.ink);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 21, color: color),
            const SizedBox(height: 3),
            Text(label, style: TextStyle(fontSize: 11.5, color: color)),
          ],
        ),
      ),
    );
  }
}

/// 目录分类的一张卡：封面 + 名字 + 「N 部作品」，有下级时右侧带箭头。
/// 版式对齐网页端 / 原作 App 的同名视图。
class _DirNodeCard extends StatelessWidget {
  const _DirNodeCard({
    required this.node,
    required this.colors,
    required this.headers,
    required this.coverUrl,
    this.width,
    required this.onTap,
  });

  final LibraryDirectoryNode node;
  final AppColors colors;
  final Map<String, String> headers;

  /// 已拼好的完整封面地址（后端给的是 `/api/...` 相对路径）
  final String coverUrl;

  /// 横排时是固定宽度；多行展开时由外层算出列宽传进来
  final double? width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: width ?? 156,
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 38,
              height: 54,
              child: coverUrl.isEmpty
                  ? Container(
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Icon(
                        Icons.folder_outlined,
                        size: 16,
                        color: c.muted,
                      ),
                    )
                  : CoverImage(url: coverUrl, headers: headers, radius: 6),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    node.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          '${node.workCount} 部作品',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.5, color: c.sub),
                        ),
                      ),
                      if (node.hasChildren)
                        Icon(Icons.chevron_right, size: 13, color: c.muted),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶栏站点图标：后端站点设置配了自定义图标就显示它，
/// 没配或解码失败时回退到内置 App 图标（叠放书页 + 书签）。
class _SiteMark extends StatelessWidget {
  const _SiteMark({required this.icon, this.size = 32});

  final Uint8List? icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bytes = icon;
    if (bytes == null || bytes.isEmpty) return _AppMark(size: size);
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.3),
        child: Image.memory(
          bytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _AppMark(size: size),
        ),
      ),
    );
  }
}

/// 内置品牌图标：延续 App 图标的「叠放书页 + 书签」造型，
/// 用主题品牌渐变做底，深色 / 浅色及换主色时自动跟随。
class _AppMark extends StatelessWidget {
  const _AppMark({this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(size * 0.3);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: c.brandGradient,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: c.accent.withValues(alpha: c.dark ? 0.42 : 0.28),
            blurRadius: 9,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned(
              left: -size * 0.28,
              top: -size * 0.34,
              child: Container(
                width: size * 0.92,
                height: size * 0.92,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.16),
                ),
              ),
            ),
            Transform.translate(
              offset: Offset(-size * 0.055, size * 0.035),
              child: Transform.rotate(
                angle: -0.22,
                child: Container(
                  width: size * 0.31,
                  height: size * 0.43,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(size * 0.055),
                  ),
                ),
              ),
            ),
            Transform.translate(
              offset: Offset(size * 0.03, -size * 0.005),
              child: Transform.rotate(
                angle: 0.08,
                child: Container(
                  width: size * 0.35,
                  height: size * 0.47,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(size * 0.055),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              top: size * 0.16,
              right: size * 0.265,
              child: CustomPaint(
                size: Size(size * 0.095, size * 0.2),
                painter: _RibbonPainter(
                  color: c.dark ? c.accentWash : c.accentDeep,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RibbonPainter extends CustomPainter {
  const _RibbonPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..isAntiAlias = true;
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h)
      ..lineTo(w / 2, h * 0.72)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(_RibbonPainter oldDelegate) => oldDelegate.color != color;
}
