import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../../core/cache_usage.dart';
import '../../core/novel_cache.dart';
import '../../core/theme.dart';

/// 缓存管理独立页：封面缓存和小说缓存合并在这里，可分项清理或一次清空。
class CacheManagerPage extends StatefulWidget {
  const CacheManagerPage({super.key});

  @override
  State<CacheManagerPage> createState() => _CacheManagerPageState();
}

class _CacheManagerPageState extends State<CacheManagerPage> {
  static const int _coverLimit = 500 * 1024 * 1024;

  int _cover = 0;
  int _novel = 0;
  bool _loading = true;
  String _busy = '';
  String _note = '';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final cover = await coverCacheBytes();
    final novel = await NovelDiskCache.instance.totalBytes();
    if (!mounted) return;
    setState(() {
      _cover = cover;
      _novel = novel;
      _loading = false;
    });
  }

  Future<bool?> _confirm(String title, String body) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(
          body,
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _clearCover() async {
    if (_busy.isNotEmpty) return;
    final before = _cover;
    final ok = await _confirm(
      '清理封面缓存',
      '将删除当前已下载的封面图（约 ${formatCacheBytes(before)}）。'
          '清理后封面会重新从服务器加载，阅读进度和设置都不受影响。',
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = 'cover';
      _note = '';
    });
    try {
      // 只清 decode 缓存，不动 live images，否则屏幕上的封面会瞬间闪成灰块
      PaintingBinding.instance.imageCache.clear();
      await DefaultCacheManager().emptyCache();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = '';
        _note = '封面缓存清理失败，稍后再试';
      });
      return;
    }
    final after = await coverCacheBytes();
    if (!mounted) return;
    setState(() {
      _busy = '';
      _cover = after;
      _note = before > 0
          ? '已清理封面缓存 ${formatCacheBytes(before - after)}'
          : '封面缓存本来就是空的';
    });
  }

  Future<void> _clearNovel() async {
    if (_busy.isNotEmpty) return;
    final before = _novel;
    final ok = await _confirm(
      '清理小说缓存',
      '将删除已缓存的小说章节正文（约 ${formatCacheBytes(before)}）。'
          '清理后再次阅读会重新向服务器请求，阅读进度和设置都不受影响。',
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = 'novel';
      _note = '';
    });
    try {
      await NovelDiskCache.instance.clearAll();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = '';
        _note = '小说缓存清理失败，稍后再试';
      });
      return;
    }
    final after = await NovelDiskCache.instance.totalBytes();
    if (!mounted) return;
    setState(() {
      _busy = '';
      _novel = after;
      _note = before > 0
          ? '已清理小说缓存 ${formatCacheBytes(before - after)}'
          : '小说缓存本来就是空的';
    });
  }

  Future<void> _clearAll() async {
    if (_busy.isNotEmpty) return;
    final total = _cover + _novel;
    if (total <= 0) {
      setState(() => _note = '两类缓存都是空的');
      return;
    }
    final ok = await _confirm(
      '清理全部缓存',
      '将删除封面图（${formatCacheBytes(_cover)}）和小说章节正文（${formatCacheBytes(_novel)}），'
          '共 ${formatCacheBytes(total)}。清理后内容会在下次使用时重新下载，阅读进度和设置都不受影响。',
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = 'all';
      _note = '';
    });
    final coverBefore = _cover;
    final novelBefore = _novel;
    var coverAfter = coverBefore;
    var novelAfter = novelBefore;
    var failed = false;
    try {
      PaintingBinding.instance.imageCache.clear();
      await DefaultCacheManager().emptyCache();
      coverAfter = await coverCacheBytes();
    } catch (_) {
      failed = true;
    }
    try {
      await NovelDiskCache.instance.clearAll();
      novelAfter = await NovelDiskCache.instance.totalBytes();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _busy = '';
      _cover = coverAfter;
      _novel = novelAfter;
      final freed = (coverBefore - coverAfter) + (novelBefore - novelAfter);
      if (freed > 0) {
        _note = '已清理 ${formatCacheBytes(freed)}';
      } else if (failed) {
        _note = '缓存清理失败，稍后再试';
      } else {
        _note = '两类缓存都是空的';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final total = _cover + _novel;
    final totalLimit = _coverLimit + NovelDiskCache.maxTotalBytes;
    final anyBusy = _busy.isNotEmpty;

    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        elevation: 0,
        title: Text(
          '缓存管理',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        iconTheme: IconThemeData(color: c.ink),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading || anyBusy ? null : _reload,
            icon: Icon(Icons.refresh_rounded, color: c.sub),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: c.line),
                    boxShadow: c.cardShadow,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '当前总占用',
                                  style: TextStyle(fontSize: 11.5, color: c.sub),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  formatCacheBytes(total),
                                  style: TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w700,
                                    color: c.ink,
                                    height: 1.1,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            '上限 ${formatCacheBytes(totalLimit)}',
                            style: TextStyle(fontSize: 11.5, color: c.sub),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: totalLimit <= 0
                              ? 0
                              : (total / totalLimit).clamp(0.0, 1.0),
                          minHeight: 6,
                          backgroundColor: c.line,
                          valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                        ),
                      ),
                      if (_note.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          _note,
                          style: TextStyle(
                            fontSize: 12,
                            color: c.accent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
                  child: Text(
                    '可清理内容',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.sub,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                _CacheItemCard(
                  title: '封面缓存',
                  hint: '已下载的封面与插图，超出上限自动淘汰最久未看的',
                  bytes: _cover,
                  limit: _coverLimit,
                  busy: _busy == 'cover' || _busy == 'all',
                  enabled: !anyBusy && _cover > 0,
                  onClear: _clearCover,
                ),
                const SizedBox(height: 10),
                _CacheItemCard(
                  title: '小说缓存',
                  hint: '已读章节正文，跨会话保留；预取章节也会存在这里',
                  bytes: _novel,
                  limit: NovelDiskCache.maxTotalBytes,
                  busy: _busy == 'novel' || _busy == 'all',
                  enabled: !anyBusy && _novel > 0,
                  onClear: _clearNovel,
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: (anyBusy || total <= 0) ? null : _clearAll,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(46),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    backgroundColor: c.accent,
                    foregroundColor: Colors.white,
                  ),
                  child: Text(_busy == 'all' ? '清理中…' : '清理全部缓存'),
                ),
                const SizedBox(height: 14),
                Text(
                  '清理只会删除本地缓存副本，不会删除书架里的书和阅读进度。'
                  '封面和插图会在再次显示时自动重新下载，小说正文会在再次读到那一章时重新请求。',
                  style: TextStyle(fontSize: 11.5, color: c.sub, height: 1.6),
                ),
              ],
            ),
    );
  }
}

/// 单项缓存卡片：名称 + 说明 + 清理按钮 + 占用条
class _CacheItemCard extends StatelessWidget {
  const _CacheItemCard({
    required this.title,
    required this.hint,
    required this.bytes,
    required this.limit,
    required this.busy,
    required this.enabled,
    required this.onClear,
  });

  final String title;
  final String hint;
  final int bytes;
  final int limit;
  final bool busy;
  final bool enabled;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.sub,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: (busy || !enabled) ? null : onClear,
                style: TextButton.styleFrom(
                  foregroundColor: c.accent,
                  minimumSize: const Size(58, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: Text(busy ? '清理中…' : '清理'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: limit <= 0 ? 0 : (bytes / limit).clamp(0.0, 1.0),
                    minHeight: 5,
                    backgroundColor: c.line,
                    valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${formatCacheBytes(bytes)} / ${formatCacheBytes(limit)}',
                style: TextStyle(fontSize: 11.5, color: c.sub),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
