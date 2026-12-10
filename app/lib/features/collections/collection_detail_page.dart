import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/cover.dart';

/// 合集详情：这个合集里装了哪些书。
///
/// 后端一个合集可以同时装「单本」和「系列」，所以分两段显示：
/// 系列先出（横滑小卡，点进去是系列的卷列表），再列单本（网格）。
class CollectionDetailPage extends StatefulWidget {
  const CollectionDetailPage({super.key, required this.groupId});

  final int groupId;

  @override
  State<CollectionDetailPage> createState() => _CollectionDetailPageState();
}

class _CollectionDetailPageState extends State<CollectionDetailPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  ComicGroupDetail? _detail;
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
      final detail = await api.groupDetail(widget.groupId);
      final headers = await api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _detail = detail;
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

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final g = _detail?.group;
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
            Text(
              g?.name ?? '合集',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              g == null ? '正在加载' : _subtitle(g),
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
          ],
        ),
      ),
      body: _buildBody(c),
    );
  }

  String _subtitle(ComicGroup g) {
    final d = _detail;
    if (d == null) return g.subtitle;
    final parts = <String>['${d.comics.length} 本'];
    if (d.series.isNotEmpty) parts.add('${d.series.length} 个系列');
    // 详情接口不给 contentType，用 [ComicGroupDetail.typeLabel] 按内容推断
    parts.add(d.typeLabel);
    return parts.join(' · ');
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

    final d = _detail;
    if (d == null || d.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
        children: <Widget>[
          Icon(Icons.inbox_outlined, size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text('这个合集还是空的', style: TextStyle(fontSize: 15, color: c.ink)),
          const SizedBox(height: 8),
          Text(
            '去网页端「合集管理」往里面加几本书。',
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.7),
          ),
        ],
      );
    }

    final g = d.group;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = (api == null || !g.hasCover)
        ? ''
        : api.absolute(g.coverUrl);

    return RefreshIndicator(
      onRefresh: _load,
      color: c.accent,
      child: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 74,
                    height: 100,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: coverUrl.isEmpty
                          ? Container(color: c.line.withValues(alpha: 0.6))
                          : CoverImage(url: coverUrl, headers: _headers),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        // 本数和类型标题栏已经有了，这里只补作者 / 简介，
                        // 两个都没有就整块不渲染，免得同一句话写两遍
                        if (g.author.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              g.author.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: c.ink,
                                height: 1.5,
                              ),
                            ),
                          ),
                        if (g.description.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              g.description.trim(),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: c.sub,
                                height: 1.6,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (d.series.isNotEmpty)
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Text(
                      '系列 · ${d.series.length}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 208,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: d.series.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (context, i) => _SeriesMini(
                        series: d.series[i],
                        headers: _headers,
                        onTap: () => context.push(
                          '/series/${Uri.encodeComponent(d.series[i].id)}',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                '单本 · ${d.comics.length}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 132,
                mainAxisSpacing: 18,
                crossAxisSpacing: 12,
                childAspectRatio: 0.54,
              ),
              delegate: SliverChildBuilderDelegate((context, i) {
                final comic = d.comics[i];
                return ComicTile(
                  comic: comic,
                  headers: _headers,
                  onTap: () => _openComic(comic),
                );
              }, childCount: d.comics.length),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openComic(ComicBrief comic) async {
    await context.push('/comic/${Uri.encodeComponent(comic.id)}', extra: comic);
    if (mounted) _load();
  }
}

class _SeriesMini extends StatelessWidget {
  const _SeriesMini({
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
      child: SizedBox(
        width: 108,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    if (coverUrl.isEmpty)
                      Container(color: c.line.withValues(alpha: 0.6))
                    else
                      CoverImage(url: coverUrl, headers: headers),
                    Positioned(
                      left: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x8C0F1115),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          // 后端的 GroupSeriesItem 不给 itemCount，卷数只能靠
                          // 上游 `/api/series` 才有；这里拿不到就写「系列」
                          series.itemCount > 0 ? '${series.itemCount} 卷' : '系列',
                          style: const TextStyle(
                            fontSize: 9.5,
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
            const SizedBox(height: 6),
            Text(
              series.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, height: 1.3, color: c.ink),
            ),
          ],
        ),
      ),
    );
  }
}
