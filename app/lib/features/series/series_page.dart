import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';

/// P15 系列列表。
///
/// 只做「找到某个系列」：搜索 + 3 列网格 + 翻页。卷的展示在 [SeriesDetailPage]。
///
/// 注意概念区分（后端也是两套接口）：
/// - **系列** `/api/series`：后端按目录自动识别的作品集，ID 形如 `ser_xxx`，
///   一部作品一条，成员是它的各卷，不能跨作品。本页列的就是这个。
/// - **合集** `/api/groups`：用户手动编排的书单，数字 ID，可混装漫画、小说和系列。
///   入口是首页顶栏第一个图标（`/collections`），和本页没关系。
///
/// 首页顶栏原本放的是本页入口，2026-12-09 按用户要求换成合集了，
/// 现在本页没有直接入口，只能从路由 `/series` 进（系列详情仍从书架系列卡进）。
class SeriesListPage extends StatefulWidget {
  const SeriesListPage({super.key});

  @override
  State<SeriesListPage> createState() => _SeriesListPageState();
}

class _SeriesListPageState extends State<SeriesListPage> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  final List<SeriesSummary> _items = <SeriesSummary>[];
  Map<String, String> _headers = const <String, String>{};

  String _search = '';
  int _page = 1;
  int _total = 0;
  bool _started = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _error;

  /// 请求序号：搜索框连打时只让最后一次结果落地
  int _seq = 0;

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
      _fetch(reset: true);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 360) {
      _fetch(reset: false);
    }
  }

  Future<void> _fetch({required bool reset}) async {
    final session = SessionScope.of(context);
    final api = session.apiOrNull;
    if (api == null) return;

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
      final result = await api.seriesList(
        page: targetPage,
        pageSize: 24,
        search: _search,
      );
      final headers = await api.cookieHeaders();
      if (!mounted || seq != _seq) return;
      setState(() {
        if (reset) _items.clear();
        final seen = _items.map((s) => s.id).toSet();
        for (final s in result.items) {
          if (seen.add(s.id)) _items.add(s);
        }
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
    }
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      final next = value.trim();
      if (next == _search) return;
      setState(() => _search = next);
      _fetch(reset: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              '系列',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              _loading ? '正在加载' : '共 $_total 个系列',
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
          ],
        ),
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.outer),
              ),
              child: Row(
                children: <Widget>[
                  Icon(Icons.search, size: 18, color: c.sub),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: _onSearchChanged,
                      textInputAction: TextInputAction.search,
                      style: TextStyle(fontSize: 14, color: c.ink),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: '搜索系列名',
                        hintStyle: TextStyle(fontSize: 14, color: c.sub),
                      ),
                    ),
                  ),
                  if (_searchCtrl.text.isNotEmpty)
                    GestureDetector(
                      onTap: () {
                        _searchCtrl.clear();
                        _onSearchChanged('');
                      },
                      child: Icon(Icons.cancel, size: 16, color: c.sub),
                    ),
                ],
              ),
            ),
          ),
          Expanded(child: _buildBody(c)),
        ],
      ),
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
          Text('系列没拉到：$_error', style: TextStyle(fontSize: 14, color: c.ink)),
          const SizedBox(height: 14),
          Center(
            child: TextButton(
              onPressed: () => _fetch(reset: true),
              child: const Text('重试'),
            ),
          ),
        ],
      );
    }
    if (_items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
        children: <Widget>[
          Icon(Icons.collections_bookmark_outlined, size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text(
            _search.isEmpty ? '还没有系列' : '没有匹配「$_search」的系列',
            style: TextStyle(fontSize: 15, color: c.ink),
          ),
          const SizedBox(height: 8),
          Text(
            _search.isEmpty ? '同一个目录下放多本书，后端会自动聚成系列。' : '换个关键词试试。',
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.6),
          ),
        ],
      );
    }

    return RefreshIndicator(
      onRefresh: () => _fetch(reset: true),
      color: c.accent,
      child: CustomScrollView(
        controller: _scroll,
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.54,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final s = _items[index];
                return _SeriesTile(
                  series: s,
                  headers: _headers,
                  onTap: () =>
                      context.push('/series/${Uri.encodeComponent(s.id)}'),
                );
              }, childCount: _items.length),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
              child: Center(
                child: _loadingMore
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.accent,
                        ),
                      )
                    : Text(
                        _hasMore ? '上拉加载更多' : '共 $_total 个系列',
                        style: TextStyle(fontSize: 12, color: c.sub),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SeriesTile extends StatelessWidget {
  const _SeriesTile({
    required this.series,
    required this.headers,
    required this.onTap,
  });

  final SeriesSummary series;
  final Map<String, String> headers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = (api == null || series.coverComicId.isEmpty)
        ? ''
        : api.thumbnailUrl(series.coverComicId);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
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
                  CoverImage(url: coverUrl, headers: headers),
                Positioned(
                  left: 5,
                  top: 5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x85171115),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${series.itemCount} 卷',
                      style: const TextStyle(
                        fontSize: 10,
                        height: 1,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                if (series.isFavorite)
                  const Positioned(
                    left: 5,
                    bottom: 5,
                    child: Icon(
                      Icons.favorite,
                      size: 12,
                      color: Color(0xFFF43F5E),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            series.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: c.ink,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}
