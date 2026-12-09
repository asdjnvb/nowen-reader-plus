import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/session_scope.dart';
import '../core/theme.dart';
import 'cover.dart';

/// 列表视图下的一行：小封面 + 标题 + 作者 + 一条短进度。
/// 网格视图用 [ComicTile]，两者共用同一份 [ComicBrief]。
class ComicRow extends StatelessWidget {
  const ComicRow({
    super.key,
    required this.comic,
    required this.headers,
    required this.onTap,
  });

  final ComicBrief comic;
  final Map<String, String> headers;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.line.withValues(alpha: 0.55))),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 46,
              height: 62,
              child: CoverImage(
                url: SessionScope.of(context).api.thumbnailUrl(comic.id),
                headers: headers,
                radius: 6,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    comic.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      height: 1.32,
                      color: c.ink,
                    ),
                  ),
                  if ((comic.author ?? '').isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      comic.author!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: c.sub),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      SizedBox(
                        width: 58,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: comic.progress,
                            minHeight: 3,
                            backgroundColor: c.line,
                            valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: c.sub),
                        ),
                      ),
                      if (comic.isFavorite)
                        const Icon(Icons.favorite, size: 12, color: Color(0xFFF43F5E)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// `61 页 · 98%`；列表接口不一定给 chapterCount，退到页数再退到「未开始」。
  ///
  /// 单位跟封面角标完全一致：系列卡用卷数算「话」，epub 算「章」，
  /// cbz 单本算「页」——单本的 pageCount 是页数，不是话数。
  String get _meta {
    final String count;
    if (comic.isSeries) {
      final volumes = comic.volumeCount;
      count = volumes > 0 ? '$volumes 话' : '';
    } else if (comic.isNovel) {
      final chapters = comic.chapterCount ?? 0;
      final n = chapters > 0 ? chapters : (comic.pageCount ?? 0);
      count = n > 0 ? '$n 章' : '';
    } else {
      final pages = comic.pageCount ?? 0;
      count = pages > 0 ? '$pages 页' : '';
    }
    final pct = comic.progress > 0.001 ? '${(comic.progress * 100).round()}%' : '';
    if (comic.isOnline && comic.sourceName.isNotEmpty) {
      final tail = (count.isEmpty && pct.isEmpty)
          ? '未开始'
          : (count.isEmpty ? '已读 $pct' : (pct.isEmpty ? count : '$count · $pct'));
      return '${comic.sourceName} · $tail';
    }
    if (count.isEmpty && pct.isEmpty) return '未开始';
    if (count.isEmpty) return '已读 $pct';
    if (pct.isEmpty) return count;
    return '$count · $pct';
  }
}
