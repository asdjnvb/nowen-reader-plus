import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/haptics.dart';
import '../core/session_scope.dart';
import '../core/theme.dart';
import 'cover.dart';
import 'cover_progress.dart';

/// 书库里的单本卡片（原型 P2 `.book`）。
///
/// 封面上的三个角标位置严格按原型：
/// - 左上 `rgba(15,17,21,.52)` 角标：小说 / N 话（系列卡也是 N 话）
/// - 右上 25×25 圆形收藏按钮（不再是进度环，进度改到底部）
/// - 底部主题紫进度条（与详情页同一条 [CoverProgressBar]，小卡片上去掉圆点把手）
class ComicTile extends StatefulWidget {
  const ComicTile({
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

  /// 多选模式下本张是否被选中
  final bool selected;

  /// 是否处于多选模式：盖一层遮罩、右上角出勾、隐藏收藏按钮
  final bool selecting;

  @override
  State<ComicTile> createState() => _ComicTileState();
}

class _ComicTileState extends State<ComicTile> {
  late bool _fav = widget.comic.isFavorite;
  bool _busy = false;

  @override
  void didUpdateWidget(ComicTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 列表刷新后以后端为准，但不要覆盖正在进行中的乐观状态
    if (!_busy && oldWidget.comic.isFavorite != widget.comic.isFavorite) {
      _fav = widget.comic.isFavorite;
    }
  }

  Future<void> _toggleFav() async {
    if (_busy) return;
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final comic = widget.comic;
    final next = !_fav;
    setState(() {
      _fav = next;
      _busy = true;
    });
    try {
      // 系列折叠卡的 id 是 `series-xxx`，单本接口认不出，必须走系列收藏
      final result = comic.isSeries
          ? (await api.toggleSeriesFavorite(comic.seriesId)).favorite
          : await api.toggleFavorite(comic.id);
      if (!mounted) return;
      Haptics.medium();
      setState(() {
        _fav = result;
        _busy = false;
      });
    } on ApiException {
      if (!mounted) return;
      // 失败回滚，避免界面显示已收藏但后端没变
      setState(() {
        _fav = !next;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final comic = widget.comic;
    final progress = comic.progress;
    final api = SessionScope.of(context).apiOrNull;
    final coverUrl = api == null
        ? ''
        : (comic.coverUrl.isNotEmpty
              ? api.absolute(comic.coverUrl)
              : api.thumbnailUrl(comic.id));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: Stack(
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    if (coverUrl.isEmpty)
                      Container(
                        decoration: BoxDecoration(
                          color: c.line.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      )
                    else
                      Hero(
                        tag: 'comic-cover-${comic.id}',
                        child: CoverImage(
                          url: coverUrl,
                          headers: widget.headers,
                        ),
                      ),
                    Positioned(
                      left: 5,
                      top: 5,
                      child: CoverBadge(label: _badgeText(comic)),
                    ),
                    // 在线书：封面左下角标显示来源书源名（原型 `.olbadge`）
                    if (comic.isOnline && comic.sourceName.isNotEmpty)
                      Positioned(
                        left: 5,
                        bottom: (progress > 0.001) ? 9 : 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x85171115),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            comic.sourceName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    // 系列卡的收藏是系列级（后端批量写到全部卷），走
                    // toggleSeriesFavorite；_toggleFav 里按 comic.isSeries 分流。
                    // 多选模式下心形让位给勾选角标，不再显示。
                    if (!widget.selecting)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: _FavButton(active: _fav, onTap: _toggleFav),
                      ),
                    if (progress > 0.001)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        // 封面是 10 圆角，进度条跟着裁一下，否则底角会露出直角
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(8),
                          ),
                          // 网格卡只有 115 宽，8dp 的条 + 圆点会显得很笨重：
                          // 压到 5dp、去掉把手、最小可见宽度收到 10dp
                          child: CoverProgressBar(
                            progress: progress,
                            height: 5,
                            showThumb: false,
                            minVisible: 10,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 7),
              Text(
                comic.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: c.ink,
                  height: 1.3,
                ),
              ),
            ],
          ),
          // 多选：不描边、不铺色块，只把封面压暗一点，再在右上角放一枚
          // 白底勾（未选中是空心白圈）。彩色封面上描紫边会显得很脏，
          // 白底勾在任何封面上都清晰。
          if (widget.selecting)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: widget.selected
                        ? Colors.black.withValues(alpha: 0.18)
                        : Colors.transparent,
                  ),
                ),
              ),
            ),
          if (widget.selecting)
            Positioned(
              right: 6,
              top: 6,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? Colors.white
                        : const Color(0x4D000000),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.selected
                          ? Colors.white
                          : const Color(0xD9FFFFFF),
                      width: 1.3,
                    ),
                  ),
                  child: widget.selected
                      ? Icon(Icons.check_rounded, size: 14, color: c.accent)
                      : null,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 封面左上角角标（原型 `.cov-ep`）。
  ///
  /// 口径（跟后端数据结构对齐）：
  /// - 系列卡：N 话 —— 后端 `comicCount` 是系列里的卷数，一卷即一话
  /// - epub 小说：N 章 —— epub 的 pages entries 就是章节，带标题
  /// - cbz 单本：N 页 —— 单本就是一堆图片，pageCount 是页数，
  ///   **绝不能拿它当话数**。书架走 `seriesView=true`，系列已经折叠成一条，
  ///   会单独出现的单本本来就不属于系列，所以统一显示「页」。
  static String _badgeText(ComicBrief comic) {
    if (comic.isSeries) return '${comic.volumeCount} 话';
    final chapters = comic.chapterCount ?? 0;
    if (comic.isNovel) {
      final count = chapters > 0 ? chapters : (comic.pageCount ?? 0);
      return count > 0 ? '$count 章' : '';
    }
    final pages = comic.pageCount ?? 0;
    if (pages <= 0) return '';
    return '$pages 页';
  }
}

/// 右上角收藏按钮（原型 `.cov-fav`）
class _FavButton extends StatelessWidget {
  const _FavButton({required this.active, required this.onTap});

  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 25,
        height: 25,
        decoration: const BoxDecoration(
          color: Color(0x66171A21),
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: Icon(
          active ? Icons.favorite : Icons.favorite_border,
          size: 14,
          color: active ? const Color(0xFFF43F5E) : const Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

/// 封面左上角角标：`rgba(15,17,21,.52)` + 10px 白字 + 圆角 6
class CoverBadge extends StatelessWidget {
  const CoverBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    if (label.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x85171115),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 10,
          height: 1,
          color: Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

/// 收藏角标：给列表行等没有按钮的地方用小圆点
class FavDot extends StatelessWidget {
  const FavDot({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: const BoxDecoration(
        color: Color(0x6615171B),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: const Icon(Icons.favorite, size: 11, color: Color(0xFFF43F5E)),
    );
  }
}
