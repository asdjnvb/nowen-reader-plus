import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/back_exit.dart';
import '../../core/session_scope.dart';
import '../../core/ui_prefs.dart';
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

  /// 顶栏高度（不含状态栏）。上滑时整条滑出屏幕，下滑或回到顶部时滑回。
  static const double _barHeight = 64;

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
    UiPrefs.onlineEnabled.addListener(_onOnlinePrefChanged);
    // 返回键优先撤销多选模式，而不是退出 App
    BackInterceptor.register(this, _consumeBack);
  }

  bool _consumeBack() {
    if (!_selecting) return false;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    return true;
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

  Future<void> _loadContinue() async {
    if (_onlineMode || _filter != const ComicFilter()) return;
    try {
      final list = await SessionScope.of(context).api
          .continueReading(limit: 10);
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
        directoryPath: _dirPath.isEmpty ? null : _dirPath,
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
    setState(() {
      _dirPath = path;
      _dirExpandCats = false;
    });
    _loadDirs(path);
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

  /// 面包屑行右侧的展开键：分类横排一次只看得到两三张，点开换成多行全看全
  Widget _dirExpandButton(AppColors c) {
    final on = _dirExpandCats;
    return GestureDetector(
      onTap: () => setState(() => _dirExpandCats = !on),
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(left: 2, right: 9),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              on ? Icons.unfold_less_rounded : Icons.unfold_more_rounded,
              size: 12,
              color: on ? c.accentDeep : c.sub,
            ),
            const SizedBox(width: 3),
            Text(
              on ? '收起' : '全部分类',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: on ? c.accentDeep : c.sub,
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

  /// 顶栏（原 Scaffold.appBar 的内容）：书库名 + 副标题 + 四个图标。
  /// 做成浮层是为了能整条滑走，用 AppBar 的话高度占位收不回去。
  Widget _buildTopBar(AppColors c, double statusTop) {
    if (_selecting) return _buildSelectionBar(c, statusTop);
    return Container(
      height: statusTop + _barHeight,
      padding: EdgeInsets.only(top: statusTop),
      color: c.bg,
      child: Row(
        children: <Widget>[
          const SizedBox(width: 16),
          Expanded(
            child: GestureDetector(
              key: _libTitleKey,
              behavior: HitTestBehavior.opaque,
              onTap: () => _openLibrarySheet(),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          _libName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(Icons.expand_more, size: 20, color: c.sub),
                    ],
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
            ),
          ),
          // 后端有推荐接口（GET /api/recommendations），顶栏放个入口
          IconButton(
            tooltip: '推荐',
            onPressed: () => context.push('/recommend'),
            icon: Icon(Icons.auto_awesome_outlined, size: 20, color: c.sub),
          ),
          // 原型 P2 顶栏第一个图标（i-shelf）。这里放的是**合集**，
          // 不是系列：合集 = 网页端手动编排的书单，系列 = 同一部作品的各卷。
          IconButton(
            tooltip: '合集',
            onPressed: () => context.push('/collections'),
            icon: Icon(
              Icons.collections_bookmark_outlined,
              size: 20,
              color: c.sub,
            ),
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
              if (_filter.kind != ComicKind.all ||
                  _filter.status != null ||
                  _filter.hasScope)
                Positioned(
                  right: 8,
                  top: 10,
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
          const SizedBox(width: 2),
        ],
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
        padding: EdgeInsets.fromLTRB(24, 48 + topInset, 24, 24),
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
        padding: EdgeInsets.fromLTRB(24, 56 + topInset, 24, 24),
        children: <Widget>[
          Icon(
            filtered
                ? Icons.filter_alt_off_outlined
                : Icons.auto_stories_outlined,
            size: 34,
            color: c.sub,
          ),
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
          // 有筛选条件时不显示：继续阅读里是全库的书，跟筛选结果混在一起会让人以为筛漏了
          if (!_onlineMode &&
              _continue.isNotEmpty &&
              _filter == const ComicFilter())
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
                  action: '展开全部',
                  onAction: () => _openLibrarySheet(fromStrip: true),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                ),
                // 在线功能总开关关掉后，书库条里不再出「在线小说」芯片
                ValueListenableBuilder<bool>(
                  valueListenable: UiPrefs.onlineEnabled,
                  builder: (context, online, _) => LibraryStrip(
                    libraries: _libs,
                    selectedIds: _libIds,
                    onPick: _pickLibrary,
                    onToggle: _toggleLibrary,
                    allCount: _total,
                    counts: _libCounts,
                    onlineSelected: online && _onlineMode,
                    onlineCount: _onlineCount,
                    onToggleOnline: online ? _toggleOnline : null,
                  ),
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
  });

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
            itemBuilder: (context, i) =>
                _ContinueCard(comic: items[i], headers: headers),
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
        : (comic.coverUrl.isNotEmpty
              ? api.absolute(comic.coverUrl)
              : api.thumbnailUrl(comic.id));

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
                  : CoverImage(
                      url: coverUrl,
                      headers: headers,
                      radius: 6,
                    ),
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
                        Icon(
                          Icons.chevron_right,
                          size: 13,
                          color: c.muted,
                        ),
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
