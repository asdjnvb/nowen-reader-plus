import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';

/// 推荐页：`GET /api/recommendations` 的可视化。
///
/// 顶栏九宫格之外的入口——首页顶栏的「推荐」图标点进来。支持：
/// - 类型筛选（全部 / 漫画 / 小说）
/// - 「看过的不推」开关（excludeRead）
/// - 换一批（shuffle seed）
class RecommendPage extends StatefulWidget {
  const RecommendPage({super.key});

  @override
  State<RecommendPage> createState() => _RecommendPageState();
}

class _RecommendPageState extends State<RecommendPage> {
  bool _loading = true;
  String _error = '';
  List<RecommendationItem> _items = const <RecommendationItem>[];

  /// 换一批的随机种子：0 = 首次加载固定结果，点「换一批」后每次换新
  int _seed = 0;
  String _contentType = '';
  bool _excludeRead = false;
  Map<String, String> _headers = const <String, String>{};
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool shuffle = false}) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final api = SessionScope.of(context).api;
      if (shuffle) {
        _seed = DateTime.now().millisecondsSinceEpoch % 0x7fffffff;
      }
      final headers = await api.cookieHeaders();
      if (!mounted) return;
      _headers = headers;
      final items = await api.recommendations(
        limit: 24,
        excludeRead: _excludeRead,
        contentType: _contentType,
        shuffle: shuffle,
        seed: _seed,
      );
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
      if (_scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = '推荐加载失败，请稍后再试';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text(
          '推荐',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '换一批',
            onPressed: _loading ? null : () => _load(shuffle: true),
            icon: Icon(Icons.casino_outlined, size: 20, color: c.sub),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: <Widget>[
                Expanded(child: _typeChips(c)),
                _excludeReadToggle(c),
              ],
            ),
          ),
          Expanded(
            child: _error.isNotEmpty
                ? _errorView(c)
                : _loading && _items.isEmpty
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : GridView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 132,
                          mainAxisSpacing: 18,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.54,
                        ),
                    itemCount: _items.length,
                    itemBuilder: (_, i) {
                      final it = _items[i];
                      return _RecCard(
                        item: it,
                        colors: c,
                        headers: _headers,
                        coverUrl: it.coverUrl.isEmpty
                            ? ''
                            : SessionScope.of(
                                context,
                              ).api.absolute(it.coverUrl),
                        onTap: () =>
                            context.push('/comic/${Uri.encodeComponent(it.id)}'),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _typeChips(AppColors c) {
    const kinds = <(String, String)>[('全部', ''), ('漫画', 'comic'), ('小说', 'novel')];
    return Row(
      children: <Widget>[
        for (final (label, value) in kinds) ...<Widget>[
          GestureDetector(
            onTap: () {
              if (_contentType == value) return;
              _contentType = value;
              _load();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                color: _contentType == value ? c.accent : c.fill,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: _contentType == value
                      ? const Color(0xFFFFFFFF)
                      : c.sub,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ],
    );
  }

  Widget _excludeReadToggle(AppColors c) {
    return GestureDetector(
      onTap: () {
        _excludeRead = !_excludeRead;
        _load();
      },
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _excludeRead ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: _excludeRead ? c.accent.withValues(alpha: 0.4) : c.line,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              _excludeRead
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked,
              size: 13,
              color: _excludeRead ? c.accentDeep : c.muted,
            ),
            const SizedBox(width: 5),
            Text(
              '看过的不推',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: _excludeRead ? c.accentDeep : c.sub,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorView(AppColors c) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.error_outline, size: 34, color: c.muted),
          const SizedBox(height: 10),
          Text(_error, style: TextStyle(fontSize: 13, color: c.sub)),
          const SizedBox(height: 14),
          TextButton(onPressed: _load, child: const Text('重试')),
        ],
      ),
    );
  }
}

/// 推荐卡：封面 + 标题 + 理由胶囊。理由优先用 AI 生成的自然语言，
/// 没有就映射机器标识（same_author → 同作者）。
class _RecCard extends StatelessWidget {
  const _RecCard({
    required this.item,
    required this.colors,
    required this.headers,
    required this.coverUrl,
    required this.onTap,
  });

  final RecommendationItem item;
  final AppColors colors;
  final Map<String, String> headers;
  final String coverUrl;
  final VoidCallback onTap;

  static const _reasonLabels = <String, String>{
    'similar_tags': '相似标签',
    'similar_genre': '相似题材',
    'same_author': '同作者',
    'same_category': '同分类',
    'tag_match': '标签相符',
    'genre_match': '题材相符',
    'highly_rated': '高分',
    'unread': '未读过',
    'recommended': '精选',
  };

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final reasons = <String>[
      if (item.aiReason.isNotEmpty) item.aiReason,
      for (final r in item.reasons)
        if (_reasonLabels[r] != null) _reasonLabels[r]!,
    ];
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Stack(
              children: <Widget>[
                SizedBox.expand(
                  child: CoverImage(url: coverUrl, headers: headers, radius: 10),
                ),
                if (reasons.isNotEmpty)
                  Positioned(
                    left: 6,
                    bottom: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xB3000000),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        reasons.first,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9.5,
                          color: Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              height: 1.3,
              fontWeight: FontWeight.w500,
              color: c.ink,
            ),
          ),
        ],
      ),
    );
  }
}
