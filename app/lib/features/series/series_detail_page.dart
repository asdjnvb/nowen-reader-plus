import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/download_service.dart';
import '../../core/export_service.dart';
import '../../core/haptics.dart';
import '../../core/orientation.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';
import '../../widgets/cover_change_sheet.dart';
import '../../widgets/cover_progress.dart';
import '../../widgets/more_menu.dart';
import '../../widgets/move_to_library_dialog.dart';
import '../../widgets/share_dialog.dart';
import '../../widgets/ui.dart';
import '../detail/taxonomy_picker.dart';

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
  bool _exporting = false;

  /// 右上角「更多」浮窗的锚点（三点按钮）
  final GlobalKey _moreKey = GlobalKey();

  /// 更换封面后自增，作为封面 URL 查询参数绕过图片缓存
  int _coverNonce = 0;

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

  /// 头图「作者」→ 书架筛选（和单本详情页一样可点）
  void _openAuthor(String name) {
    context.push(
      '/library',
      extra: ComicFilter(author: name, scopeName: name),
    );
  }

  /// 头图「原作」→ 书架筛选（和单本详情页一样可点）
  void _openPublisher(String name) {
    context.push(
      '/library',
      extra: ComicFilter(publisher: name, scopeName: name),
    );
  }

  // ------------------------------------------------------------ 分类 / 标签维护
  // 和单本详情页（`detail_page.dart`）保持同一套交互：管理员长按移除、
  // 末尾「添加」胶囊新增。系列分类/标签接口都是整组覆盖，所以先组出完整列表再 PUT。

  bool get _canManage => SessionScope.of(context).user?.isAdmin ?? false;

  Future<bool> _confirmRemove(String kind, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('移除$kind'),
        content: Text('确定从本系列移除$kind「$name」吗？\n只解除这个系列的关联，不会删除$kind本身。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 分类名 → slug；后端保存接口要 slugs，详情里只有中文名。
  Future<List<String>> _categorySlugs(ApiClient api, List<String> names) async {
    final slugs = <String>[];
    for (final name in names) {
      final slug = await api.categorySlug(name);
      if (slug != null && slug.isNotEmpty && !slugs.contains(slug)) {
        slugs.add(slug);
      }
    }
    return slugs;
  }

  Future<void> _addCategory() async {
    final api = SessionScope.of(context).apiOrNull;
    final detail = _detail;
    if (api == null || detail == null) return;
    final current = detail.series.categories;
    final result = await CategoryPicker.show(
      context,
      api: api,
      current: current,
    );
    if (result == null || result.isEmpty || !mounted) return;
    try {
      final slugs = await _categorySlugs(api, current);
      for (final slug in result.slugs) {
        if (!slugs.contains(slug)) slugs.add(slug);
      }
      // 新建的分类要先落库拿到 slug，再挂到系列上
      for (final name in result.created) {
        final cat = await api.createCategory(name);
        if (cat.key.isNotEmpty && !slugs.contains(cat.key)) slugs.add(cat.key);
      }
      if (slugs.isEmpty) return;
      await api.setSeriesCategories(widget.seriesId, slugs);
      if (!mounted) return;
      Haptics.medium();
      _tipUndo(
        '已添加 ${result.slugs.length + result.created.length} 个分类',
        () async {
          final prev = await _categorySlugs(api, current);
          await api.setSeriesCategories(widget.seriesId, prev);
          if (mounted) await _load();
        },
      );
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '添加分类失败：${e.message}');
    }
  }

  Future<void> _removeCategory(String name) async {
    final api = SessionScope.of(context).apiOrNull;
    final detail = _detail;
    if (api == null || detail == null) return;
    if (!await _confirmRemove('分类', name) || !mounted) return;
    try {
      final remaining = detail.series.categories
          .where((n) => n != name)
          .toList(growable: false);
      final slugs = await _categorySlugs(api, remaining);
      await api.setSeriesCategories(widget.seriesId, slugs);
      if (!mounted) return;
      Haptics.medium();
      _tipUndo('已移除分类「$name」', () async {
        final prev = await _categorySlugs(api, detail.series.categories);
        await api.setSeriesCategories(widget.seriesId, prev);
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '移除分类失败：${e.message}');
    }
  }

  /// 页面上展示的标签（系列层为空时回退首卷，和 build 里一致）
  List<String> _currentTags() {
    final detail = _detail;
    if (detail == null) return const <String>[];
    final series = detail.series;
    if (series.tags.isNotEmpty) return series.tags;
    final first = detail.volumes.isEmpty ? null : detail.volumes.first.comic;
    return first?.tags ?? const <String>[];
  }

  Future<void> _addTag() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _detail == null) return;
    final current = _currentTags();
    final picked = await TagPicker.show(context, api: api, current: current);
    if (picked == null || picked.isEmpty || !mounted) return;
    try {
      final next = <String>[...current];
      for (final name in picked) {
        if (!next.contains(name)) next.add(name);
      }
      await api.setSeriesTags(widget.seriesId, next);
      if (!mounted) return;
      Haptics.medium();
      _tipUndo('已添加 ${picked.length} 个标签', () async {
        await api.setSeriesTags(widget.seriesId, current);
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '添加标签失败：${e.message}');
    }
  }

  Future<void> _removeTag(String name) async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null || _detail == null) return;
    if (!await _confirmRemove('标签', name) || !mounted) return;
    try {
      final next = _currentTags()
          .where((n) => n != name)
          .toList(growable: false);
      await api.setSeriesTags(widget.seriesId, next);
      if (!mounted) return;
      final prevTags = _currentTags();
      Haptics.medium();
      _tipUndo('已移除标签「$name」', () async {
        await api.setSeriesTags(widget.seriesId, prevTags);
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '移除标签失败：${e.message}');
    }
  }

  /// 三点菜单：贴着按钮展开「导出 / 分享 / 刷新」浮窗（不用底部弹窗）
  Future<void> _showMoreMenu() async {
    final action = await showMorePopover(context, anchor: _moreKey);
    if (action == null || !mounted) return;
    switch (action) {
      case MoreAction.export:
        await _exportVolumes();
      case MoreAction.share:
        await _openShare();
      case MoreAction.changeCover:
        await _changeCover();
      case MoreAction.moveToLibrary:
        await _moveToLibrary();
      case MoreAction.refresh:
        await _refreshPage();
    }
  }

  /// 更换系列封面：上传图片 / 第一张图（取首卷）/ 图片链接 / 恢复默认。
  Future<void> _changeCover() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final detail = _detail;
    if (detail == null) return;
    final action = await showCoverChangeSheet(context);
    if (action == null || !mounted) return;
    final firstId = detail.volumes.isEmpty
        ? null
        : detail.volumes.first.comic.id;
    if (action == 'upload') {
      final picked = await FilePicker.pickFiles(type: FileType.image);
      final path = picked.isEmpty ? null : picked.first.path;
      if (path == null || path.isEmpty || !mounted) return;
      try {
        await api.uploadSeriesCover(widget.seriesId, path);
      } on ApiException catch (e) {
        if (!mounted) return;
        _tip('更换封面失败：${e.message}');
        return;
      }
    } else if (action == 'url') {
      final url = await showCoverUrlDialog(context);
      if (url == null || !mounted) return;
      try {
        await api.updateSeriesCover(widget.seriesId, url: url);
      } on ApiException catch (e) {
        if (!mounted) return;
        _tip('更换封面失败：${e.message}');
        return;
      }
    } else {
      if (action == 'first' && (firstId == null || firstId.isEmpty)) {
        _tip('这个系列没有可分卷，无法取第一张图');
        return;
      }
      try {
        await api.updateSeriesCover(
          widget.seriesId,
          reset: action == 'reset',
          useFirstPage: action == 'first',
          comicId: action == 'first' ? firstId : null,
        );
      } on ApiException catch (e) {
        if (!mounted) return;
        _tip('更换封面失败：${e.message}');
        return;
      }
    }
    if (!mounted) return;
    final urls = <String>{
      api.thumbnailUrl('series_${widget.seriesId}'),
      if (detail.series.coverComicId.isNotEmpty)
        api.thumbnailUrl(detail.series.coverComicId),
    };
    for (final u in urls) {
      try {
        await DefaultCacheManager().removeFile(u);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _coverNonce++);
    await _load();
    if (mounted) _tip('封面已更新');
  }

  /// 转移书库（整部系列）：拉可写书库、排除源库，确认后整部转移。
  /// seriesId 不变，转移后刷新详情即可，各卷 ID 的变化由后端处理。
  Future<void> _moveToLibrary() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final detail = _detail;
    if (detail == null) {
      _tip('系列信息还没加载好');
      return;
    }
    if (detail.volumes.isEmpty) {
      _tip('这个系列没有可转移的卷');
      return;
    }
    List<LibraryInfo> libs;
    try {
      libs = await api.libraries();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip('读取书库失败：${e.message}');
      return;
    }
    if (!mounted) return;
    final sourceId = detail.series.libraryId;
    final targets = <LibraryRef>[
      for (final l in libs)
        if (l.id != sourceId && l.canManage && !l.locked && l.enabled)
          LibraryRef(id: l.id, name: l.name, typeLabel: l.typeLabel),
    ];
    if (targets.isEmpty) {
      _tip('没有可转移到的书库');
      return;
    }
    final choice = await showMoveToLibraryDialog(
      context,
      title: '转移书库（整部系列）',
      libraries: targets,
      showStrategy: false,
      count: detail.volumes.length,
    );
    if (choice == null || !mounted) return;
    try {
      final result = await api.moveSeriesToLibrary(
        widget.seriesId,
        choice.libraryId,
      );
      if (!mounted) return;
      _tip('已转移 ${result.count} 卷到「${choice.libraryName}」');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '转移失败：${e.message}');
    }
  }

  /// 刷新：重拉系列详情、卷列表与封面请求头
  Future<void> _refreshPage() async {
    await _load();
    if (!mounted || _detail == null) return;
    final err = _error;
    _tip(err != null && err.isNotEmpty ? err : '已刷新');
  }

  /// 分享整个系列：只读链接，可设有效期与是否允许下载
  Future<void> _openShare() async {
    final detail = _detail;
    if (detail == null) return;
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    await showShareDialog(
      context,
      api: api,
      seriesId: widget.seriesId,
      canManage: SessionScope.of(context).user?.isAdmin ?? false,
      title: detail.series.title,
    );
  }

  /// 导出：先勾选具体卷，再逐卷另存原文件
  Future<void> _exportVolumes() async {
    if (_exporting) return;
    final detail = _detail;
    final api = SessionScope.of(context).apiOrNull;
    if (detail == null || api == null) return;
    final picked = await _pickVolumes(
      title: '导出选中的卷',
      confirmLabel: '导出',
      hint: '逐卷导出原文件，保存位置由你选择',
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final targets = detail.volumes
        .where((v) => picked.contains(v.comic.id))
        .toList(growable: false);
    if (targets.isEmpty) return;
    setState(() => _exporting = true);
    _tip('正在准备导出文件…');
    var done = 0;
    try {
      for (final v in targets) {
        final saved = await ExportService.instance.exportComic(
          api: api,
          comicId: v.comic.id,
          title: v.comic.title,
          isNovel: v.comic.isNovel,
        );
        // 用户取消保存就停下，不再逐卷弹下一个保存框
        if (saved == null) break;
        done++;
      }
      if (!mounted) return;
      if (done == 0) {
        _tip('已取消导出');
      } else if (done < targets.length) {
        _tip('已导出 $done / ${targets.length} 卷，其余已取消');
      } else {
        _tip('已导出 $done 卷到所选位置');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      _tip(done > 0 ? '已导出 $done 卷，后续失败：${e.message}' : e.message);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// 打开卷选择对话框，返回勾选的 comicId 集合；取消返回 null。
  Future<Set<String>?> _pickVolumes({
    required String title,
    required String confirmLabel,
    String? hint,
    bool forCache = false,
  }) async {
    final detail = _detail;
    if (detail == null || detail.volumes.isEmpty) {
      _tip('这个系列没有可操作的卷');
      return null;
    }
    final api = SessionScope.of(context).apiOrNull;
    final svc = DownloadService.instance;
    final options = <_VolumeOption>[
      for (final v in detail.volumes)
        _VolumeOption(
          id: v.comic.id,
          name: _volumeName(v),
          coverUrl: api?.thumbnailUrl(v.comic.id) ?? '',
          isNovel: v.comic.isNovel,
          total: v.comic.total,
          status: forCache ? _cacheStatusOf(svc.taskOf(v.comic.id)) : '',
        ),
    ];
    return showDialog<Set<String>>(
      context: context,
      builder: (_) => _VolumePickDialog(
        title: title,
        hint: hint,
        confirmLabel: confirmLabel,
        options: options,
        headers: _headers,
      ),
    );
  }

  static String _cacheStatusOf(DownloadTask? t) {
    if (t == null) return '';
    return switch (t.status) {
      DownloadStatus.done => '已缓存',
      DownloadStatus.downloading => '缓存中',
      DownloadStatus.queued => '排队中',
      DownloadStatus.paused => '已暂停',
      DownloadStatus.failed => '缓存失败',
      _ => '',
    };
  }

  Future<void> _onAction(String label) async {
    final detail = _detail;
    if (label == '离线缓存') {
      if (detail == null || detail.volumes.isEmpty) {
        _tip('这个系列没有可缓存的卷');
        return;
      }
      final api = SessionScope.of(context).apiOrNull;
      // 不再强制缓存整部：先让用户勾选具体卷，只缓存勾中的
      final picked = await _pickVolumes(
        title: '选择要缓存的卷',
        confirmLabel: '缓存',
        hint: '只缓存勾选的卷，可稍后再补其它卷',
        forCache: true,
      );
      if (picked == null || picked.isEmpty || !mounted) return;
      var added = 0;
      var skipped = 0;
      for (final v in detail.volumes) {
        if (!picked.contains(v.comic.id)) continue;
        final t = DownloadService.instance.taskOf(v.comic.id);
        if (t != null && (t.status == DownloadStatus.done || t.isActive)) {
          skipped++;
          continue;
        }
        await DownloadService.instance.enqueue(
          comicId: v.comic.id,
          title: v.comic.title,
          coverUrl: api != null ? api.thumbnailUrl(v.comic.id) : '',
          kind: v.comic.isNovel ? 'novel' : 'comic',
        );
        added++;
      }
      if (!mounted) return;
      if (added == 0) {
        _tip('选中的卷已在下载队列或已缓存');
      } else {
        _tip('已把 $added 卷加入下载队列${skipped > 0 ? '（$skipped 卷已缓存）' : ''}');
      }
      return;
    }
    if (label == '编辑元数据') {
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
    if (label == '刮削元数据') {
      if (!_canManage) {
        _tip('只有管理员可以刮削系列元数据');
        return;
      }
      final title = detail?.series.title ?? '';
      final changed = await context.push<bool>(
        '/scrape?seriesId=${Uri.encodeComponent(widget.seriesId)}'
        '&title=${Uri.encodeComponent(title)}',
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

  /// 带「撤销」的提示：系列分类 / 标签整组覆盖保存后可以一键回到改前状态
  void _tipUndo(String text, Future<void> Function() undo) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text, style: const TextStyle(fontSize: 13)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              try {
                await undo();
                if (mounted) _tip('已撤销');
              } on ApiException catch (e) {
                if (mounted) {
                  _tip(e.isUnauthorized ? '登录已过期，请重新登录' : '撤销失败：${e.message}');
                }
              } catch (e) {
                if (mounted) _tip('撤销失败：$e');
              }
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final detail = _detail;
    // 卷网格列数随屏宽走：手机 3 列，平板横屏自动摊成更多列
    final gridWidth = MediaQuery.sizeOf(context).width - 32;
    final volCols = adaptiveColumns(
      gridWidth,
      minTileWidth: 112,
      min: 3,
      max: 8,
    );
    final volTileWidth = (gridWidth - (volCols - 1) * 10) / volCols;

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

    final coverUrl = api == null
        ? ''
        : '${api.thumbnailUrl('series_${widget.seriesId}')}'
              '${_coverNonce == 0 ? '' : '?v=$_coverNonce'}';

    // 系列层字段经常是空的（后端只扫到目录这一级），作者这类信息退回首卷。
    final author = series.author.isNotEmpty
        ? series.author
        : (first?.author ?? '');
    // 原作：系列层字段为空时退回首卷（和作者/标签一致），
    // 改成和单本详情一样的可点按键
    final publisher = series.publisher.trim().isNotEmpty
        ? series.publisher.trim()
        : (first?.publisher.trim() ?? '');

    // 「分类」只认后端显式设置的分类（series.categories），
    // 不再用 genre（类型/标签那串词）兜底。
    final categories = series.categories;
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
                author: author,
                publisher: publisher,
                unitLabel: '${series.itemCount} 卷',
                sizeLabel: series.fileSize > 0
                    ? _fmtSize(series.fileSize)
                    : null,
                coverUrl: coverUrl,
                headers: _headers,
                progress: series.progress,
                fav: _fav,
                moreKey: _moreKey,
                onBack: () => Navigator.of(context).maybePop(),
                onFav: _toggleFav,
                onMore: _showMoreMenu,
                onAuthor: author.isEmpty ? null : () => _openAuthor(author),
                onPublisher: publisher.isEmpty
                    ? null
                    : () => _openPublisher(publisher),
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
                    if (categories.isNotEmpty || _canManage)
                      _InfoCard(
                        title: '分类',
                        trailing: _canManage ? '长按可移除' : null,
                        child: Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: <Widget>[
                            for (final name in categories)
                              _Pill(
                                label: name,
                                onTap: () => _openCategory(name),
                                onLongPress: _canManage
                                    ? () => _removeCategory(name)
                                    : null,
                              ),
                            if (_canManage)
                              _AddPill(label: '添加', onTap: _addCategory),
                          ],
                        ),
                      ),
                    if (tags.isNotEmpty || _canManage)
                      _InfoCard(
                        title: '标签',
                        trailing: _canManage
                            ? '共 ${tags.length} 个 · 长按可移除'
                            : '共 ${tags.length} 个',
                        child: Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: <Widget>[
                            for (final name in tags)
                              _Pill(
                                label: name,
                                onTap: () => _openTag(name),
                                onLongPress: _canManage
                                    ? () => _removeTag(name)
                                    : null,
                              ),
                            if (_canManage)
                              _AddPill(label: '添加', onTap: _addTag),
                          ],
                        ),
                      ),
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
                    crossAxisCount: volCols,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 12,
                    mainAxisExtent: volTileWidth * 1.5 + 54,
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
                      canScrape: _canManage,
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
    required this.author,
    required this.publisher,
    required this.unitLabel,
    this.sizeLabel,
    required this.coverUrl,
    required this.headers,
    required this.progress,
    required this.fav,
    required this.moreKey,
    required this.onBack,
    required this.onFav,
    required this.onMore,
    this.onAuthor,
    this.onPublisher,
  });

  final String title;
  final String author;
  final String publisher;
  final String unitLabel;
  final String? sizeLabel;
  final String coverUrl;
  final Map<String, String> headers;
  final double progress;
  final bool fav;

  /// 右上角三点按钮的锚点，用于定位「更多操作」浮窗
  final GlobalKey moreKey;
  final VoidCallback onBack;
  final VoidCallback onFav;
  final VoidCallback onMore;

  /// 作者 / 原作做成可点按键：点了带着收窄条件跳书架，和单本详情页一致
  final VoidCallback? onAuthor;
  final VoidCallback? onPublisher;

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
                    _RoundBtn(
                      key: moreKey,
                      icon: Icons.more_horiz_rounded,
                      onTap: onMore,
                    ),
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
                _SeriesMetaLine(
                  author: author,
                  publisher: publisher,
                  unitLabel: unitLabel,
                  sizeLabel: sizeLabel,
                  onAuthor: onAuthor,
                  onPublisher: onPublisher,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 系列头图底部的小字行：作者 · 原作 · N 卷 · 大小。
/// 作者 / 原作带虚线下划线、可点（点了跳按它筛选的书架），和单本详情页同款。
class _SeriesMetaLine extends StatelessWidget {
  const _SeriesMetaLine({
    required this.author,
    required this.publisher,
    required this.unitLabel,
    this.sizeLabel,
    this.onAuthor,
    this.onPublisher,
  });

  final String author;
  final String publisher;
  final String unitLabel;
  final String? sizeLabel;
  final VoidCallback? onAuthor;
  final VoidCallback? onPublisher;

  @override
  Widget build(BuildContext context) {
    const base = TextStyle(fontSize: 12, height: 1.3, color: Color(0xD6FFFFFF));
    const dot = Padding(
      padding: EdgeInsets.symmetric(horizontal: 5),
      child: Text(
        '·',
        style: TextStyle(fontSize: 12, color: Color(0x73FFFFFF)),
      ),
    );
    final link = base.copyWith(
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dashed,
      decorationColor: const Color(0x80FFFFFF),
    );

    return Row(
      children: <Widget>[
        if (author.isNotEmpty) ...<Widget>[
          Flexible(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onAuthor,
              child: Text(
                author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: onAuthor == null ? base : link,
              ),
            ),
          ),
          dot,
        ],
        if (publisher.isNotEmpty) ...<Widget>[
          Flexible(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPublisher,
              child: Text(
                publisher,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: onPublisher == null ? base : link,
              ),
            ),
          ),
          dot,
        ],
        if (unitLabel.isNotEmpty) ...<Widget>[
          Text(unitLabel, style: base),
          dot,
        ],
        if (sizeLabel != null && sizeLabel!.isNotEmpty)
          Flexible(
            child: Text(
              sizeLabel!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: base,
            ),
          ),
      ],
    );
  }
}

class _RoundBtn extends StatelessWidget {
  const _RoundBtn({
    super.key,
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

/// P6 底部操作卡：离线缓存 / 编辑元数据 / 刮削元数据 / 数据来源。
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.sourceHint,
    required this.onTap,
    this.cachedCount = 0,
    this.totalCount = 0,
    this.canScrape = false,
  });

  final String sourceHint;
  final void Function(String label) onTap;
  final int cachedCount;
  final int totalCount;
  final bool canScrape;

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
            icon: Icons.edit_outlined,
            label: '编辑元数据',
            hint: totalCount == 0 ? '无卷可编辑' : '可编辑',
            onTap: () => onTap('编辑元数据'),
          ),
          Divider(height: 1, thickness: 1, color: c.line),
          _ActRow(
            icon: Icons.travel_explore_outlined,
            label: '刮削元数据',
            hint: canScrape ? '在线搜索' : '仅管理员',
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
  const _Pill({required this.label, this.onTap, this.onLongPress});

  final String label;
  final VoidCallback? onTap;

  /// 管理员长按移除（分类 / 标签）
  final VoidCallback? onLongPress;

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

    if (onTap == null && onLongPress == null) return body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: body,
    );
  }
}

/// 「+ 添加」胶囊：跟在分类 / 标签后面，和单本详情页同款。
class _AddPill extends StatelessWidget {
  const _AddPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
        decoration: BoxDecoration(
          color: c.accent.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.accent.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.add_rounded, size: 13, color: c.accent),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: c.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 详情页信息分区卡片：标题（左侧竖向渐变刻度）+ 内容，样式照单本详情页 `_InfoCard`。
/// 系列页的卡片放在页面已内缩 16 的内容列里，所以外边距只留上边距。
class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 13, 15, 9),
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
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const Spacer(),
                if (trailing != null)
                  Text(trailing!, style: TextStyle(fontSize: 12, color: c.sub)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 0, 15, 14),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// 卷选择对话框里的一项（已把封面地址 / 人数算好，避免对话框里再查会话）
class _VolumeOption {
  const _VolumeOption({
    required this.id,
    required this.name,
    required this.coverUrl,
    required this.isNovel,
    this.total = 0,
    this.status = '',
  });

  final String id;
  final String name;
  final String coverUrl;
  final bool isNovel;
  final int total;

  /// 追加状态（已缓存 / 缓存中…），为空不显示
  final String status;
}

/// 系列里挑具体卷的对话框（离线缓存 / 导出共用）。
///
/// 默认一个都不勾，避免「点一下就把整部都缓存了」；顶部可一键全选 / 全不选。
class _VolumePickDialog extends StatefulWidget {
  const _VolumePickDialog({
    required this.title,
    required this.confirmLabel,
    required this.options,
    required this.headers,
    this.hint,
  });

  final String title;
  final String? hint;
  final String confirmLabel;
  final List<_VolumeOption> options;
  final Map<String, String> headers;

  @override
  State<_VolumePickDialog> createState() => _VolumePickDialogState();
}

class _VolumePickDialogState extends State<_VolumePickDialog> {
  final Set<String> _picked = <String>{};

  bool get _allPicked =>
      widget.options.isNotEmpty && _picked.length == widget.options.length;

  void _toggle(String id) {
    setState(() {
      if (!_picked.add(id)) _picked.remove(id);
    });
  }

  void _toggleAll() {
    setState(() {
      if (_allPicked) {
        _picked.clear();
      } else {
        _picked.addAll(widget.options.map((o) => o.id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = c.dark ? c.accentLight : c.accent;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      actionsPadding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            widget.title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          if (widget.hint != null && widget.hint!.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(widget.hint!, style: TextStyle(fontSize: 11.5, color: c.sub)),
          ],
        ],
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 34),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: accent,
                  ),
                  onPressed: _toggleAll,
                  child: Text(
                    _allPicked ? '全不选' : '全选',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    '已选 ${_picked.length} / ${widget.options.length}',
                    style: TextStyle(fontSize: 11.5, color: c.sub),
                  ),
                ),
              ],
            ),
            Divider(height: 1, thickness: 1, color: c.line),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 2),
                itemCount: widget.options.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  thickness: 0.6,
                  color: c.line.withValues(alpha: 0.55),
                ),
                itemBuilder: (context, index) {
                  final o = widget.options[index];
                  final on = _picked.contains(o.id);
                  final meta = <String>[
                    o.isNovel ? '小说' : '漫画',
                    if (o.total > 0) '${o.total} ${o.isNovel ? '章' : '页'}',
                    if (o.status.isNotEmpty) o.status,
                  ].join(' · ');
                  return InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _toggle(o.id),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(2, 7, 6, 7),
                      margin: const EdgeInsets.symmetric(vertical: 1),
                      decoration: BoxDecoration(
                        color: on ? c.accentWash : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: <Widget>[
                          Checkbox(
                            value: on,
                            onChanged: (_) => _toggle(o.id),
                            activeColor: accent,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                          if (o.coverUrl.isEmpty)
                            Container(
                              width: 32,
                              height: 44,
                              decoration: BoxDecoration(
                                color: c.line.withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(6),
                              ),
                            )
                          else
                            SizedBox(
                              width: 32,
                              height: 44,
                              child: CoverImage(
                                url: o.coverUrl,
                                headers: widget.headers,
                                radius: 6,
                              ),
                            ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  o.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.25,
                                    fontWeight: on
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: on ? accent : c.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: c.sub),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: Colors.white,
          ),
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.of(context).pop(<String>{..._picked}),
          child: Text('${widget.confirmLabel} (${_picked.length})'),
        ),
      ],
    );
  }
}
