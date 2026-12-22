import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/session_scope.dart';
import '../core/theme.dart';
import 'cover.dart';

/// 列表视图下的一行：封面 + 标题 + 作者 + 一条进度。
/// 网格视图用 [ComicTile]，两者共用同一份 [ComicBrief]。
///
/// 封面按 2:3 给到 78×109（原来 62×86，用户要求再放大），进度条撑满文字列
/// 整宽——列表本来就是「一眼扫进度」的形态，短条在这里没有信息量。
class ComicRow extends StatelessWidget {
  const ComicRow({
    super.key,
    required this.comic,
    required this.headers,
    required this.onTap,
    this.onLongPress,
    this.selected = false,
    this.selecting = false,
  });

  final ComicBrief comic;
  final Map<String, String> headers;
  final VoidCallback onTap;

  /// 长按进入多选（书架批量操作）
  final VoidCallback? onLongPress;

  final bool selected;
  final bool selecting;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 5, 12, 5),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            // 每行一张背景卡：白底 + 描边 + 柔阴影，行与行的分割靠卡片间隙，
            // 不再画通栏细线
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            // 多选模式下左侧固定让出 28dp：选中是实心勾，未选中是空心圈，
            // 宽度固定所以勾选时文字不会左右跳
            if (selecting)
              SizedBox(
                width: 28,
                child: Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked,
                  size: 20,
                  color: selected ? c.accent : c.muted.withValues(alpha: 0.45),
                ),
              ),
            SizedBox(
              width: 78,
              height: 109,
              // 系列条目不能拿 `series-xxx` 去拼缩略图，用后端给的 coverUrl
              // （系列里第一本的封面）；没有才退回单本缩略图地址。
              child: Builder(
                builder: (BuildContext context) {
                  final api = SessionScope.of(context).api;
                  final url = comic.coverUrl.isNotEmpty
                      ? api.absolute(comic.coverUrl)
                      : api.thumbnailUrl(comic.id);
                  return Hero(
                    tag: 'comic-cover-${comic.id}',
                    child: CoverImage(url: url, headers: headers, radius: 8),
                  );
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    comic.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      height: 1.3,
                      color: c.ink,
                    ),
                  ),
                  if ((comic.author ?? '').isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      comic.author!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: c.sub),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          _meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.sub),
                        ),
                      ),
                      if (comic.isFavorite)
                        const Icon(
                          Icons.favorite,
                          size: 13,
                          color: Color(0xFFF43F5E),
                        ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: comic.progress,
                      minHeight: 5,
                      backgroundColor: c.line,
                      valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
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
    final pct = comic.progress > 0.001
        ? '${(comic.progress * 100).round()}%'
        : '';
    if (comic.isOnline && comic.sourceName.isNotEmpty) {
      final tail = (count.isEmpty && pct.isEmpty)
          ? '未开始'
          : (count.isEmpty
                ? '已读 $pct'
                : (pct.isEmpty ? count : '$count · $pct'));
      return '${comic.sourceName} · $tail';
    }
    if (count.isEmpty && pct.isEmpty) return '未开始';
    if (count.isEmpty) return '已读 $pct';
    if (pct.isEmpty) return count;
    return '$count · $pct';
  }
}
