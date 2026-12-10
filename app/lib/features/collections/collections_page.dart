import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';

/// 合集（原型 P2 顶栏那个「合集」图标进来的那一层）。
///
/// **和「系列」是两套东西**：
/// - 系列 `/api/series` → [SeriesListPage]，后端按目录自动识别，一部作品一条，
///   成员是它的各卷，不能跨作品。
/// - 合集 `/api/groups` → 本页，网页端「合集管理」手动建的书单，可以往里面
///   丢漫画 / 小说 / 整个系列，跨作品混装。
///
/// 后端这个接口一次返回全部、不分页，所以这里不做翻页，只在本地按类型过一遍。
class CollectionsPage extends StatefulWidget {
  const CollectionsPage({super.key});

  @override
  State<CollectionsPage> createState() => _CollectionsPageState();
}

class _CollectionsPageState extends State<CollectionsPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;

  /// 后端原始返回（已按 sortOrder 排好），本地按类型筛时用
  List<ComicGroup> _all = const <ComicGroup>[];

  /// '' = 全部，comic / novel
  String _kind = '';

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
    final session = SessionScope.of(context);
    final api = session.apiOrNull;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.groups();
      final headers = await api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _all = list;
        _headers = headers;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        session.handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  List<ComicGroup> get _visible {
    if (_kind.isEmpty) return _all;
    return _all.where((g) => g.contentType == _kind).toList(growable: false);
  }

  int get _bookTotal {
    var n = 0;
    for (final g in _visible) {
      n += g.comicCount;
    }
    return n;
  }

  /// 两个类型芯片的数字：按内容类型分别数，混装的（contentType 为空）只算进「全部」
  int _countOf(String kind) => switch (kind) {
    '' => _all.length,
    _ => _all.where((g) => g.contentType == kind).length,
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, size: 22),
          onPressed: () => context.pop(),
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              '合集',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              _loading
                  ? '正在加载'
                  : (_all.isEmpty
                        ? '还没有合集'
                        : '${_visible.length} 个合集 · $_bookTotal 本'),
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: Icon(Icons.refresh_rounded, size: 20, color: c.sub),
          ),
        ],
      ),
      body: _buildBody(c),
    );
  }

  Widget _buildBody(AppColors c) {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(strokeWidth: 2.4, color: c.accent),
      );
    }
    if (_error != null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
        children: <Widget>[
          Icon(Icons.cloud_off, size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text('合集没拉到：$_error', style: TextStyle(fontSize: 14, color: c.ink)),
          const SizedBox(height: 14),
          Center(
            child: TextButton(onPressed: _load, child: const Text('重试')),
          ),
        ],
      );
    }
    if (_all.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
        children: <Widget>[
          Icon(Icons.collections_bookmark_outlined, size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text('还没有合集', style: TextStyle(fontSize: 15, color: c.ink)),
          const SizedBox(height: 8),
          Text(
            '合集和系列不是一回事：系列是同一部作品的各卷，合集是你自己在网页端'
            '「合集管理」里挑出来的一组，可以混装不同作品。'
            '建好之后这里就会出现。',
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.7),
          ),
        ],
      );
    }

    final items = _visible;
    return RefreshIndicator(
      onRefresh: _load,
      color: c.accent,
      child: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(child: _kindChips(c)),
          if (items.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
                child: Text(
                  '没有${_kind == 'comic' ? '漫画' : '小说'}类型的合集',
                  style: TextStyle(fontSize: 13.5, color: c.sub),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              sliver: SliverGrid(
                // 2 列大卡：和系列页的 3 列小卡拉开区别，一眼能看出是另一种东西
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 16,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.58,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, i) => _GroupCard(
                    group: items[i],
                    headers: _headers,
                    onTap: () => context.push('/collections/${items[i].id}'),
                  ),
                  childCount: items.length,
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  Widget _kindChips(AppColors c) {
    const kinds = <(String, String)>[
      ('', '全部'),
      ('comic', '漫画'),
      ('novel', '小说'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Row(
        children: <Widget>[
          for (final (value, label) in kinds) ...<Widget>[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _kind = value),
              child: Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: _kind == value ? c.accent : c.fill,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: _kind == value ? c.accent : c.outer,
                  ),
                ),
                child: Text(
                  '$label ${_countOf(value)}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: _kind == value
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: _kind == value ? Colors.white : c.ink,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 合集卡：竖封面 + 名字 + 「3 本 · 漫画」
class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.group,
    required this.headers,
    required this.onTap,
  });

  final ComicGroup group;
  final Map<String, String> headers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = (api == null || !group.hasCover)
        ? ''
        : api.absolute(group.coverUrl);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (coverUrl.isEmpty)
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[
                            c.accentLight.withValues(alpha: 0.55),
                            c.accentDeep.withValues(alpha: 0.55),
                          ],
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.collections_bookmark_rounded,
                        size: 30,
                        color: Colors.white.withValues(alpha: 0.85),
                      ),
                    )
                  else
                    CoverImage(url: coverUrl, headers: headers),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x8C0F1115),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${group.comicCount} 本',
                        style: const TextStyle(
                          fontSize: 10,
                          height: 1.1,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          // 名字放在卡外面：很多封面本身压着一堆字，叠在图上根本看不清
          Text(
            group.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            group.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: c.sub),
          ),
        ],
      ),
    );
  }
}
