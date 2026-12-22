import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/cover.dart';
import '../../widgets/ui.dart';

/// 书库「目录分类」（对齐网页端的同名视图）。
///
/// 后端 `GET /api/libraries/:id/directories` 把书库前 `seriesDepth - 1` 层
/// 目录当作**虚拟分类**返回：每个节点带精确作品数、代表封面、是否还有下级。
/// 这一层不落任何分类记录，纯粹是按目录读。
///
/// 下钻到 `depth == maxDirectoryDepth` 时，返回的节点就是「作品」，
/// 点进去按 `directoryPath` 列出这一部作品下的书。
class LibraryDirectoriesPage extends StatefulWidget {
  const LibraryDirectoriesPage({
    super.key,
    required this.libraryId,
    this.libraryName = '书库',
    this.parent = '',
    this.knownBreadcrumbs = const <LibraryBreadcrumb>[],
    this.pickMode = false,
  });

  final String libraryId;
  final String libraryName;

  /// true 时这一页是「选目录」：点到最底层不另开作品页，
  /// 而是把 `[path, name]` pop 回书库页，让书库页按目录过滤网格。
  final bool pickMode;

  /// 当前层的父目录路径（书库相对路径），根为空
  final String parent;

  /// 上一页带下来的面包屑，首屏加载时先画出来避免闪
  final List<LibraryBreadcrumb> knownBreadcrumbs;

  @override
  State<LibraryDirectoriesPage> createState() => _LibraryDirectoriesPageState();
}

class _LibraryDirectoriesPageState extends State<LibraryDirectoriesPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  LibraryDirectoryPage _data = LibraryDirectoryPage.empty;
  Map<String, String> _headers = const <String, String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  ApiClient get _api => SessionScope.of(context).api;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await _api.libraryDirectories(
        widget.libraryId,
        parent: widget.parent,
      );
      final headers = await _api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _data = page;
        _headers = headers;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '目录读取失败：$e';
        _loading = false;
      });
    }
  }

  void _openNode(LibraryDirectoryNode node) {
    // 到了最深一层，节点本身就是作品
    if (node.depth >= _data.maxDirectoryDepth) {
      // 「选目录」模式下直接带着结果回书库页，让首页网格按目录过滤
      if (widget.pickMode) {
        context.pop(<String>[node.path, node.name]);
        return;
      }
      context.push<void>(
        '/library/${Uri.encodeComponent(widget.libraryId)}/directory'
        '?path=${Uri.encodeQueryComponent(node.path)}'
        '&name=${Uri.encodeQueryComponent(node.name)}',
      );
      return;
    }
    final crumbs = <LibraryBreadcrumb>[
      ..._data.breadcrumbs,
      LibraryBreadcrumb(name: node.name, path: node.path),
    ];
    _pushLevel(
      parent: node.path,
      crumbs: crumbs,
    );
  }

  /// 下钻一层。选目录模式下要把更深一层选中的结果原样带回来。
  Future<void> _pushLevel({
    required String parent,
    required List<LibraryBreadcrumb> crumbs,
  }) async {
    final picked = await context.push<List<String>>(
      '/library/${Uri.encodeComponent(widget.libraryId)}/directories',
      extra: <String, Object>{
        'name': widget.libraryName,
        'parent': parent,
        'breadcrumbs': crumbs,
        'pick': widget.pickMode,
      },
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      context.pop(picked);
    }
  }

  void _jumpTo(LibraryBreadcrumb crumb) {
    final idx = _data.breadcrumbs.indexWhere((b) => b.path == crumb.path);
    final crumbs = idx < 0
        ? const <LibraryBreadcrumb>[]
        : _data.breadcrumbs.sublist(0, idx + 1);
    _pushLevel(parent: crumb.path, crumbs: crumbs);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final crumbs = _loading && _data.breadcrumbs.isEmpty
        ? widget.knownBreadcrumbs
        : _data.breadcrumbs;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Text(
          widget.libraryName,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: c.accent,
        child: _buildBody(c, crumbs),
      ),
    );
  }

  Widget _buildBody(AppColors c, List<LibraryBreadcrumb> crumbs) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
        children: <Widget>[
          ErrorBanner(_error!),
          const SizedBox(height: 16),
          PrimaryButton(label: '重试', onPressed: _load),
        ],
      );
    }
    if (_data.maxDirectoryDepth <= 0) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
        children: <Widget>[
          Icon(Icons.account_tree_outlined, size: 34, color: c.muted),
          const SizedBox(height: 14),
          Text(
            '这个书库没有目录分类',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: c.ink),
          ),
          const SizedBox(height: 8),
          Text(
            '作品深度是 1 时，每个子目录就是一部作品，没有分类层。\n'
            '把「作品深度」调到 2 以上才会出现目录分类。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.65),
          ),
        ],
      );
    }

    final dirs = _data.directories;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: <Widget>[
        _breadcrumbs(c, crumbs),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Text(
              _data.atLeaf ? '共 ${_data.total} 部作品' : '共 ${_data.total} 个分类',
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
            const Spacer(),
            Text(
              '前 ${_data.maxDirectoryDepth} 层目录',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (dirs.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 64),
            child: Column(
              children: <Widget>[
                Icon(Icons.folder_off_outlined, size: 30, color: c.muted),
                const SizedBox(height: 12),
                Text(
                  '这一层没有目录',
                  style: TextStyle(fontSize: 13, color: c.sub),
                ),
              ],
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 220,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 74,
            ),
            itemCount: dirs.length,
            itemBuilder: (_, i) => _DirCard(
              node: dirs[i],
              colors: c,
              headers: _headers,
              onTap: () => _openNode(dirs[i]),
            ),
          ),
      ],
    );
  }

  /// 面包屑条：`目录分类`（固定标签）+ `全部作品 › 一级 › 二级`
  ///
  /// 参考原作 App 的样式：前面一个不可点的「目录分类」小胶囊标明当前视图，
  /// 后面是「全部作品」根节点和逐级目录，点任意一级跳回那一层。
  Widget _breadcrumbs(AppColors c, List<LibraryBreadcrumb> crumbs) {
    return SizedBox(
      height: 32,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9),
            margin: const EdgeInsets.only(right: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.account_tree_outlined, size: 12, color: c.accentDeep),
                const SizedBox(width: 4),
                Text(
                  '目录分类',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: c.accentDeep,
                  ),
                ),
              ],
            ),
          ),
          _crumbChip(
            c,
            '全部作品',
            null,
            active: crumbs.isEmpty,
          ),
          for (final b in crumbs) ...<Widget>[
            Icon(Icons.chevron_right, size: 15, color: c.muted),
            _crumbChip(c, b.name, b, active: b == crumbs.last),
          ],
        ],
      ),
    );
  }

  Widget _crumbChip(
    AppColors c,
    String label,
    LibraryBreadcrumb? crumb, {
    required bool active,
  }) {
    return GestureDetector(
      onTap: active || crumb == null ? null : () => _jumpTo(crumb),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? c.ink : c.text2,
          ),
        ),
      ),
    );
  }
}

/// 一个目录分类卡：封面 + 名字 + 作品数（网页端同款信息层级）
class _DirCard extends StatelessWidget {
  const _DirCard({
    required this.node,
    required this.colors,
    required this.headers,
    required this.onTap,
  });

  final LibraryDirectoryNode node;
  final AppColors colors;
  final Map<String, String> headers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.line),
          boxShadow: c.cardShadow,
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 40,
              height: 56,
              child: node.coverUrl.isEmpty
                  ? Container(
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Icon(
                        Icons.folder_outlined,
                        size: 18,
                        color: c.muted,
                      ),
                    )
                  : CoverImage(
                      url: node.coverUrl,
                      headers: headers,
                      radius: 7,
                    ),
            ),
            const SizedBox(width: 9),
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
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                      height: 1.3,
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
                          style: TextStyle(fontSize: 11, color: c.sub),
                        ),
                      ),
                      if (node.hasChildren)
                        Icon(
                          Icons.chevron_right,
                          size: 14,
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

/// 目录分类最底层：一部作品下的书（按 `directoryPath` 过滤）
class LibraryDirectoryComicsPage extends StatefulWidget {
  const LibraryDirectoryComicsPage({
    super.key,
    required this.libraryId,
    required this.path,
    required this.title,
  });

  final String libraryId;
  final String path;
  final String title;

  @override
  State<LibraryDirectoryComicsPage> createState() =>
      _LibraryDirectoryComicsPageState();
}

class _LibraryDirectoryComicsPageState
    extends State<LibraryDirectoryComicsPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  List<ComicBrief> _items = const <ComicBrief>[];
  Map<String, String> _headers = const <String, String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = SessionScope.of(context).api;
      final page = await api.comics(
        page: 1,
        pageSize: 200,
        filter: ComicFilter(libraryIds: <String>[widget.libraryId]),
        directoryPath: widget.path,
      );
      final headers = await api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _items = page.items;
        _headers = headers;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取失败：$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Text(
          widget.title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _error != null
          ? ListView(
              padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
              children: <Widget>[
                ErrorBanner(_error!),
                const SizedBox(height: 16),
                PrimaryButton(label: '重试', onPressed: _load),
              ],
            )
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.54,
              ),
              itemCount: _items.length,
              itemBuilder: (_, i) {
                final comic = _items[i];
                return ComicTile(
                  comic: comic,
                  headers: _headers,
                  onTap: () => context.push<void>(
                    '/comic/${Uri.encodeComponent(comic.id)}',
                    extra: comic,
                  ),
                );
              },
            ),
    );
  }
}
