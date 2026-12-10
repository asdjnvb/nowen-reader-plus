import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/download_service.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';
import '../../widgets/cover_progress.dart';
import '../../widgets/ui.dart';

/// P6 版式的系列详情。
///
/// 骨架完全照原型 `#p6`：
/// 356 头图（返回/收藏/更多 + 底部 3px 进度 + 23px 标题 + 元信息行）
/// → 继续阅读主按钮 → 分类 → 标签 → 简介 → 横向卷卡 → 操作卡。
class SeriesDetailPage extends StatefulWidget {
  const SeriesDetailPage({super.key, required this.seriesId});

  final String seriesId;

  @override
  State<SeriesDetailPage> createState() => _SeriesDetailPageState();
}

class _SeriesDetailPageState extends State<SeriesDetailPage> {
  SeriesDetail? _detail;
  Map<String, String> _headers = const <String, String>{};
  bool _started = false;
  bool _loading = true;
  String? _error;
  bool _descExpanded = false;
  bool _fav = false;
  bool _favBusy = false;

  /// 卷列表倒序（点「按卷序」翻转）
  bool _volumeDesc = false;
  bool _volumesExpanded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    final session = SessionScope.of(context);
    final api = session.apiOrNull;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await api.seriesDetail(widget.seriesId);
      final headers = await api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _headers = headers;
        _fav = detail.series.isFavorite;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        session.handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  /// 点卷 → 详情页；回来刷新，因为可能读了几页
  Future<void> _openComic(ComicBrief comic) async {
    await context.push('/comic/${Uri.encodeComponent(comic.id)}', extra: comic);
    if (mounted) _load();
  }

  /// 「继续阅读」直接进阅读器，跟详情页的入口保持同一套参数
  Future<void> _resume(SeriesVolume volume) async {
    final brief = volume.comic;
    if (brief.isNovel) {
      await context.push(
        '/read-novel/${Uri.encodeComponent(brief.id)}'
        '?title=${Uri.encodeComponent(brief.title)}'
        '&chapter=${brief.lastReadPage ?? 0}'
        '&ratio=${(brief.positionRatio ?? 0).toStringAsFixed(4)}',
      );
    } else {
      await context.push(
        '/read/${Uri.encodeComponent(brief.id)}'
        '?title=${Uri.encodeComponent(brief.title)}'
        '&page=${brief.lastReadPage ?? 0}',
      );
    }
    if (mounted) _load();
  }

  /// 分类胶囊 → 书架筛选。后端 `category` 只认 slug，先用中文名反查一次
  Future<void> _openCategory(String name) async {
    final api = SessionScope.of(context).apiOrNull;
    var key = name;
    if (api != null) {
      try {
        key = await api.categorySlug(name) ?? name;
      } on ApiException {
        // 反查失败就按名字试一次
      }
    }
    if (!mounted) return;
    context.push(
      '/library',
      extra: ComicFilter(category: key, scopeName: name),
    );
  }

  /// 标签胶囊 → 书架筛选（后端 `tags` 直接收标签名）
  void _openTag(String name) {
    context.push(
      '/library',
      extra: ComicFilter(tags: <String>[name], tagNames: <String>[name]),
    );
  }

  Future<void> _onAction(String label) async {
    final detail = _detail;
    if (label == '离线缓存') {
      if (detail == null || detail.volumes.isEmpty) {
        _tip('这个系列没有可缓存的卷');
        return;
      }
      final api = SessionScope.of(context).apiOrNull;
      var added = 0;
      for (final v in detail.volumes) {
        final t = DownloadService.instance.taskOf(v.comic.id);
        if (t != null && (t.status == DownloadStatus.done || t.isActive))
          continue;
        await DownloadService.instance.enqueue(
          comicId: v.comic.id,
          title: v.comic.title,
          coverUrl: api != null ? api.thumbnailUrl(v.comic.id) : '',
          kind: v.comic.isNovel ? 'novel' : 'comic',
        );
        added++;
      }
      _tip(added == 0 ? '本系列的书已在下载队列或已缓存' : '已把 $added 卷加入下载队列');
      return;
    }
    if (label == '刮削元数据') {
      final first = detail?.volumes.isEmpty ?? true
          ? null
          : detail!.volumes.first.comic;
      if (first == null) {
        _tip('这个系列没有可编辑的卷');
        return;
      }
      final changed = await context.push<bool>(
        '/comic/${Uri.encodeComponent(first.id)}/edit-meta',
      );
      if (changed == true && mounted) _load();
      return;
    }
    _tip('$label：还没接后端接口');
  }

  /// 系列收藏：后端会把状态批量写到该系列全部卷，任一卷已收藏则整体取消。
  /// 成功后本地同步新状态，失败回滚并提示。
  Future<void> _toggleFav() async {
    if (_favBusy) return;
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final previous = _fav;
    setState(() {
      _fav = !previous;
      _favBusy = true;
    });
    try {
      final result = await api.toggleSeriesFavorite(widget.seriesId);
      if (!mounted) return;
      setState(() => _fav = result.favorite);
      _tip(
        result.favorite
            ? '已收藏整个系列${result.count > 0 ? '（${result.count} 卷）' : ''}'
            : '已取消系列收藏',
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _fav = previous);
      _tip(e.message);
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  void _tip(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text, style: const TextStyle(fontSize: 13)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1600),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final detail = _detail;

    if (_loading && detail == null) {
      return Scaffold(
        backgroundColor: c.bg,
        body: Center(
          child: CircularProgressIndicator(strokeWidth: 2.4, color: c.accent),
        ),
      );
    }
    if (detail == null) {
      return Scaffold(
        backgroundColor: c.bg,
        appBar: AppBar(
          backgroundColor: c.bg,
          elevation: 0,
          title: const Text('系列'),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
          children: <Widget>[
            Icon(Icons.collections_bookmark_outlined, size: 34, color: c.sub),
            const SizedBox(height: 14),
            Text(
              '系列没打开：${_error ?? '未知错误'}',
              style: TextStyle(fontSize: 14, color: c.ink),
            ),
            const SizedBox(height: 14),
            Center(
              child: TextButton(onPressed: _load, child: const Text('重试')),
            ),
          ],
        ),
      );
    }

    final series = detail.series;
    final rawVolumes = detail.volumes;
    // 「按卷序」点一下就翻转，倒序时只影响展示，首卷（封面/作者兜底）仍取原序
    final volumes = _volumeDesc
        ? rawVolumes.reversed.toList(growable: false)
        : rawVolumes;
    final next = detail.nextUp;
    final first = rawVolumes.isEmpty ? null : rawVolumes.first.comic;
    final api = SessionScope.of(context).apiOrNull;

    final coverComicId = series.coverComicId.isNotEmpty
        ? series.coverComicId
        : (first?.id ?? '');
    final coverUrl = (api == null || coverComicId.isEmpty)
        ? ''
        : api.thumbnailUrl(coverComicId);

    // 系列层字段经常是空的（后端只扫到目录这一级），作者/标签这类
    // 信息退回首卷，比整行留白好。
    final author = series.author.isNotEmpty
        ? series.author
        : (first?.author ?? '');
    final meta = <String>[
      if (author.isNotEmpty) author,
      if (series.publisher.isNotEmpty) series.publisher,
      '${series.itemCount} 卷',
      if (series.fileSize > 0) _fmtSize(series.fileSize),
    ].join(' · ');

    final categories = series.categories.isNotEmpty
        ? series.categories
        : _splitGenres(
            series.genre.isNotEmpty ? series.genre : (first?.genre ?? ''),
          );
    final tags = series.tags.isNotEmpty
        ? series.tags
        : (first?.tags ?? const <String>[]);
    final desc = series.description.trim().isNotEmpty
        ? series.description.trim()
        : (first?.description.trim() ?? '');

    return Scaffold(
      backgroundColor: c.bg,
      body: RefreshIndicator(
        onRefresh: _load,
        color: c.accent,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: _Hero(
                title: series.title,
                meta: meta,
                coverUrl: coverUrl,
                headers: _headers,
                progress: series.progress,
                fav: _fav,
                onBack: () => Navigator.of(context).maybePop(),
                onFav: _toggleFav,
                onMore: () => _tip('书签 / 导出 / 标为已读 / 复制链接'),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: c.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: next == null ? null : () => _resume(next),
                          child: Text(
                            next == null
                                ? '还没有可读的卷'
                                : (next.comic.hasProgress ? '继续阅读' : '开始阅读'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        // 卷名单放一行小字，避免长名字把按钮撑破
                        if (next != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 7),
                            child: Text(
                              _volumeName(next),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: c.sub),
                            ),
                          ),
                      ],
                    ),
                    if (categories.isNotEmpty) ...<Widget>[
                      const SectionTitle(
                        '分类',
                        padding: EdgeInsets.fromLTRB(0, 16, 0, 6),
                      ),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: <Widget>[
                          for (final name in categories)
                            _Pill(
                              label: name,
                              onTap: () => _openCategory(name),
                            ),
                        ],
                      ),
                    ],
                    if (tags.isNotEmpty) ...<Widget>[
                      SectionTitle(
                        '标签',
                        action: '共 ${tags.length} 个',
                        padding: const EdgeInsets.fromLTRB(0, 16, 0, 6),
                      ),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: <Widget>[
                          for (final name in tags)
                            _Pill(label: name, onTap: () => _openTag(name)),
                        ],
                      ),
                    ],
                    if (desc.isNotEmpty) ...<Widget>[
                      const SectionTitle(
                        '简介',
                        padding: EdgeInsets.fromLTRB(0, 16, 0, 6),
                      ),
                      Text(
                        desc,
                        maxLines: _descExpanded ? null : 3,
                        overflow: _descExpanded ? null : TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.75,
                          color: c.text2,
                        ),
                      ),
                      if (desc.length > 60)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () =>
                              setState(() => _descExpanded = !_descExpanded),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _descExpanded ? '收起' : '展开',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.accentDeep,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 9),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 3,
                      height: 12,
                      margin: const EdgeInsets.only(right: 7),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[c.accentLight, c.accent],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '全部 ${volumes.length} 卷',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                          letterSpacing: -0.1,
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _volumeDesc = !_volumeDesc),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        child: Text(
                          _volumeDesc ? '倒序 ↓' : '按卷序 ↑',
                          style: TextStyle(fontSize: 12, color: c.sub),
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () =>
                          setState(() => _volumesExpanded = !_volumesExpanded),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: c.accentDeep.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              _volumesExpanded
                                  ? Icons.grid_view_rounded
                                  : Icons.grid_view_outlined,
                              size: 14,
                              color: c.accentDeep,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _volumesExpanded ? '收起' : '展开',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: c.accentDeep,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_volumesExpanded)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                sliver: SliverGrid(
                  // 3 列网格：格子宽度随屏宽走，高度按 2:3 封面 + 两行文字算，
                  // 避免不同分辨率下文字被压掉。
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 12,
                    mainAxisExtent:
                        (MediaQuery.sizeOf(context).width - 52) / 3 * 1.5 + 54,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final volume = volumes[index];
                    return _VolumeCard(
                      volume: volume,
                      headers: _headers,
                      onTap: () => _openComic(volume.comic),
                    );
                  }, childCount: volumes.length),
                ),
              )
            else
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 224,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                    itemCount: volumes.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final volume = volumes[index];
                      return _VolumeCard(
                        volume: volume,
                        headers: _headers,
                        onTap: () => _openComic(volume.comic),
                        width: 116,
                      );
                    },
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
                child: ValueListenableBuilder<List<DownloadTask>>(
                  valueListenable: DownloadService.instance.tasks,
                  builder: (context, _, _) {
                    final cached =
                        _detail?.volumes
                            .where(
                              (v) => DownloadService.instance.isDownloaded(
                                v.comic.id,
                              ),
                            )
                            .length ??
                        0;
                    final total = _detail?.volumes.length ?? 0;
                    return _ActionCard(
                      sourceHint: '本地文件',
                      cachedCount: cached,
                      totalCount: total,
                      onTap: _onAction,
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 后端 genre 是「强暴, NTR, 长篇」这种逗号串
  static List<String> _splitGenres(String raw) => raw
      .split(RegExp(r'[,，、/]'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList(growable: false);

  static String _fmtSize(int bytes) {
    if (bytes <= 0) return '';
    const units = <String>['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final text = value >= 100
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);
    return '$text ${units[unit]}';
  }
}

/// 卷的显示名：优先后端给的 label（具体卷名），退回书名，最后才是「第 N 卷」。
/// 去掉书名里常见的前缀方括号（作者名），避免名字太长挤掉整行。
String _volumeName(SeriesVolume volume) {
  var name = volume.label.trim();
  if (name.isEmpty) name = volume.comic.title.trim();
  if (name.isEmpty) return '第 ${volume.sortIndex + 1} 卷';
  // [作者] 书名 → 只留书名
  final bracket = name.indexOf(']');
  if (name.startsWith('[') && bracket > 0 && bracket < name.length - 1) {
    name = name.substring(bracket + 1).trim();
  }
  return name;
}

/// P6 头图：356 高，三层渐变压住状态栏和标题。
class _Hero extends StatelessWidget {
  const _Hero({
    required this.title,
    required this.meta,
    required this.coverUrl,
    required this.headers,
    required this.progress,
    required this.fav,
    required this.onBack,
    required this.onFav,
    required this.onMore,
  });

  final String title;
  final String meta;
  final String coverUrl;
  final Map<String, String> headers;
  final double progress;
  final bool fav;
  final VoidCallback onBack;
  final VoidCallback onFav;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return SizedBox(
      height: 356,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (coverUrl.isEmpty)
            Container(color: c.accentDeep)
          else
            CachedNetworkImage(
              imageUrl: coverUrl,
              httpHeaders: headers,
              fit: BoxFit.cover,
              placeholder: (_, _) => Container(color: c.accentDeep),
              errorWidget: (_, _, _) => Container(color: c.accentDeep),
            ),
          // 上 42% 压状态栏，中间透明，下 82% 托住标题
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.42),
                  Colors.black.withValues(alpha: 0.02),
                  Colors.black.withValues(alpha: 0.82),
                ],
                stops: const <double>[0, 0.34, 1],
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                child: Row(
                  children: <Widget>[
                    _RoundBtn(
                      icon: Icons.arrow_back_ios_new_rounded,
                      onTap: onBack,
                    ),
                    const Spacer(),
                    _RoundBtn(
                      icon: fav
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      color: const Color(0xFFF43F5E),
                      onTap: onFav,
                    ),
                    const SizedBox(width: 9),
                    _RoundBtn(icon: Icons.more_horiz_rounded, onTap: onMore),
                  ],
                ),
              ),
            ),
          ),
          // 底部阅读进度，跟单本详情页同一个组件
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: CoverProgressBar(progress: progress),
          ),
          Positioned(
            left: 18,
            right: 18,
            bottom: 18,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.28,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.84),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundBtn extends StatelessWidget {
  const _RoundBtn({
    required this.icon,
    required this.onTap,
    this.color = Colors.white,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.34),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18, color: color),
      ),
    );
  }
}

/// P6 的 `.hcard`：116 宽、封面 2:3、左上角标、底部细进度。
class _VolumeCard extends StatelessWidget {
  const _VolumeCard({
    required this.volume,
    required this.headers,
    required this.onTap,
    this.width,
  });

  final SeriesVolume volume;
  final Map<String, String> headers;
  final VoidCallback onTap;

  /// 横滑收起态固定 116；3 列网格展开态留空，由格子宽度决定。
  final double? width;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final api = SessionScope.of(context).apiOrNull;
    final comic = volume.comic;
    final pct = comic.progress;
    final pages = comic.pageCount ?? 0;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (api == null)
                    Container(color: c.line.withValues(alpha: 0.55))
                  else
                    CoverImage(
                      url: api.thumbnailUrl(comic.id),
                      headers: headers,
                      radius: 11,
                    ),
                  // 卷内是纯图片，只能按页数标；别把页数写成「话」
                  if (pages > 0)
                    Positioned(
                      left: 5,
                      top: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x850F1115),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '$pages 页',
                          style: const TextStyle(
                            fontSize: 10,
                            height: 1,
                            color: Colors.white,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                    ),
                  // 和首页书架网格卡用同一条进度条（含开关、配色、最小可见宽度）
                  if (pct > 0.001)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(8),
                        ),
                        child: CoverProgressBar(
                          progress: pct,
                          height: 5,
                          showThumb: false,
                          minVisible: 10,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _volumeName(volume),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.2,
                fontWeight: FontWeight.w500,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              statusText(pct),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: pct > 0.001 && pct < 0.999 ? c.accent : c.sub,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String statusText(double pct) {
    if (pct >= 0.999) return '已读';
    if (pct > 0.001) return '在读 ${(pct * 100).round()}%';
    return '未读';
  }
}

/// P6 底部操作卡：离线缓存 / 刮削元数据 / 数据来源。
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.sourceHint,
    required this.onTap,
    this.cachedCount = 0,
    this.totalCount = 0,
  });

  final String sourceHint;
  final void Function(String label) onTap;
  final int cachedCount;
  final int totalCount;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          _ActRow(
            icon: Icons.download_rounded,
            label: '离线缓存',
            hint: totalCount == 0
                ? '未缓存'
                : (cachedCount == totalCount
                      ? '全部已缓存'
                      : '$cachedCount/$totalCount 已缓存'),
            onTap: () => onTap('离线缓存'),
          ),
          Divider(height: 1, thickness: 1, color: c.line),
          _ActRow(
            icon: Icons.auto_awesome_outlined,
            label: '刮削元数据',
            hint: '可编辑',
            onTap: () => onTap('刮削元数据'),
          ),
          Divider(height: 1, thickness: 1, color: c.line),
          _ActRow(
            icon: Icons.description_outlined,
            label: '数据来源',
            hint: sourceHint,
            onTap: () => onTap('数据来源'),
          ),
        ],
      ),
    );
  }
}

class _ActRow extends StatelessWidget {
  const _ActRow({
    required this.icon,
    required this.label,
    required this.hint,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        child: Row(
          children: <Widget>[
            Container(
              width: 27,
              height: 27,
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 15, color: c.accentDeep),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: c.ink,
                ),
              ),
            ),
            Text(hint, style: TextStyle(fontSize: 11, color: c.sub)),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: c.sub.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }
}

/// P6 `.pill`：12px、fill 底、outer 描边、全圆角。
class _Pill extends StatelessWidget {
  const _Pill({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.outer),
      ),
      child: Text(label, style: TextStyle(fontSize: 12, color: c.text2)),
    );

    if (onTap == null) return body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: body,
    );
  }
}
