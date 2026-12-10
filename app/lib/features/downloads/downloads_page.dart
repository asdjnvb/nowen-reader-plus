import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/download_service.dart';
import '../../core/offline_library.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

String _formatSize(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  if (n < 1024 * 1024 * 1024)
    return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(n / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// P14 下载管理：进行中 / 已完成 / 失败三个分段，带真实的下载队列控制。
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final DownloadService _svc = DownloadService.instance;

  @override
  void initState() {
    super.initState();
  }

  void _refreshOffline() {
    if (!mounted) return;
    setState(() {});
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
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: c.ink, size: 19),
          onPressed: () => context.pop(),
        ),
        title: Text(
          '下载管理',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
        ),
      ),
      body: ValueListenableBuilder<List<DownloadTask>>(
        valueListenable: _svc.tasks,
        builder: (context, tasks, _) {
          final active = tasks
              .where(
                (t) =>
                    t.status == DownloadStatus.queued ||
                    t.status == DownloadStatus.downloading ||
                    t.status == DownloadStatus.paused,
              )
              .toList();
          final done = tasks
              .where((t) => t.status == DownloadStatus.done)
              .toList();
          final others = tasks
              .where(
                (t) =>
                    t.status == DownloadStatus.failed ||
                    t.status == DownloadStatus.canceled,
              )
              .toList();
          return RefreshIndicator(
            color: c.accent,
            onRefresh: () async {
              _refreshOffline();
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: <Widget>[
                _SectionHeader(title: '进行中（${active.length}）'),
                if (active.isEmpty)
                  _EmptyCard(text: '没有正在下载的书')
                else
                  for (final t in active)
                    _ActiveCard(task: t, onChanged: _refreshOffline),
                const SizedBox(height: 8),
                _SectionHeader(
                  title: '已完成（${done.length}）',
                  trailing: done.isEmpty ? null : '共 ${_sizeOf(done)}',
                ),
                if (done.isEmpty)
                  _EmptyCard(text: '还没有离线书')
                else
                  _GroupCard(
                    children: <Widget>[
                      for (var i = 0; i < done.length; i++)
                        _DoneRow(
                          task: done[i],
                          divider: i != done.length - 1,
                          onChanged: _refreshOffline,
                        ),
                    ],
                  ),
                if (others.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  _SectionHeader(title: '失败 / 已取消（${others.length}）'),
                  _GroupCard(
                    children: <Widget>[
                      for (var i = 0; i < others.length; i++)
                        _OtherRow(
                          task: others[i],
                          divider: i != others.length - 1,
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                _SectionHeader(title: '设置'),
                _SettingsCard(),
              ],
            ),
          );
        },
      ),
    );
  }

  String _sizeOf(List<DownloadTask> tasks) {
    var n = 0;
    for (final t in tasks) {
      n += t.total > 0 ? t.total : t.downloaded;
    }
    return _formatSize(n);
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 9),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: c.sub,
            ),
          ),
          const Spacer(),
          if (trailing != null)
            Text(trailing!, style: TextStyle(fontSize: 11.5, color: c.muted)),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 22),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Center(
        child: Text(text, style: TextStyle(fontSize: 12.5, color: c.muted)),
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class _ActiveCard extends StatelessWidget {
  const _ActiveCard({required this.task, required this.onChanged});

  final DownloadTask task;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final active = task.status == DownloadStatus.downloading;
    final pct = (task.progress * 100).round();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              _Cover(url: task.coverUrl, seed: task.comicId, size: 46),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      task.status == DownloadStatus.paused
                          ? '已暂停 · $pct% · ${_formatSize(task.downloaded)}'
                          : task.status == DownloadStatus.queued
                          ? '排队中 · 等待开始'
                          : '$pct% · ${_speed(task.speed)} · 已下载 ${_formatSize(task.downloaded)}',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 11),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: task.total > 0 ? task.progress : null,
              minHeight: 5,
              backgroundColor: c.line,
              color: c.accent,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: _Btn(
                  label: active ? '暂停' : '继续',
                  onTap: () async {
                    if (active) {
                      await _svc.pause(task.comicId);
                    } else {
                      await _svc.resume(task.comicId);
                    }
                    onChanged();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _Btn(
                  label: '取消',
                  onTap: () async {
                    await _svc.cancel(task.comicId);
                    onChanged();
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  DownloadService get _svc => DownloadService.instance;

  static String _speed(int bytes) {
    if (bytes <= 0) return '计算中';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB/s';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }
}

class _DoneRow extends StatelessWidget {
  const _DoneRow({
    required this.task,
    required this.divider,
    required this.onChanged,
  });

  final DownloadTask task;
  final bool divider;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        border: divider ? Border(bottom: BorderSide(color: c.line)) : null,
      ),
      child: Row(
        children: <Widget>[
          _Cover(url: task.coverUrl, seed: task.comicId, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  task.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${_formatSize(task.total > 0 ? task.total : task.downloaded)} · 离线可读',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () {
              final route = task.kind == 'novel'
                  ? '/read-novel/${Uri.encodeComponent(task.comicId)}'
                  : '/read/${Uri.encodeComponent(task.comicId)}';
              context.push(route);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: c.accentWash,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '打开',
                style: TextStyle(fontSize: 11.5, color: c.accentDeep),
              ),
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: () async {
              final ok = await _confirmRemove(context, task.title);
              if (ok == true && context.mounted) {
                await DownloadService.instance.remove(task.comicId);
                onChanged();
              }
            },
            child: Icon(Icons.delete_outline, size: 18, color: c.muted),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmRemove(BuildContext context, String title) =>
      showDialog<bool>(
        context: context,
        builder: (ctx) {
          final c = ctx.colors;
          return AlertDialog(
            backgroundColor: c.card,
            title: Text('删除离线书', style: TextStyle(color: c.ink, fontSize: 16)),
            content: Text(
              '「$title」的本地缓存会被删除，之后需要重新下载才能离线阅读。',
              style: TextStyle(color: c.sub, fontSize: 13, height: 1.6),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('取消', style: TextStyle(color: c.muted)),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('删除', style: TextStyle(color: c.ink)),
              ),
            ],
          );
        },
      );
}

class _OtherRow extends StatelessWidget {
  const _OtherRow({required this.task, required this.divider});

  final DownloadTask task;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final failed = task.status == DownloadStatus.failed;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        border: divider ? Border(bottom: BorderSide(color: c.line)) : null,
      ),
      child: Row(
        children: <Widget>[
          Icon(
            failed ? Icons.error_outline : Icons.cancel_outlined,
            size: 20,
            color: c.muted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  task.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: c.ink),
                ),
                const SizedBox(height: 3),
                Text(
                  task.error ?? (failed ? '下载失败' : '已取消'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ],
            ),
          ),
          if (failed)
            TextButton(
              onPressed: () => DownloadService.instance.retry(task.comicId),
              child: Text(
                '重试',
                style: TextStyle(fontSize: 12, color: c.accent),
              ),
            ),
          IconButton(
            icon: Icon(Icons.delete_outline, size: 18, color: c.muted),
            onPressed: () => DownloadService.instance.remove(task.comicId),
          ),
        ],
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final svc = DownloadService.instance;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          ValueListenableBuilder<bool>(
            valueListenable: svc.wifiOnly,
            builder: (context, on, _) => ListTile(
              onTap: () => svc.setWifiOnly(!on),
              contentPadding: EdgeInsets.zero,
              title: Text(
                '仅 Wi-Fi 下载',
                style: TextStyle(fontSize: 13.5, color: c.ink),
              ),
              subtitle: Text(
                '开启后移动网络不会开始新任务',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              trailing: UiSwitch(
                value: on,
                onChanged: (v) => svc.setWifiOnly(v),
              ),
            ),
          ),
          Divider(height: 1, color: c.line),
          ValueListenableBuilder<int>(
            valueListenable: svc.maxBytes,
            builder: (context, limit, _) => ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                '缓存上限',
                style: TextStyle(fontSize: 13.5, color: c.ink),
              ),
              trailing: Text(
                '${_formatSize(limit)} ›',
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
              onTap: () => _pickLimit(context, limit),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickLimit(BuildContext context, int current) async {
    final c = context.colors;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: c.card,
        title: Text('缓存上限', style: TextStyle(fontSize: 15, color: c.ink)),
        children: <Widget>[
          for (final gb in <int>[1, 2, 5, 10, 20])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, gb * 1024 * 1024 * 1024),
              child: Row(
                children: <Widget>[
                  Text(
                    '$gb GB',
                    style: TextStyle(fontSize: 13.5, color: c.ink),
                  ),
                  if (gb * 1024 * 1024 * 1024 == current) ...<Widget>[
                    const Spacer(),
                    Icon(Icons.check, size: 17, color: c.accent),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) await DownloadService.instance.setMaxBytes(picked);
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.url, required this.seed, required this.size});

  final String url;
  final String seed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hue = seed.codeUnits.fold(0, (a, b) => a + b) % 360;
    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        gradient: LinearGradient(
          colors: [
            HSLColor.fromAHSL(1, hue / 360, .38, .68).toColor(),
            c.accentDeep,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );
    if (url.isEmpty || OfflineLibrary.instance.isLocalUri(url))
      return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  const _Btn({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: c.bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line),
        ),
        child: Center(
          child: Text(label, style: TextStyle(fontSize: 12.5, color: c.ink)),
        ),
      ),
    );
  }
}
