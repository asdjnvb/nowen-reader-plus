import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/comic_tile.dart';
import '../../widgets/ui.dart';

/// P2「继续阅读 · 全部 ›」的落地页：最近读过的书，按最近阅读排序。
///
/// 书架首页只横向展示前 10 本，剩下的一屏看全。
class ContinuePage extends StatefulWidget {
  const ContinuePage({super.key});

  @override
  State<ContinuePage> createState() => _ContinuePageState();
}

class _ContinuePageState extends State<ContinuePage> {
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
      final session = SessionScope.of(context);
      final list = await session.api.continueReading(limit: 60);
      final headers = await session.api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _items = list;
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
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 6,
        title: const Text(
          '继续阅读',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: c.accent,
        child: _buildBody(c),
      ),
    );
  }

  Widget _buildBody(AppColors c) {
    if (_loading)
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));

    if (_error != null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
        children: <Widget>[
          ErrorBanner(_error!),
          const SizedBox(height: 16),
          PrimaryButton(label: '重试', onPressed: _load),
        ],
      );
    }

    if (_items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
        children: <Widget>[
          Icon(Icons.auto_stories_outlined, size: 34, color: c.sub),
          const SizedBox(height: 14),
          Text('还没有读过任何书', style: TextStyle(fontSize: 15, color: c.ink)),
          const SizedBox(height: 8),
          Text(
            '从书架打开一本读几页，这里就会出现接续入口。',
            style: TextStyle(fontSize: 13, color: c.sub, height: 1.6),
          ),
        ],
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 132,
        mainAxisSpacing: 18,
        crossAxisSpacing: 12,
        childAspectRatio: 0.54,
      ),
      itemCount: _items.length,
      itemBuilder: (context, i) {
        final comic = _items[i];
        return ComicTile(
          comic: comic,
          headers: _headers,
          onTap: () async {
            // 继续阅读已合并系列：系列卡进系列详情，单本进详情
            if (comic.isSeries) {
              await context.push(
                '/series/${Uri.encodeComponent(comic.seriesId)}',
              );
            } else {
              await context.push(
                '/comic/${Uri.encodeComponent(comic.id)}',
                extra: comic,
              );
            }
            if (mounted) _load();
          },
        );
      },
    );
  }
}
