import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';

/// P10b「阅读记录」：漫画 / 小说分开，按今天 / 更早分组。
///
/// 读完的书不单独分区，progress == 100% 的记录混在正常列表里。
class ReadingRecordsView extends StatefulWidget {
  const ReadingRecordsView({
    super.key,
    required this.records,
    required this.headers,
  });

  final List<ReadingRecord> records;
  final Map<String, String> headers;

  @override
  State<ReadingRecordsView> createState() => _ReadingRecordsViewState();
}

class _ReadingRecordsViewState extends State<ReadingRecordsView> {
  int _kind = 0; // 0 漫画 / 1 小说
  String _filter = 'all'; // all / reading / finished

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final comicCount = widget.records.where((r) => !r.isNovel).length;
    final novelCount = widget.records.length - comicCount;
    final all = widget.records.where((r) => r.isNovel == (_kind == 1)).toList();
    final filtered = all.where(_matchFilter).toList()
      ..sort((a, b) {
        final at = a.lastReadAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastReadAt?.millisecondsSinceEpoch ?? 0;
        return bt.compareTo(at);
      });

    final today = <ReadingRecord>[];
    final earlier = <ReadingRecord>[];
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    for (final r in filtered) {
      final t = r.lastReadAt;
      if (t != null && !t.isBefore(todayStart)) {
        today.add(r);
      } else {
        earlier.add(r);
      }
    }

    // 作为统计页外层 ListView 的一个child，这里不能再用 ListView：
    // 嵌套滚动视图在无限高约束下高度为 0，整页会空白。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: _KindChip(
                label: '漫画',
                count: comicCount,
                active: _kind == 0,
                colors: c,
                onTap: () => setState(() => _kind = 0),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _KindChip(
                label: '小说',
                count: novelCount,
                active: _kind == 1,
                colors: c,
                onTap: () => setState(() => _kind = 1),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '共 ${filtered.length} 条记录',
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
            PopupMenuButton<String>(
              initialValue: _filter,
              onSelected: (v) => setState(() => _filter = v),
              color: c.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              icon: Icon(Icons.filter_list, size: 18, color: c.sub),
              itemBuilder: (_) => <PopupMenuEntry<String>>[
                const PopupMenuItem<String>(value: 'all', child: Text('全部记录')),
                const PopupMenuItem<String>(
                  value: 'reading',
                  child: Text('在读'),
                ),
                const PopupMenuItem<String>(
                  value: 'finished',
                  child: Text('已读完'),
                ),
              ],
            ),
          ],
        ),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 72),
            child: Column(
              children: <Widget>[
                Icon(
                  Icons.history_toggle_off_outlined,
                  size: 32,
                  color: c.muted,
                ),
                const SizedBox(height: 12),
                Text(
                  '还没有${_kind == 0 ? '漫画' : '小说'}阅读记录',
                  style: TextStyle(fontSize: 13, color: c.sub),
                ),
              ],
            ),
          )
        else ...<Widget>[
          if (today.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            _SectionTitle(title: '今天', colors: c),
            for (final r in today)
              _RecordRow(record: r, colors: c, headers: widget.headers),
          ],
          if (earlier.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            _SectionTitle(title: '更早', colors: c),
            for (final r in earlier)
              _RecordRow(record: r, colors: c, headers: widget.headers),
          ],
          const SizedBox(height: 18),
          Text(
            '读完的书不单独分区，按 100% 混在记录里；\n同一系列的多卷已合并成一条',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
          ),
        ],
      ],
    );
  }

  bool _matchFilter(ReadingRecord r) => switch (_filter) {
    'reading' => !r.finished,
    'finished' => r.finished,
    _ => true,
  };
}

class _KindChip extends StatelessWidget {
  const _KindChip({
    required this.label,
    required this.count,
    required this.active,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool active;
  final AppColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? c.accent.withValues(alpha: 0.35) : c.line,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? c.accentDeep : c.text2,
              ),
            ),
            const SizedBox(width: 6),
            Text('$count', style: TextStyle(fontSize: 11.5, color: c.sub)),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, required this.colors});

  final String title;
  final AppColors colors;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: colors.ink,
      ),
    ),
  );
}

class _RecordRow extends StatelessWidget {
  const _RecordRow({
    required this.record,
    required this.colors,
    required this.headers,
  });

  final ReadingRecord record;
  final AppColors colors;
  final Map<String, String> headers;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final r = record;
    final index = (r.position - 1).clamp(0, 1 << 30);
    return InkWell(
      onTap: () {
        // 系列合并行点开进系列详情，不是某一卷
        if (r.isSeries) {
          context.push('/series/${Uri.encodeComponent(r.seriesId)}');
          return;
        }
        if (r.isNovel) {
          context.push(
            '/read-novel/${Uri.encodeComponent(r.id)}?chapter=$index',
          );
        } else {
          context.push('/read/${Uri.encodeComponent(r.id)}?page=$index');
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 46,
              height: 62,
              child: CoverImage(url: r.coverUrl, headers: headers, radius: 8),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    r.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: c.ink),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: <Widget>[
                      if (r.isSeries) ...<Widget>[
                        Container(
                          margin: const EdgeInsets.only(right: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: c.accentWash,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '系列',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                              color: c.accentDeep,
                            ),
                          ),
                        ),
                      ],
                      Flexible(
                        child: Text(
                          r.finished ? '已读完 · 100%' : _positionText(r),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.sub),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  _when(r.lastReadAt),
                  style: TextStyle(fontSize: 11, color: c.sub),
                ),
                if (r.duration >= 60) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '+${r.duration ~/ 60} 分',
                    style: TextStyle(
                      fontSize: 11,
                      color: const Color(0xFF0E9F6E),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _positionText(ReadingRecord r) {
    // 系列合并行：已读卷数 / 总卷数
    if (r.isSeries) {
      final total = r.volumeCount > 0 ? r.volumeCount : r.total;
      if (total <= 0) return '已读 ${r.position} 卷';
      return '已读 ${r.position} / $total 卷 · ${(r.progress * 100).round()}%';
    }
    final unit = r.isNovel ? '章' : '页';
    if (r.total <= 0) return '读到 ${r.position} $unit';
    return '第 ${r.position} / ${r.total} $unit · ${(r.progress * 100).round()}%';
  }

  static String _when(DateTime? t) {
    if (t == null) return '';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(DateTime(t.year, t.month, t.day)).inDays;
    final hm =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    if (diff == 0) {
      final minutes = now.difference(t).inMinutes;
      if (minutes >= 0 && minutes < 60) return '$minutes 分钟前';
      return hm;
    }
    if (diff == 1) return '昨天';
    if (diff < 7) return '$diff 天前';
    return '${t.month}-${t.day.toString().padLeft(2, '0')}';
  }
}
