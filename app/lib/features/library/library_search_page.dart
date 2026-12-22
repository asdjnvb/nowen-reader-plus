import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api.dart';
import '../../core/back_exit.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../core/ui_prefs.dart';
import '../../widgets/comic_row.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/popover.dart';
import 'comic_download_view.dart';
import 'online_search_view.dart';
import '../../widgets/ui.dart';

/// 搜索页（原型 P4「本地」）。
///
/// 结构和原型一一对应：
/// 顶栏「搜索」+ 视图切换 → 本地/在线分段 → 搜索卡 → 筛选胶囊条
/// （分类 / 原作 / 标签 / 状态 / 排序 + 全部筛选）→「找到 N 本」→ 三列网格。
///
/// 数据仍然只打 `GET /api/comics?search=`，和书架同一个接口；
/// 分面（分类 / 原作 / 标签）来自 `/api/categories`、`/api/publishers`、`/api/tags`。
/// 空关键词但有筛选条件时也会出结果 —— 这里不做「必须输入才能搜」的限制。
class LibrarySearchPage extends StatefulWidget {
  const LibrarySearchPage({super.key, this.initialDownload = false});

  /// 从设置「漫画下载」入口进来：直接停在漫画下载分段
  final bool initialDownload;

  @override
  State<LibrarySearchPage> createState() => _LibrarySearchPageState();
}

class _LibrarySearchPageState extends State<LibrarySearchPage> {
  static const String _kHistory = 'search.history';
  static const String _kQuery = 'search.query';
  static const String _kFilter = 'search.filter';
  static const int _historyMax = 12;

  final TextEditingController _ctrl = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode();

  Timer? _debounce;
  int _seq = 0;

  /// 原型 P4 / P5 的「本地 / 在线」分段。在线走 [OnlineSearchView]，它自己
  /// 管流式搜索的全部状态，搜索框在父页、通过 key 调它的 `search()`。
  bool _online = false;

  /// 第三个分段：内置漫画源（哔咔 / 禁漫）搜索下载，与在线书源无关。
  late bool _download = widget.initialDownload;
  final GlobalKey<ComicDownloadViewState> _downloadView =
      GlobalKey<ComicDownloadViewState>();

  final GlobalKey<OnlineSearchViewState> _onlineView =
      GlobalKey<OnlineSearchViewState>();

  /// 顶栏的网格 / 列表切换
  bool _listView = false;

  String _query = '';
  ComicFilter _filter = const ComicFilter();

  List<String> _history = const <String>[];
  List<FacetItem> _cats = FacetItem.empty;
  List<FacetItem> _pubs = FacetItem.empty;
  List<FacetItem> _tags = FacetItem.empty;
  bool _facetsLoading = true;

  List<ComicBrief> _items = const <ComicBrief>[];
  int _total = 0;
  int _page = 1;
  bool _hasMore = false;

  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  Map<String, String> _headers = const <String, String>{};

  /// 有任何一个条件（关键词 / 筛选 / 排序）才发请求，否则出「最近搜索」引导页
  bool get _active =>
      _query.isNotEmpty ||
      _filter.kind != ComicKind.all ||
      _filter.favoritesOnly ||
      _filter.status != null ||
      _filter.hasScope ||
      _filter.hasLibrary ||
      !_filter.isDefaultSort;

  /// 全部筛选里还有「类型 / 书库」这类不在胶囊条上的条件
  bool get _hasHiddenFilter =>
      _filter.kind != ComicKind.all || _filter.hasLibrary;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    UiPrefs.onlineEnabled.addListener(_onOnlinePrefChanged);
    // 返回键先收起键盘，而不是退出 App
    // 作用域 1 = 搜索页签：切到别的页签后不再悄悄吞返回键
    BackInterceptor.register(this, _consumeBack, scope: 1);
    // SessionScope 是 InheritedWidget，initState 里取不到 api
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadFacets();
      _loadHistory();
    });
  }

  bool _consumeBack() {
    if (_focus.hasFocus) {
      _focus.unfocus();
      return true;
    }
    return false;
  }

  /// 设置里关掉在线书库后，只隐藏「在线」分段并退回本地；
  /// 「本地 / 漫画下载」分段条保留（漫画下载独立于在线开关）。
  void _onOnlinePrefChanged() {
    if (!mounted) return;
    setState(() {
      if (!UiPrefs.onlineEnabled.value) _online = false;
    });
  }

  @override
  void dispose() {
    BackInterceptor.unregister(this);
    UiPrefs.onlineEnabled.removeListener(_onOnlinePrefChanged);
    _debounce?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      if (_hasMore && !_loadingMore && !_loading && _error == null) {
        _fetch(reset: false);
      }
    }
  }

  // ---------------------------------------------------------------- 历史

  Future<void> _loadHistory() async {
    final sp = await SharedPreferences.getInstance();
    if (!mounted) return;
    final history = sp.getStringList(_kHistory) ?? const <String>[];
    final savedQuery = sp.getString(_kQuery) ?? '';
    ComicFilter? savedFilter;
    final rawFilter = sp.getString(_kFilter);
    if (rawFilter != null && rawFilter.isNotEmpty) {
      try {
        final map = jsonDecode(rawFilter);
        if (map is Map<String, dynamic>) savedFilter = _filterFromMap(map);
      } catch (_) {
        // 旧版本 / 脏数据忽略，从默认筛选开始
      }
    }
    final f = savedFilter;
    setState(() {
      _history = history;
      if (savedQuery.isNotEmpty) {
        _query = savedQuery;
        _ctrl.text = savedQuery;
      }
      if (f != null) _filter = f;
    });
    // 上次停在有条件的搜索状态：进来直接恢复结果，不用重新输一遍
    if (_active && !_online && !_download) _fetch(reset: true);
  }

  /// 把当前搜索词与筛选条件落盘，下次进搜索页自动恢复
  Future<void> _persistState() async {
    final sp = await SharedPreferences.getInstance();
    if (_query.isEmpty) {
      await sp.remove(_kQuery);
    } else {
      await sp.setString(_kQuery, _query);
    }
    if (_filter == const ComicFilter()) {
      await sp.remove(_kFilter);
    } else {
      await sp.setString(_kFilter, jsonEncode(_filterToMap(_filter)));
    }
  }

  static Map<String, dynamic> _filterToMap(ComicFilter f) => <String, dynamic>{
    'kind': f.kind.name,
    'favoritesOnly': f.favoritesOnly,
    'status': f.status?.value,
    'sort': f.sort.name,
    'tags': f.tags,
    'tagNames': f.tagNames,
    'category': f.category,
    'author': f.author,
    'publisher': f.publisher,
    'scopeName': f.scopeName,
    'libraryIds': f.libraryIds,
  };

  static ComicFilter _filterFromMap(Map<String, dynamic> m) {
    final kind = ComicKind.values.firstWhere(
      (e) => e.name == m['kind'],
      orElse: () => ComicKind.all,
    );
    final sort = ComicSort.values.firstWhere(
      (e) => e.name == m['sort'],
      orElse: () => ComicSort.addedAt,
    );
    List<String> strs(Object? raw) => raw is List
        ? raw.whereType<String>().toList(growable: false)
        : const <String>[];
    return ComicFilter(
      kind: kind,
      favoritesOnly: m['favoritesOnly'] == true,
      status: ReadingStatus.fromValue(m['status'] as String?),
      sort: sort,
      tags: strs(m['tags']),
      tagNames: strs(m['tagNames']),
      category: m['category'] as String?,
      author: m['author'] as String?,
      publisher: m['publisher'] as String?,
      scopeName: m['scopeName'] as String?,
      libraryIds: strs(m['libraryIds']),
    );
  }

  Future<void> _remember(String raw) async {
    final q = raw.trim();
    if (q.isEmpty) return;
    final next = <String>[
      q,
      ..._history.where((e) => e != q),
    ].take(_historyMax).toList(growable: false);
    if (mounted) setState(() => _history = next);
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList(_kHistory, next);
  }

  Future<void> _clearHistory() async {
    setState(() => _history = const <String>[]);
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_kHistory);
  }

  // ---------------------------------------------------------------- 分面

  Future<void> _loadFacets() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    try {
      final res = await Future.wait(<Future<Object>>[
        api.categories(),
        api.publishers(),
        api.tags(),
      ]);
      if (!mounted) return;
      setState(() {
        _cats = res[0] as List<FacetItem>;
        _pubs = res[1] as List<FacetItem>;
        _tags = res[2] as List<FacetItem>;
        _facetsLoading = false;
      });
    } on ApiException {
      if (!mounted) return;
      setState(() => _facetsLoading = false);
    }
  }

  // ---------------------------------------------------------------- 查询

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      final q = value.trim();
      if (q == _query) return;
      setState(() => _query = q);
      _persistState();
      _reload();
    });
  }

  void _submit(String value) {
    _debounce?.cancel();
    final q = value.trim();
    setState(() => _query = q);
    if (q.isNotEmpty) _remember(q);
    _persistState();
    _focus.unfocus();
    if (_download) {
      // 漫画源是「按下才搜」：源站慢，且禁漫 PID / 链接不适合边打字边搜
      _downloadView.currentState?.search(q);
      return;
    }
    _reload();
  }

  void _applyFilter(ComicFilter next) {
    if (next == _filter) return;
    setState(() => _filter = next);
    _persistState();
    _reload();
  }

  /// 条件全空时回到引导页，否则重新查第一页
  void _reload() {
    if (_active) {
      _fetch(reset: true);
      return;
    }
    setState(() {
      _items = const <ComicBrief>[];
      _total = 0;
      _hasMore = false;
      _error = null;
      _loading = false;
      _loadingMore = false;
    });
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
      final result = await api.comics(
        page: targetPage,
        pageSize: 30,
        search: _query,
        filter: _filter,
      );
      final headers = await api.cookieHeaders();
      if (!mounted || seq != _seq) return;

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
        _error = '搜索失败：$e';
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _openComic(ComicBrief comic) async {
    if (_query.isNotEmpty) _remember(_query);
    await context.push('/comic/${Uri.encodeComponent(comic.id)}', extra: comic);
  }

  // ---------------------------------------------------------------- 筛选浮层

  /// 每个胶囊挂一个锚点，浮层按它的位置贴出来（原型里那些 ▾ 就是这个意思）
  final GlobalKey _catKey = GlobalKey();
  final GlobalKey _pubKey = GlobalKey();
  final GlobalKey _tagKey = GlobalKey();
  final GlobalKey _statusKey = GlobalKey();
  final GlobalKey _sortKey = GlobalKey();

  Future<void> _pickCategory() async {
    final picked = await showAnchorPopover<PopoverPick<FacetItem?>>(
      context,
      anchor: _catKey,
      builder: (_, close, h) => _FacetPopover(
        items: _cats,
        selectedKeys: <String>[if (_filter.category != null) _filter.category!],
        noun: '分类',
        maxHeight: h,
        emptyHint: _facetsLoading ? '正在读取分类…' : '这本书库还没有分类',
        onPick: (f) => close(PopoverPick<FacetItem?>(f)),
      ),
    );
    if (picked == null || !mounted) return;
    final f = picked.value;
    _applyFilter(_filter.withScope(category: f?.key, name: f?.name));
  }

  Future<void> _pickPublisher() async {
    final picked = await showAnchorPopover<PopoverPick<FacetItem?>>(
      context,
      anchor: _pubKey,
      width: 268,
      builder: (_, close, h) => _FacetPopover(
        items: _pubs,
        selectedKeys: <String>[
          if (_filter.publisher != null) _filter.publisher!,
        ],
        noun: '原作',
        searchable: true,
        maxHeight: h,
        emptyHint: _facetsLoading ? '正在读取原作…' : '这本书库还没有原作信息',
        onPick: (f) => close(PopoverPick<FacetItem?>(f)),
      ),
    );
    if (picked == null || !mounted) return;
    final f = picked.value;
    _applyFilter(_filter.withScope(publisher: f?.key, name: f?.name));
  }

  /// 标签多选：浮层不关，每勾一个就即时收窄（后端 `tags=a,b` 是 AND 语义），
  /// 底下结果能直接看到变化，点空白处关掉即可。
  Future<void> _pickTag() async {
    await showAnchorPopover<void>(
      context,
      anchor: _tagKey,
      width: 280,
      builder: (_, close, h) => _FacetPopover(
        items: _tags,
        selectedKeys: _filter.tags,
        noun: '标签',
        multi: true,
        searchable: true,
        maxHeight: h,
        emptyHint: _facetsLoading ? '正在读取标签…' : '这本书库还没有标签',
        onMultiChanged: (picked) => _applyFilter(
          _filter.withTags(picked.map((f) => f.name).toList(growable: false)),
        ),
        onDone: () => close(null),
      ),
    );
  }

  Future<void> _pickStatus() async {
    final current = _filter.favoritesOnly
        ? 'fav'
        : (_filter.status?.value ?? '');
    final picked = await showAnchorPopover<PopoverPick<String>>(
      context,
      anchor: _statusKey,
      width: 210,
      builder: (_, close, h) => _ChoicePopover(
        current: current,
        maxHeight: h,
        options: const <_Opt>[
          _Opt('', '不限', '不按状态筛'),
          _Opt('fav', '仅收藏', '加了收藏标记的书'),
          _Opt('want', '未读', '还没打开过'),
          _Opt('reading', '在读', '读过但没读完'),
          _Opt('finished', '已读', '已经读完'),
        ],
        onPick: (v) => close(PopoverPick<String>(v)),
      ),
    );
    if (picked == null || !mounted) return;
    final v = picked.value;
    if (v == 'fav') {
      _applyFilter(_filter.copyWith(favoritesOnly: true, status: null));
    } else {
      _applyFilter(
        _filter.copyWith(
          favoritesOnly: false,
          status: v.isEmpty ? null : ReadingStatus.fromValue(v),
        ),
      );
    }
  }

  Future<void> _pickSort() async {
    final picked = await showAnchorPopover<PopoverPick<String>>(
      context,
      anchor: _sortKey,
      width: 200,
      builder: (_, close, h) => _ChoicePopover(
        current: _filter.sort.field,
        maxHeight: h,
        options: <_Opt>[
          for (final s in ComicSort.values) _Opt(s.field, s.label, ''),
        ],
        onPick: (v) => close(PopoverPick<String>(v)),
      ),
    );
    if (picked == null || !mounted) return;
    final v = picked.value;
    final sort = ComicSort.values.firstWhere(
      (s) => s.field == v,
      orElse: () => ComicSort.addedAt,
    );
    _applyFilter(_filter.copyWith(sort: sort));
  }

  Future<void> _openFilterPage() async {
    final next = await context.push<ComicFilter>('/filter', extra: _filter);
    if (next != null && mounted) _applyFilter(next);
  }

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // 在线书库总开关只管 Legado 在线书源；漫画下载是独立接口，不受它影响。
    // 分段条始终显示（本地 / 漫画下载常驻，在线分段跟随开关），
    // 这样关掉在线功能后仍然能切到漫画下载。
    final onlineOn = UiPrefs.onlineEnabled.value;
    final showOnline = onlineOn && _online && !_download;
    final showDownload = _download;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text(
          '搜索',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: _listView ? '切换为网格' : '切换为列表',
            onPressed: () => setState(() => _listView = !_listView),
            icon: Icon(
              _listView ? Icons.grid_view_rounded : Icons.view_list_rounded,
              size: 20,
              color: c.sub,
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _segmented(c, onlineOn),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: showDownload
                ? _comicDownloadSearchCard(c)
                : showOnline
                ? _onlineSearchCard(c)
                : _searchCard(c),
          ),
          if (!showOnline && !showDownload) ...<Widget>[
            _filterPills(c),
            if (_loading && _items.isNotEmpty)
              LinearProgressIndicator(
                minHeight: 2,
                backgroundColor: Colors.transparent,
                color: c.accentLight,
              ),
          ],
          Expanded(
            child: showDownload
                ? ComicDownloadView(
                    key: _downloadView,
                    onQueryPicked: (word) {
                      _ctrl.text = word;
                      setState(() {});
                    },
                  )
                : showOnline
                ? OnlineSearchView(
                    key: _onlineView,
                    onQueryPicked: (word) {
                      _ctrl.text = word;
                      setState(() {});
                    },
                  )
                : _results(c),
          ),
        ],
      ),
    );
  }

  void _switchTab(int tab) {
    if (tab == 0 && !_online && !_download) return;
    if (tab == 1 && _online && !_download) return;
    if (tab == 2 && _download) return;
    _focus.unfocus();
    _debounce?.cancel();
    setState(() {
      _online = tab == 1;
      _download = tab == 2;
    });
  }

  // 本地 / 在线 / 漫画下载分段（原型 `.seg`）
  Widget _segmented(AppColors c, bool onlineOn) {
    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          _segTab(c, '本地', !_online && !_download, () => _switchTab(0)),
          if (onlineOn)
            _segTab(c, '在线', _online && !_download, () => _switchTab(1)),
          _segTab(c, '漫画下载', _download, () => _switchTab(2)),
        ],
      ),
    );
  }

  Widget _segTab(AppColors c, String label, bool active, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.card : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: active ? c.line : Colors.transparent),
            boxShadow: active
                ? <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xFF111827).withValues(alpha: 0.08),
                      offset: const Offset(0, 1),
                      blurRadius: 4,
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? c.ink : c.text2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchCard(AppColors c) {
    // 焦点框画在整个卡片外圈：全局主题的 focusedBorder 只包住文字区域，
    // 视觉上像断成两截，这里把内层边框关掉、外层自己响应焦点。
    return AnimatedBuilder(
      animation: _focus,
      builder: (context, _) {
        final focused = _focus.hasFocus;
        return Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused ? c.accent : c.line,
              width: focused ? 1.5 : 1,
            ),
            boxShadow: c.cardShadow,
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.search, size: 17, color: c.muted),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  onChanged: _onQueryChanged,
                  onSubmitted: _submit,
                  textInputAction: TextInputAction.search,
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: '在本地书库搜索：书名 / 作者 / 标签',
                    hintStyle: TextStyle(fontSize: 13.5, color: c.muted),
                  ),
                ),
              ),
              if (_query.isNotEmpty)
                GestureDetector(
                  onTap: () {
                    _ctrl.clear();
                    _submit('');
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(Icons.cancel, size: 16, color: c.muted),
                  ),
                ),
              const SizedBox(width: 8),
              // 打字是防抖自动搜的，但习惯「按一下再搜」的人需要一个明确的落点
              GestureDetector(
                onTap: () => _submit(_ctrl.text),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: _query.isEmpty ? c.fill : c.accent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    size: 17,
                    color: _query.isEmpty ? c.muted : const Color(0xFFFFFFFF),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 在线搜索框（原型 P5）：云图标 + 主色描边，和本地共用同一个输入框，
  /// 切来源时关键词留着 —— 用户多半是「本地没搜到，换在线试试」。
  Widget _onlineSearchCard(AppColors c) {
    final hasText = _ctrl.text.trim().isNotEmpty;
    return AnimatedBuilder(
      animation: _focus,
      builder: (context, _) {
        final focused = _focus.hasFocus;
        return Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: c.dark ? c.fill : c.accentWash.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused ? c.accent : c.accent.withValues(alpha: 0.28),
              width: focused ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.cloud_outlined, size: 17, color: c.accent),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  // 在线是「按下才搜」：跨源搜索要问几十个站，边打字边搜等于
                  // 把每个中间态都发一遍，源站会被打挂。
                  onChanged: (_) => setState(() {}),
                  onSubmitted: _submitOnline,
                  textInputAction: TextInputAction.search,
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    filled: false,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: '搜索在线书源，如：书名 / 作者',
                    hintStyle: TextStyle(fontSize: 13.5, color: c.muted),
                  ),
                ),
              ),
              if (hasText)
                GestureDetector(
                  onTap: () {
                    _ctrl.clear();
                    _onlineView.currentState?.clear();
                    setState(() {});
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(Icons.cancel, size: 16, color: c.muted),
                  ),
                ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => _submitOnline(_ctrl.text),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: hasText ? c.accent : c.card,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    size: 17,
                    color: hasText ? const Color(0xFFFFFFFF) : c.muted,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 漫画源搜索框：与在线书源共用输入焦点，但按下才搜（源站慢）。
  Widget _comicDownloadSearchCard(AppColors c) {
    final hasText = _ctrl.text.trim().isNotEmpty;
    return AnimatedBuilder(
      animation: _focus,
      builder: (context, _) {
        final focused = _focus.hasFocus;
        return Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: c.dark ? c.fill : c.accentWash.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused ? c.accent : c.accent.withValues(alpha: 0.28),
              width: focused ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.download_for_offline_outlined,
                size: 17,
                color: c.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: _submit,
                  textInputAction: TextInputAction.search,
                  style: TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    filled: false,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: '搜索哔咔 / 禁漫漫画，禁漫可输入 PID',
                    hintStyle: TextStyle(fontSize: 13.5, color: c.muted),
                  ),
                ),
              ),
              if (hasText)
                GestureDetector(
                  onTap: () {
                    _ctrl.clear();
                    _downloadView.currentState?.clear();
                    setState(() {});
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(Icons.cancel, size: 16, color: c.muted),
                  ),
                ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => _submit(_ctrl.text),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: hasText ? c.accent : c.card,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    size: 17,
                    color: hasText ? const Color(0xFFFFFFFF) : c.muted,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _submitOnline(String value) {
    _focus.unfocus();
    _onlineView.currentState?.search(value);
    setState(() {});
  }

  // 筛选胶囊条：分类 ▾ / 原作 ▾ / 标签 ▾ / 状态 ▾ / 排序 ▾ + 全部筛选
  //
  // 前五个可横滑，「全部筛选」固定在右侧不跟着滚。滚动区右端压一条
  // 从透明到页面底色的渐变，滑到一半的胶囊是「淡出」而不是被硬切一刀。
  Widget _filterPills(AppColors c) {
    const double actionWidth = 96;
    return SizedBox(
      height: 44,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: Row(
              children: <Widget>[
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 10, 10, 0),
                    children: <Widget>[
                      _pill(
                        c,
                        key: _catKey,
                        label: '分类',
                        value: _frameName(category: true),
                        onTap: _pickCategory,
                        onClear: () =>
                            _applyFilter(_filter.withScope(category: null)),
                      ),
                      _pill(
                        c,
                        key: _pubKey,
                        label: '原作',
                        value: _frameName(publisher: true),
                        onTap: _pickPublisher,
                        onClear: () =>
                            _applyFilter(_filter.withScope(publisher: null)),
                      ),
                      _pill(
                        c,
                        key: _tagKey,
                        label: '标签',
                        value: _tagValue,
                        onTap: _pickTag,
                        onClear: () =>
                            _applyFilter(_filter.withTags(const <String>[])),
                      ),
                      _pill(
                        c,
                        key: _statusKey,
                        label: '状态',
                        value: _statusLabel,
                        onTap: _pickStatus,
                        onClear: () => _applyFilter(
                          _filter.copyWith(favoritesOnly: false, status: null),
                        ),
                      ),
                      _pill(
                        c,
                        key: _sortKey,
                        label: '排序',
                        value: _filter.isDefaultSort
                            ? null
                            : _filter.sort.label,
                        onTap: _pickSort,
                        onClear: () => _applyFilter(
                          _filter.copyWith(sort: ComicSort.addedAt),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: actionWidth),
              ],
            ),
          ),
          Positioned(
            right: 0,
            top: 10,
            bottom: 0,
            child: Row(
              children: <Widget>[
                IgnorePointer(
                  child: Container(
                    width: 20,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: <Color>[c.bg.withValues(alpha: 0), c.bg],
                      ),
                    ),
                  ),
                ),
                _allFilterPill(c),
                const SizedBox(width: 16),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 胶囊上的取值名：只认自己那一维，不会把标签名显示到「分类」上
  String? _frameName({bool category = false, bool publisher = false}) {
    if (_filter.scopeName == null) return null;
    if (category && _filter.category != null) return _filter.scopeName;
    if (publisher && _filter.publisher != null) return _filter.scopeName;
    return null;
  }

  /// 标签胶囊：选了一个显示名字，多个显示「第一个 +N」
  String? get _tagValue {
    if (_filter.tags.isEmpty) return null;
    final names = _filter.tagNames.isEmpty ? _filter.tags : _filter.tagNames;
    return names.length == 1
        ? names.first
        : '${names.first} +${names.length - 1}';
  }

  String? get _statusLabel {
    if (_filter.favoritesOnly) return '仅收藏';
    return _filter.status?.label;
  }

  Widget _pill(
    AppColors c, {
    Key? key,
    required String label,
    required String? value,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) {
    final active = value != null;
    final fg = active ? c.accentDeep : c.text2;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(right: 7),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: EdgeInsets.fromLTRB(11, 0, active ? 4 : 7, 0),
          decoration: BoxDecoration(
            color: active ? c.accentWash : c.fill,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? c.accent.withValues(alpha: 0.26)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                active ? '$label · $value' : label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: fg,
                ),
              ),
              const SizedBox(width: 3),
              // 用文字「▾」而不是 16dp 的下拉图标：五个胶囊 + 全部筛选要挤在
              // 一屏宽度里，图标那点宽度会让最后一颗被裁掉。
              if (active)
                // 选中态的 × 单独吃掉点击，直接清掉这一维条件；
                // 点胶囊其余部分才是「改条件」（重新弹选择层）。
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(2, 6, 6, 6),
                    child: Icon(
                      Icons.close_rounded,
                      size: 13,
                      color: c.accentDeep,
                    ),
                  ),
                )
              else
                Text(
                  '▾',
                  style: TextStyle(fontSize: 10.5, height: 1.2, color: c.sub),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _allFilterPill(AppColors c) {
    return GestureDetector(
      onTap: _openFilterPage,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        margin: const EdgeInsets.only(right: 4),
        decoration: BoxDecoration(
          color: c.accent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text(
              '全部筛选',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFFFFFFFF),
              ),
            ),
            if (_hasHiddenFilter) ...<Widget>[
              const SizedBox(width: 5),
              Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(
                  color: Color(0xFFFFFFFF),
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 结果区

  Widget _results(AppColors c) {
    if (!_active) return _startPane(c);

    if (_loading && _items.isEmpty) {
      return Center(
        child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
      );
    }

    if (_error != null && _items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
        children: <Widget>[
          ErrorBanner(_error!),
          const SizedBox(height: 16),
          PrimaryButton(label: '重试', onPressed: () => _fetch(reset: true)),
        ],
      );
    }

    if (_items.isEmpty) return _emptyPane(c);

    return CustomScrollView(
      controller: _scroll,
      slivers: <Widget>[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: <Widget>[
                Text(
                  '找到 $_total 本',
                  style: TextStyle(fontSize: 12.5, color: c.sub),
                ),
                const Spacer(),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _pickSort,
                  child: Row(
                    children: <Widget>[
                      Text(
                        '按${_filter.sort.label}',
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 15,
                        color: c.muted,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_listView)
          SliverPadding(
            padding: const EdgeInsets.only(top: 4),
            sliver: SliverList.builder(
              itemCount: _items.length,
              itemBuilder: (_, i) {
                final comic = _items[i];
                return ComicRow(
                  comic: comic,
                  headers: _headers,
                  onTap: () => _openComic(comic),
                );
              },
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.54,
              ),
              delegate: SliverChildBuilderDelegate((context, i) {
                final comic = _items[i];
                return ComicTile(
                  comic: comic,
                  headers: _headers,
                  onTap: () => _openComic(comic),
                );
              }, childCount: _items.length),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            child: Center(
              child: _loadingMore
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      _hasMore ? '上滑加载更多 · 共 $_total 本' : '已经到底了 · 共 $_total 本',
                      style: TextStyle(fontSize: 12, color: c.sub),
                    ),
            ),
          ),
        ),
      ],
    );
  }

  /// 空关键词的引导页：最近搜索 + 热门标签
  Widget _startPane(AppColors c) {
    final hot = _tags.take(12).toList(growable: false);
    final hasHistory = _history.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: <Widget>[
        if (hasHistory) ...<Widget>[
          Row(
            children: <Widget>[
              _label(c, '最近搜索'),
              const Spacer(),
              GestureDetector(
                onTap: _clearHistory,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    '清空',
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final h in _history)
                _softChip(
                  c,
                  h,
                  icon: Icons.history_rounded,
                  onTap: () {
                    _ctrl.text = h;
                    _ctrl.selection = TextSelection.collapsed(offset: h.length);
                    _submit(h);
                  },
                ),
            ],
          ),
          const SizedBox(height: 22),
        ],
        if (hot.isNotEmpty) ...<Widget>[
          _label(c, '热门标签'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final t in hot)
                _softChip(
                  c,
                  t.name,
                  count: t.count,
                  onTap: () => _applyFilter(_filter.withTags(<String>[t.key])),
                ),
            ],
          ),
          const SizedBox(height: 22),
        ],
        if (!hasHistory && hot.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: Column(
              children: <Widget>[
                Icon(Icons.search_rounded, size: 34, color: c.muted),
                const SizedBox(height: 14),
                Text('搜点什么', style: TextStyle(fontSize: 15, color: c.ink)),
                const SizedBox(height: 8),
                Text(
                  '输入书名、作者或标签的一部分就能搜。\n也可以点上面的胶囊按分类 / 原作 / 标签挑书。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: c.sub, height: 1.65),
                ),
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: <Widget>[
                Icon(Icons.info_outline_rounded, size: 15, color: c.muted),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    '空着不填也行：点胶囊挑分类 / 原作 / 标签，直接看这一类的书。',
                    style: TextStyle(fontSize: 12, color: c.sub, height: 1.55),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _emptyPane(AppColors c) {
    final hasFilter =
        _filter.hasScope ||
        _filter.status != null ||
        _filter.favoritesOnly ||
        _filter.kind != ComicKind.all ||
        _filter.hasLibrary;

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
      children: <Widget>[
        EmptyState(
          icon: Icons.search_off_rounded,
          title: _query.isEmpty ? '这个条件下没有书' : '没有匹配「$_query」的书',
          message: hasFilter
              ? '换个关键词，或把筛选条件放宽一点。'
              : '换个关键词试试，书名的一部分也能搜到。',
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 20),
        Row(
          children: <Widget>[
            if (_query.isNotEmpty)
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    _ctrl.clear();
                    _submit('');
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.sub,
                    side: BorderSide(color: c.line),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('清空关键词', style: TextStyle(fontSize: 13)),
                ),
              ),
            if (_query.isNotEmpty && hasFilter) const SizedBox(width: 10),
            if (hasFilter)
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _applyFilter(const ComicFilter()),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.accent,
                    side: BorderSide(color: c.line),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('清空筛选', style: TextStyle(fontSize: 13)),
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- 小零件

  Widget _label(AppColors c, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: c.sub,
      ),
    );
  }

  Widget _softChip(
    AppColors c,
    String label, {
    IconData? icon,
    int? count,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 32,
        padding: const EdgeInsets.fromLTRB(11, 0, 11, 0),
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: 13, color: c.muted),
              const SizedBox(width: 5),
            ],
            Text(label, style: TextStyle(fontSize: 12.5, color: c.text2)),
            if (count != null && count > 0) ...<Widget>[
              const SizedBox(width: 5),
              Text('$count', style: TextStyle(fontSize: 10.5, color: c.muted)),
            ],
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 弹层

/// 给 `showModalBottomSheet` 区分「选了不限（null）」和「直接关掉（null）」
class _Opt {
  const _Opt(this.key, this.label, [this.sub = '']);
  final String key;
  final String label;
  final String sub;
}

/// 分面浮层（分类 / 原作 / 标签）：一列「名称 — 数量 — 勾选」
class _FacetPopover extends StatefulWidget {
  const _FacetPopover({
    required this.items,
    required this.selectedKeys,
    required this.noun,
    this.multi = false,
    this.onPick,
    this.onMultiChanged,
    this.onDone,
    this.searchable = false,
    this.maxHeight = 268,
    this.emptyHint = '没有可选项',
  }) : assert(multi ? onMultiChanged != null : onPick != null);

  final List<FacetItem> items;

  /// 已经选中的 key。单选模式看第一个，多选模式全用。
  final List<String> selectedKeys;

  /// 「标签」「原作」这类名词，用在搜索框提示和空结果文案里
  final String noun;

  /// true = 勾选式多选（浮层不关，每次切换立即回调）
  final bool multi;

  /// 单选：选中后由调用方关掉浮层
  final ValueChanged<FacetItem?>? onPick;

  /// 多选：每次切换回传整组
  final ValueChanged<List<FacetItem>>? onMultiChanged;

  /// 多选浮层底部「完成」
  final VoidCallback? onDone;

  final bool searchable;
  final double maxHeight;
  final String emptyHint;

  @override
  State<_FacetPopover> createState() => _FacetPopoverState();
}

class _FacetPopoverState extends State<_FacetPopover> {
  final TextEditingController _ctrl = TextEditingController();
  String _q = '';
  late final Set<String> _selected = <String>{...widget.selectedKeys};

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _toggle(FacetItem f) {
    setState(() {
      if (!_selected.remove(f.key)) _selected.add(f.key);
    });
    final picked = widget.items
        .where((e) => _selected.contains(e.key))
        .toList(growable: false);
    widget.onMultiChanged?.call(picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final keyword = _q.trim().toLowerCase();
    final matched = keyword.isEmpty
        ? widget.items
        : widget.items
              .where((f) => f.name.toLowerCase().contains(keyword))
              .toList(growable: false);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.searchable)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(8),
              ),
              child: UiSearchCard(
                height: 34,
                radius: 8,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                fill: Colors.transparent,
                border: Colors.transparent,
                icon: Icons.search,
                controller: _ctrl,
                hint: '搜索${widget.noun}',
                textStyle: TextStyle(fontSize: 13, color: c.ink),
                hintStyle: TextStyle(fontSize: 13, color: c.muted),
                onChanged: (v) => setState(() => _q = v),
                suffix: _q.isNotEmpty
                    ? GestureDetector(
                        onTap: () {
                          _ctrl.clear();
                          setState(() => _q = '');
                        },
                        child: Icon(Icons.cancel, size: 14, color: c.muted),
                      )
                    : null,
              ),
            ),
          ),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 6),
            children: <Widget>[
              if (!widget.multi)
                PopoverRow(
                  label: '不限',
                  selected: widget.selectedKeys.isEmpty,
                  height: 38,
                  onTap: () => widget.onPick?.call(null),
                ),
              if (matched.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Text(
                    keyword.isEmpty
                        ? widget.emptyHint
                        : '没有匹配「$_q」的${widget.noun}',
                    style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.5),
                  ),
                )
              else
                for (final f in matched)
                  widget.multi
                      ? PopoverRow(
                          label: f.name,
                          count: f.count,
                          selected: _selected.contains(f.key),
                          height: 38,
                          onTap: () => _toggle(f),
                        )
                      : PopoverRow(
                          label: f.name,
                          count: f.count,
                          selected: widget.selectedKeys.contains(f.key),
                          height: 38,
                          onTap: () => widget.onPick?.call(f),
                        ),
            ],
          ),
        ),
        if (widget.multi)
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.line, width: 0.8)),
            ),
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: Row(
              children: <Widget>[
                Text(
                  _selected.isEmpty ? '未选标签' : '已选 ${_selected.length} 个',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
                const Spacer(),
                if (_selected.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      setState(_selected.clear);
                      widget.onMultiChanged?.call(const <FacetItem>[]);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        '清空',
                        style: TextStyle(fontSize: 12, color: c.sub),
                      ),
                    ),
                  ),
                GestureDetector(
                  onTap: widget.onDone,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: c.accent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      '完成',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 单选浮层（状态 / 排序）：一列「名称 + 说明 + 勾选」
class _ChoicePopover extends StatelessWidget {
  const _ChoicePopover({
    required this.options,
    required this.current,
    required this.onPick,
    this.maxHeight = 300,
  });

  final List<_Opt> options;
  final String current;
  final ValueChanged<String> onPick;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 6),
        children: <Widget>[
          for (final opt in options)
            PopoverRow(
              label: opt.label,
              sub: opt.sub.isEmpty ? null : opt.sub,
              selected: opt.key == current,
              onTap: () => onPick(opt.key),
            ),
        ],
      ),
    );
  }
}
