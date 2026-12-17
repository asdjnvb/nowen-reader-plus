import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/cache_usage.dart';
import '../../core/download_service.dart';
import '../../core/offline_library.dart';
import '../../core/progress_sync.dart';
import '../../core/session.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';

/// 离线书架：集中管理下载到本机的漫画 / 小说。
///
/// 不依赖书库在线：连不上服务器时也能进入，点开即读本地文件；
/// 离线期间产生的阅读进度先记在本机，连上书库后自动同步。
class OfflineBookshelfPage extends StatefulWidget {
  const OfflineBookshelfPage({super.key});

  @override
  State<OfflineBookshelfPage> createState() => _OfflineBookshelfPageState();
}

class _OfflineBookshelfPageState extends State<OfflineBookshelfPage> {
  List<OfflineManifest> _items = const <OfflineManifest>[];
  int _totalBytes = 0;
  bool _loading = true;
  bool _clearing = false;
  bool _reconnecting = false;
  final Set<String> _deleting = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoSync());
  }

  Future<void> _load() async {
    final items = await OfflineLibrary.instance.all();
    var bytes = 0;
    for (final m in items) {
      bytes += m.totalBytes;
    }
    if (!mounted) return;
    setState(() {
      _items = items;
      _totalBytes = bytes;
      _loading = false;
    });
  }

  /// 打开页面时如果书库可用且有待同步进度，顺手补传一次
  Future<void> _autoSync() async {
    if (!mounted) return;
    final session = SessionScope.of(context);
    final api = session.apiOrNull;
    if (api == null || session.status != SessionStatus.ready) return;
    if (ProgressSync.instance.pendingCount == 0) return;
    await ProgressSync.instance.syncAll(api);
  }

  Future<void> _onRefresh() async {
    await _load();
    await _autoSync();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 2000),
        ),
      );
  }

  Future<void> _open(OfflineManifest m) async {
    final session = SessionScope.of(context);
    // 确保阅读器能拿到 ApiClient（本地书读 nowenoffline://，不走网络）
    if (session.apiOrNull == null) {
      await session.ensureOfflineClient();
    }
    if (!mounted) return;
    final entry = ProgressSync.instance.latestOf(m.comicId);
    final titleQ = Uri.encodeQueryComponent(m.title.isEmpty ? '未命名' : m.title);
    if (m.isNovel) {
      final buf = StringBuffer(
        '/read-novel/${Uri.encodeComponent(m.comicId)}?title=$titleQ',
      );
      if (entry != null && entry.isNovel) {
        buf.write('&chapter=${entry.page}');
        if (entry.ratio > 0) {
          buf.write('&ratio=${entry.ratio.toStringAsFixed(4)}');
        }
      }
      await context.push(buf.toString());
    } else {
      final buf = StringBuffer(
        '/read/${Uri.encodeComponent(m.comicId)}?title=$titleQ',
      );
      if (entry != null && !entry.isNovel && entry.page > 0) {
        buf.write('&page=${entry.page}');
      }
      await context.push(buf.toString());
    }
    if (mounted) await _load();
  }

  Future<void> _delete(OfflineManifest m) async {
    if (_clearing || _deleting.contains(m.comicId)) return;
    final c = context.colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除离线内容'),
        content: Text(
          '将删除《${m.title.isEmpty ? '未命名' : m.title}》下载到本机的离线文件'
          '（${formatCacheBytes(m.totalBytes)}）。\n'
          '删除后需要重新下载才能离线阅读，书架记录和阅读进度不受影响。',
          style: TextStyle(fontSize: 13.5, height: 1.55, color: c.sub),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFE5484D),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting.add(m.comicId));
    final freed = m.totalBytes;
    try {
      await DownloadService.instance.remove(m.comicId);
      if (!mounted) return;
      await SessionScope.of(context).apiOrNull?.refreshLocalIds();
      if (!mounted) return;
      setState(() {
        _deleting.remove(m.comicId);
        _items = _items
            .where((e) => e.comicId != m.comicId)
            .toList(growable: false);
        _totalBytes = _totalBytes > freed ? _totalBytes - freed : 0;
      });
      _toast('已删除，释放 ${formatCacheBytes(freed)}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting.remove(m.comicId));
      _toast('删除失败：$e');
    }
  }

  Future<void> _clearAll() async {
    if (_clearing || _items.isEmpty || _deleting.isNotEmpty) return;
    final count = _items.length;
    final bytes = _totalBytes;
    final c = context.colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空离线内容'),
        content: Text(
          '将删除全部 $count 本离线文件（约 ${formatCacheBytes(bytes)}）。\n'
          '删除后需要重新下载才能离线阅读，书架记录和阅读进度不受影响。',
          style: TextStyle(fontSize: 13.5, height: 1.55, color: c.sub),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFE5484D),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('全部删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    final targets = List<OfflineManifest>.from(_items);
    var removed = 0;
    for (final m in targets) {
      try {
        await DownloadService.instance.remove(m.comicId);
        removed++;
      } catch (_) {}
    }
    if (!mounted) return;
    await SessionScope.of(context).apiOrNull?.refreshLocalIds();
    await _load();
    if (!mounted) return;
    setState(() => _clearing = false);
    _toast(
      removed == count
          ? '已清空 $removed 本离线书，释放 ${formatCacheBytes(bytes)}'
          : '已删除 $removed / $count 本',
    );
  }

  Future<void> _retrySync() async {
    if (_reconnecting) return;
    final session = SessionScope.of(context);
    var api = session.apiOrNull;
    var reconnected = false;
    if (session.status != SessionStatus.ready || api == null) {
      final saved = session.config.baseUrl;
      if (saved == null || saved.isEmpty) {
        _toast('还没有配置书库地址，请返回连接页填写');
        return;
      }
      setState(() => _reconnecting = true);
      await session.connect(saved, remember: false);
      if (!mounted) return;
      setState(() => _reconnecting = false);
      if (session.status != SessionStatus.ready) {
        _toast('还是连不上书库，稍后会自动重试');
        return;
      }
      api = session.apiOrNull;
      reconnected = true;
    }
    if (api == null) return;
    final before = ProgressSync.instance.pendingCount;
    final n = await ProgressSync.instance.syncAll(api);
    if (!mounted) return;
    if (n > 0) {
      _toast('已同步 $n 条阅读进度到书库');
    } else if (reconnected) {
      _toast('已连上书库，正在同步进度');
    } else if (ProgressSync.instance.pendingCount > 0) {
      _toast(ProgressSync.instance.lastError.value ?? '暂时无法同步，稍后会自动重试');
    } else if (before == 0) {
      _toast('阅读进度已是最新');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = c.dark ? c.accentLight : c.accent;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: c.ink, size: 19),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/library');
            }
          },
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '离线书架',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            if (!_loading && _items.isNotEmpty)
              Text(
                '${_items.length} 本 · ${formatCacheBytes(_totalBytes)}',
                style: TextStyle(fontSize: 11, color: c.sub),
              ),
          ],
        ),
        actions: <Widget>[
          if (!_loading && _items.isNotEmpty)
            TextButton(
              onPressed: _clearing || _deleting.isNotEmpty ? null : _clearAll,
              style: TextButton.styleFrom(
                foregroundColor: c.sub,
                textStyle: const TextStyle(fontSize: 13),
              ),
              child: Text(_clearing ? '清空中…' : '清空'),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : RefreshIndicator(
              color: accent,
              onRefresh: _onRefresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                children: <Widget>[
                  _buildSyncCard(c, accent),
                  const SizedBox(height: 14),
                  if (_items.isEmpty)
                    _EmptyOffline(colors: c, accent: accent)
                  else
                    for (final m in _items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _OfflineBookCard(
                          manifest: m,
                          progress: ProgressSync.instance.latestOf(m.comicId),
                          deleting: _deleting.contains(m.comicId) || _clearing,
                          colors: c,
                          accent: accent,
                          onTap: () => _open(m),
                          onDelete: () => _delete(m),
                        ),
                      ),
                  const SizedBox(height: 4),
                  Text(
                    '点开即读本机文件，不请求书库；离线期间看的新进度会先记在本机，连上书库后自动同步。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.55,
                      color: c.sub,
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildSyncCard(AppColors c, Color accent) {
    final session = SessionScope.of(context);
    final online = session.status == SessionStatus.ready;
    return ValueListenableBuilder<List<ReadingProgressEntry>>(
      valueListenable: ProgressSync.instance.entries,
      builder: (context, all, _) {
        final pending = all.where((e) => !e.synced).length;
        return ValueListenableBuilder<bool>(
          valueListenable: ProgressSync.instance.syncing,
          builder: (context, syncing, _) => ValueListenableBuilder<String?>(
            valueListenable: ProgressSync.instance.lastError,
            builder: (context, error, _) {
              final String title;
              final String desc;
              final IconData icon;
              if (syncing) {
                title = '正在同步阅读进度…';
                desc = pending > 0
                    ? '还有 $pending 条待提交，完成后自动更新'
                    : '正在把本地进度提交到书库';
                icon = Icons.sync_rounded;
              } else if (pending == 0) {
                title = '阅读进度已同步';
                desc = '离线阅读的进度在连上书库后也会自动补传';
                icon = Icons.cloud_done_outlined;
              } else if (error != null) {
                title = '有 $pending 条阅读进度待同步';
                desc = error;
                icon = Icons.cloud_off_rounded;
              } else if (!online) {
                title = '当前离线 · $pending 条进度待同步';
                desc = '连上书库后会自动同步，无需手动操作';
                icon = Icons.wifi_off_rounded;
              } else {
                title = '有 $pending 条阅读进度待同步';
                desc = '点右侧按钮立即同步，或稍后自动提交';
                icon = Icons.sync_problem_rounded;
              }
              return Container(
                padding: const EdgeInsets.fromLTRB(13, 12, 10, 12),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: pending > 0
                        ? accent.withValues(alpha: 0.28)
                        : c.line,
                  ),
                  boxShadow: c.cardShadow,
                ),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: c.dark ? 0.22 : 0.11),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(icon, size: 18, color: accent),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            desc,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.35,
                              color: c.sub,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (pending > 0) ...<Widget>[
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: syncing || _reconnecting ? null : _retrySync,
                        style: TextButton.styleFrom(
                          foregroundColor: accent,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        child: Text(
                          _reconnecting
                              ? '连接中…'
                              : (syncing
                                    ? '同步中…'
                                    : (online ? '立即同步' : '重连并同步')),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _MiniCover extends StatelessWidget {
  const _MiniCover({
    required this.manifest,
    required this.colors,
    required this.accent,
  });

  final OfflineManifest manifest;
  final AppColors colors;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final novel = manifest.isNovel;
    return Container(
      width: 54,
      height: 72,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            accent.withValues(alpha: colors.dark ? 0.30 : 0.20),
            accent.withValues(alpha: colors.dark ? 0.10 : 0.05),
          ],
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Stack(
        children: <Widget>[
          Center(
            child: Icon(
              novel ? Icons.menu_book_rounded : Icons.photo_library_rounded,
              size: 25,
              color: accent,
            ),
          ),
          Positioned(
            right: 5,
            bottom: 4,
            child: Text(
              novel ? '小说' : '漫画',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: accent.withValues(alpha: 0.9),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OfflineBookCard extends StatelessWidget {
  const _OfflineBookCard({
    required this.manifest,
    required this.progress,
    required this.deleting,
    required this.colors,
    required this.accent,
    required this.onTap,
    required this.onDelete,
  });

  final OfflineManifest manifest;
  final ReadingProgressEntry? progress;
  final bool deleting;
  final AppColors colors;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final m = manifest;
    final title = m.title.isEmpty ? '未命名' : m.title;
    final countLabel = m.isNovel
        ? '${m.chapters.length} 章'
        : '${m.pages.length} 页';
    final entry = progress;
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: deleting ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _MiniCover(manifest: m, colors: c, accent: accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const SizedBox(height: 1),
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${m.isNovel ? '小说' : '漫画'} · $countLabel · ${formatCacheBytes(m.totalBytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.sub),
                      ),
                      const SizedBox(height: 9),
                      if (entry != null) ...<Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: entry.ratio.clamp(0.0, 1.0),
                                  minHeight: 4,
                                  backgroundColor: c.line,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    accent,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '已读 ${(entry.ratio * 100).round()}%',
                              style: TextStyle(fontSize: 11, color: c.sub),
                            ),
                          ],
                        ),
                      ] else
                        Text(
                          '尚未开始阅读',
                          style: TextStyle(fontSize: 11, color: c.muted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 2),
                if (deleting)
                  Padding(
                    padding: const EdgeInsets.all(11),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: accent,
                      ),
                    ),
                  )
                else
                  IconButton(
                    tooltip: '删除离线内容',
                    onPressed: onDelete,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: c.sub,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyOffline extends StatelessWidget {
  const _EmptyOffline({required this.colors, required this.accent});

  final AppColors colors;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 34, 22, 32),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: c.dark ? 0.20 : 0.10),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Icon(Icons.offline_bolt_rounded, size: 26, color: accent),
          ),
          const SizedBox(height: 14),
          Text(
            '还没有离线书',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '在作品或系列详情页点「离线缓存」，下载完成后会出现在这里，断网也能直接打开阅读。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, height: 1.6, color: c.sub),
          ),
        ],
      ),
    );
  }
}
