import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/theme.dart';
import 'cover.dart';
import 'ui.dart';

/// 目录分类弹窗的返回值：选中的相对路径 + 名字。
class DirectoryPick {
  const DirectoryPick(this.path, this.name);

  final String path;
  final String name;
}

/// 打开书架内的「目录分类」弹窗（对齐网页端形态）。
///
/// 弹窗内可下钻目录、本层搜索、按作品数/名称排序、调节每行封面数量、
/// 切换卡片/列表，并下滑无限加载。选中叶子目录或点「查看本目录作品」
/// 后返回 [DirectoryPick]，由调用方按 path 原地筛选书架。
Future<DirectoryPick?> showDirectoryPicker({
  required BuildContext context,
  required ApiClient api,
  required String libraryId,
  required String libraryName,
  String initialPath = '',
  List<LibraryBreadcrumb> initialCrumbs = const <LibraryBreadcrumb>[],
}) {
  return showDialog<DirectoryPick>(
    context: context,
    builder: (_) => _DirectoryPickerDialog(
      api: api,
      libraryId: libraryId,
      libraryName: libraryName,
      initialPath: initialPath,
      initialCrumbs: initialCrumbs,
    ),
  );
}

/// 视图偏好在一次会话内跨次打开保留（网页端存 localStorage 的对应物）。
enum _DirSort { name, worksDesc, worksAsc }

_DirSort _savedSort = _DirSort.name;
int _savedColumns = 3;
bool _savedListView = false;

String _sortParam(_DirSort s) => switch (s) {
      _DirSort.name => 'name',
      _DirSort.worksDesc => 'works_desc',
      _DirSort.worksAsc => 'works_asc',
    };

class _DirectoryPickerDialog extends StatefulWidget {
  const _DirectoryPickerDialog({
    required this.api,
    required this.libraryId,
    required this.libraryName,
    required this.initialPath,
    required this.initialCrumbs,
  });

  final ApiClient api;
  final String libraryId;
  final String libraryName;
  final String initialPath;
  final List<LibraryBreadcrumb> initialCrumbs;

  @override
  State<_DirectoryPickerDialog> createState() => _DirectoryPickerDialogState();
}

class _DirectoryPickerDialogState extends State<_DirectoryPickerDialog> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;

  late String _parent;
  late List<LibraryBreadcrumb> _crumbs;
  List<LibraryDirectoryNode> _nodes = const <LibraryDirectoryNode>[];
  Map<String, String> _headers = const <String, String>{};

  int _maxDepth = 0;
  int _total = 0;
  int _page = 1;
  bool _hasMore = false;
  bool _loading = false;
  String? _error;

  String _q = '';
  _DirSort _sort = _savedSort;
  int _columns = _savedColumns;
  bool _listView = _savedListView;
  int _seq = 0;

  static const int _pageSize = 24;

  static const List<(_DirSort, String)> _sortOptions = <(_DirSort, String)>[
    (_DirSort.name, '按名称'),
    (_DirSort.worksDesc, '作品多→少'),
    (_DirSort.worksAsc, '作品少→多'),
  ];

  @override
  void initState() {
    super.initState();
    _parent = widget.initialPath;
    _crumbs = List<LibraryBreadcrumb>.from(widget.initialCrumbs);
    _scroll.addListener(_onScroll);
    _load(reset: true);
    _loadHeaders();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadHeaders() async {
    final headers = await widget.api.cookieHeaders();
    if (mounted) setState(() => _headers = headers);
  }

  Future<void> _load({required bool reset}) async {
    final seq = ++_seq;
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _nodes = const <LibraryDirectoryNode>[];
        _hasMore = false;
      });
    } else {
      setState(() => _loading = true);
    }
    final page = reset ? 1 : _page + 1;
    try {
      final result = await widget.api.libraryDirectories(
        widget.libraryId,
        parent: _parent,
        page: page,
        pageSize: _pageSize,
        q: _q,
        sort: _sortParam(_sort),
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _maxDepth = result.maxDirectoryDepth;
        _total = result.total;
        _page = page;
        _hasMore = page < result.totalPages;
        if (reset) {
          _nodes = result.directories;
          // 面包屑以响应为准，避免下钻时层级错位
          if (result.parent == _parent) _crumbs = result.breadcrumbs;
        } else {
          final seen = <String>{for (final n in _nodes) n.path};
          _nodes = <LibraryDirectoryNode>[
            ..._nodes,
            for (final n in result.directories)
              if (seen.add(n.path)) n,
          ];
        }
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = '读取失败：$e';
        _loading = false;
      });
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_loading || !_hasMore) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 200) {
      _load(reset: false);
    }
  }

  void _onSearchChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() => _q = text.trim());
      _load(reset: true);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  void _clearSearch() {
    _search.clear();
    _debounce?.cancel();
    if (_q.isEmpty) return;
    setState(() => _q = '');
    _load(reset: true);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _pickNode(LibraryDirectoryNode node) {
    // 到最深一层：节点即作品，直接带路径返回
    if (node.depth >= _maxDepth) {
      Navigator.of(context).pop(DirectoryPick(node.path, node.name));
      return;
    }
    _goTo(node.path, <LibraryBreadcrumb>[
      ..._crumbs,
      LibraryBreadcrumb(name: node.name, path: node.path),
    ]);
  }

  void _goTo(String path, List<LibraryBreadcrumb> crumbs) {
    _search.clear();
    _debounce?.cancel();
    setState(() {
      _parent = path;
      _crumbs = crumbs;
      _q = '';
    });
    _load(reset: true);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// 返回上一级：breadcrumbs 含当前目录自身，上一级 = 倒数第二段（没有则回根）。
  void _goUp() {
    if (_crumbs.isEmpty) return;
    if (_crumbs.length == 1) {
      _goTo('', const <LibraryBreadcrumb>[]);
    } else {
      final up = _crumbs[_crumbs.length - 2];
      _goTo(up.path, _crumbs.sublist(0, _crumbs.length - 1));
    }
  }

  void _jumpToCrumb(LibraryBreadcrumb crumb) {
    final idx = _crumbs.indexWhere((b) => b.path == crumb.path);
    if (idx < 0) return;
    _goTo(crumb.path, _crumbs.sublist(0, idx + 1));
  }

  String _absCover(String url) =>
      url.isEmpty ? '' : widget.api.absolute(url);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final size = MediaQuery.of(context).size;
    final w = (size.width - 24).clamp(320.0, 880.0).toDouble();
    final h = (size.height - 96).clamp(420.0, 760.0).toDouble();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 48),
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.xl),
        side: BorderSide(color: c.line),
      ),
      child: SizedBox(
        width: w,
        height: h,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildHeader(c),
            _buildToolbar(c),
            Expanded(child: ColoredBox(color: c.bg, child: _buildBody(c))),
            _buildFooter(c),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 头部：品牌图标 + 标题/书库名 + 关闭；面包屑行（含返回上级）
  // ---------------------------------------------------------------------------

  Widget _buildHeader(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
      color: c.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: c.brandGradient,
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: c.accent.withValues(alpha: 0.22),
                      offset: const Offset(0, 2),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.account_tree_outlined,
                  size: 17,
                  color: Color(0xFFFFFFFF),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '目录分类',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                        height: 1.15,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.libraryName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.sub,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20),
                tooltip: '关闭',
                color: c.sub,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              if (_crumbs.isNotEmpty) ...<Widget>[
                _backButton(c),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: <Widget>[
                      _crumb(
                        c,
                        '全部作品',
                        active: _crumbs.isEmpty,
                        onTap: _crumbs.isEmpty
                            ? null
                            : () => _goTo('', const <LibraryBreadcrumb>[]),
                      ),
                      for (var i = 0; i < _crumbs.length; i++) ...<Widget>[
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 15,
                          color: c.muted,
                        ),
                        _crumb(
                          c,
                          _crumbs[i].name,
                          active: i == _crumbs.length - 1,
                          onTap: i == _crumbs.length - 1
                              ? null
                              : () => _jumpToCrumb(_crumbs[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _backButton(AppColors c) {
    return Tooltip(
      message: '返回上级',
      child: Material(
        color: c.fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.xs),
          side: BorderSide(color: c.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _goUp,
          child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(Icons.arrow_back_rounded, size: 15, color: c.text2),
          ),
        ),
      ),
    );
  }

  Widget _crumb(
    AppColors c,
    String label, {
    required bool active,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active ? c.accentWash : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? c.accentDeep : c.sub,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 工具条：搜索框 + 排序 + 每行数量 + 视图切换
  // ---------------------------------------------------------------------------

  Widget _buildToolbar(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      color: c.card,
      child: Row(
        children: <Widget>[
          Expanded(
            child: UiSearchCard(
              controller: _search,
              hint: '搜索本层目录',
              onChanged: _onSearchChanged,
              height: 38,
              radius: AppRadii.md,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: TextStyle(fontSize: 13, color: c.ink),
              hintStyle: TextStyle(fontSize: 13, color: c.muted),
              suffix: _q.isEmpty
                  ? null
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _clearSearch,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Icon(
                          Icons.cancel_rounded,
                          size: 16,
                          color: c.muted,
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 8),
          _pillSelect<_DirSort>(
            c,
            value: _sort,
            options: _sortOptions,
            onChanged: (v) {
              setState(() {
                _sort = v;
                _savedSort = v;
              });
              _load(reset: true);
            },
          ),
          if (!_listView) ...<Widget>[
            const SizedBox(width: 6),
            _pillSelect<int>(
              c,
              value: _columns,
              options: <(int, String)>[
                for (var n = 3; n <= 8; n++) (n, '$n 列'),
              ],
              onChanged: (v) {
                setState(() {
                  _columns = v;
                  _savedColumns = v;
                });
              },
            ),
          ],
          const SizedBox(width: 6),
          _viewToggle(c),
        ],
      ),
    );
  }

  /// 胶囊形下拉：card 底 + 1px 描边，替代原生裸露的 DropdownButton。
  Widget _pillSelect<T>(
    AppColors c, {
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onChanged,
  }) {
    return Container(
      height: 38,
      padding: const EdgeInsets.only(left: 10, right: 2),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: c.line),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          dropdownColor: c.card,
          borderRadius: BorderRadius.circular(AppRadii.lg),
          icon: Icon(Icons.expand_more_rounded, size: 18, color: c.sub),
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: c.text2,
          ),
          items: <DropdownMenuItem<T>>[
            for (final (v, label) in options)
              DropdownMenuItem<T>(value: v, child: Text(label)),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  Widget _viewToggle(AppColors c) {
    return Tooltip(
      message: _listView ? '切换卡片视图' : '切换列表视图',
      child: Material(
        color: c.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
          side: BorderSide(color: c.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            setState(() {
              _listView = !_listView;
              _savedListView = _listView;
            });
          },
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(
              _listView ? Icons.grid_view_rounded : Icons.view_list_rounded,
              size: 18,
              color: c.text2,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 内容区
  // ---------------------------------------------------------------------------

  Widget _buildBody(AppColors c) {
    if (_loading && _nodes.isEmpty) {
      return Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      );
    }
    if (_error != null && _nodes.isEmpty) {
      return _stateBox(
        c,
        icon: Icons.cloud_off_rounded,
        title: '目录读取失败',
        message: _error,
        action: OutlinedButton(
          onPressed: () => _load(reset: true),
          child: const Text('重试'),
        ),
      );
    }
    if (_nodes.isEmpty) {
      final searching = _q.isNotEmpty;
      return _stateBox(
        c,
        icon: searching ? Icons.search_off_rounded : Icons.folder_off_outlined,
        title: searching ? '没有匹配的目录' : '这一层没有目录',
        message: searching ? '换个关键词试试' : null,
        action: searching
            ? TextButton(
                onPressed: _clearSearch,
                child: const Text('清除搜索'),
              )
            : null,
      );
    }

    return CustomScrollView(
      controller: _scroll,
      slivers: <Widget>[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: _listView
              ? SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => _listRow(c, _nodes[i]),
                    childCount: _nodes.length,
                  ),
                )
              : SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _columns,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.64,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => _categoryCard(c, _nodes[i]),
                    childCount: _nodes.length,
                  ),
                ),
        ),
        SliverToBoxAdapter(child: _buildTail(c)),
      ],
    );
  }

  Widget _stateBox(
    AppColors c, {
    required IconData icon,
    required String title,
    String? message,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: c.accentWash,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 22, color: c.accentDeep),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            if (message != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.5),
              ),
            ],
            if (action != null) ...<Widget>[
              const SizedBox(height: 10),
              action,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTail(AppColors c) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Center(
          child: TextButton(
            onPressed: () => _load(reset: false),
            child: const Text('继续下滑加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '已加载全部 $_total 个目录',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 卡片 / 列表
  // ---------------------------------------------------------------------------

  Widget _categoryCard(AppColors c, LibraryDirectoryNode node) {
    final cover = _absCover(node.coverUrl);
    final dense = _columns >= 6;
    return Material(
      color: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: c.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _pickNode(node),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: cover.isEmpty
                  ? Container(
                      color: c.fill,
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.folder_outlined,
                        size: dense ? 20 : 26,
                        color: c.muted,
                      ),
                    )
                  : CoverImage(url: cover, headers: _headers, radius: 0),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                dense ? 5 : 8,
                dense ? 5 : 7,
                dense ? 5 : 8,
                dense ? 6 : 8,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: dense ? 10.5 : 12,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                      height: 1.2,
                    ),
                  ),
                  SizedBox(height: dense ? 2 : 4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '${node.workCount} 部作品',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: dense ? 9 : 10.5,
                            color: c.sub,
                            height: 1.2,
                          ),
                        ),
                      ),
                      if (node.hasChildren)
                        Icon(
                          Icons.chevron_right_rounded,
                          size: dense ? 12 : 14,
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

  Widget _listRow(AppColors c, LibraryDirectoryNode node) {
    final cover = _absCover(node.coverUrl);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: c.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.lg),
          side: BorderSide(color: c.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _pickNode(node),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 38,
                  height: 50,
                  child: cover.isEmpty
                      ? Container(
                          decoration: BoxDecoration(
                            color: c.fill,
                            borderRadius:
                                BorderRadius.circular(AppRadii.xs),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.folder_outlined,
                            size: 18,
                            color: c.muted,
                          ),
                        )
                      : CoverImage(
                          url: cover,
                          headers: _headers,
                          radius: AppRadii.xs,
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${node.workCount} 部作品${node.hasChildren ? ' · 含子目录' : ''}',
                        style: TextStyle(
                          fontSize: 11,
                          color: c.sub,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: c.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 底部：统计 + 确认按钮
  // ---------------------------------------------------------------------------

  Widget _buildFooter(AppColors c) {
    final root = _crumbs.isEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: _loading ? c.accent : c.muted,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _loading && _nodes.isEmpty
                  ? '加载中…'
                  : '已显示 ${_nodes.length} / $_total 个目录',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.sub),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              DirectoryPick(
                _parent,
                root ? '全部作品' : _crumbs.last.name,
              ),
            ),
            child: Text(root ? '查看全部作品' : '查看本目录作品'),
          ),
        ],
      ),
    );
  }
}
