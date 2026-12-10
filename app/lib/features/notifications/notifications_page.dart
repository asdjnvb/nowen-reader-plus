import 'package:flutter/material.dart';

import '../../core/notice_center.dart';
import '../../core/theme.dart';

/// 站内通知列表：下载完成、导入完成、刮削结果都收在这里。
///
/// 不做系统推送 —— 自建服务端的阅读器大多在局域网里用，弹系统通知反而
/// 容易打扰；这里给一个可回看的队列就够，设置页只显示未读数。
class NotificationsPage extends StatelessWidget {
  const NotificationsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Text(
          '通知',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        actions: <Widget>[
          ValueListenableBuilder<List<AppNotice>>(
            valueListenable: NoticeCenter.items,
            builder: (context, list, _) {
              if (list.isEmpty) return const SizedBox.shrink();
              final hasUnread = list.any((n) => !n.read);
              return Row(
                children: <Widget>[
                  if (hasUnread)
                    TextButton(
                      onPressed: NoticeCenter.markAllRead,
                      child: Text(
                        '全部已读',
                        style: TextStyle(fontSize: 13, color: c.accent),
                      ),
                    ),
                  TextButton(
                    onPressed: () => _confirmClear(context),
                    child: Text(
                      '清空',
                      style: TextStyle(fontSize: 13, color: c.sub),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ValueListenableBuilder<List<AppNotice>>(
        valueListenable: NoticeCenter.items,
        builder: (context, list, _) {
          if (list.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.notifications_none_rounded,
                    size: 42,
                    color: c.muted,
                  ),
                  const SizedBox(height: 12),
                  Text('还没有通知', style: TextStyle(fontSize: 14, color: c.sub)),
                  const SizedBox(height: 6),
                  Text(
                    '下载完成、导入完成和刮削结果都会记在这里',
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                ],
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final n = list[index];
              return _NoticeRow(
                notice: n,
                onTap: () => NoticeCenter.markRead(n.id),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空通知'),
        content: const Text('所有通知都会被删掉，包括未读的。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok == true) await NoticeCenter.clear();
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({required this.notice, required this.onTap});

  final AppNotice notice;
  final VoidCallback onTap;

  static (IconData, Color) _iconOf(String kind) => switch (kind) {
    'download' => (Icons.download_done_rounded, const Color(0xFF3B82F6)),
    'import' => (Icons.move_to_inbox_rounded, const Color(0xFF10B981)),
    'scrape' => (Icons.auto_fix_high_rounded, const Color(0xFFF59E0B)),
    _ => (Icons.info_outline_rounded, const Color(0xFF6366F1)),
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (icon, tint) = _iconOf(notice.kind);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: notice.read ? c.line : c.accent.withValues(alpha: 0.35),
          ),
          boxShadow: c.cardShadow,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 17, color: tint),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          notice.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: notice.read
                                ? FontWeight.w500
                                : FontWeight.w700,
                            color: c.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _ago(notice.at),
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                      ),
                    ],
                  ),
                  if (notice.body.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      notice.body,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.55,
                        color: c.sub,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!notice.read)
              Container(
                margin: const EdgeInsets.only(left: 8, top: 4),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.accent,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 相对时间：刚刚 / N 分钟前 / N 小时前 / 昨天 / MM-dd
  static String _ago(DateTime at) {
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    if (diff.inDays == 1) return '昨天';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    final m = at.month.toString().padLeft(2, '0');
    final d = at.day.toString().padLeft(2, '0');
    return '$m-$d';
  }
}
