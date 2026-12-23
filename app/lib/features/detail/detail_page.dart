import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/download_service.dart';
import '../../core/export_service.dart';
import '../../core/haptics.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover_change_sheet.dart';
import '../../widgets/cover_progress.dart';
import '../../widgets/more_menu.dart';
import '../../widgets/move_to_library_dialog.dart';
import '../../widgets/share_dialog.dart';
import '../../widgets/ui.dart';
import 'taxonomy_picker.dart';

/// 详情页（原型 P6）。
///
/// 结构按原型排：**356 高头图 + 标题压在底部**，然后是
/// 「继续阅读 → 分类 → 标签（全量不折叠）→ 简介（可展开）→ 操作区」。
///
/// 头图用这本书的**封面**，做法跟系列详情页（P15）完全一致：
/// 封面原图 `BoxFit.cover` 铺满 356 高，压一层三段黑色渐变保证白字可读，
/// 书名压在封面底部。没封面（后端没给）时退回原型的蓝紫渐变底。
/// 小说和漫画同一套，epub 的封面由后端 thumbnail 接口渲染。
///
/// 用书架列表的 seed 先渲染首屏，再异步补全简介/分类/标签，
/// 点进去是「立刻有内容」，而不是一个转圈的空白页。
class DetailPage extends StatefulWidget {
  const DetailPage({super.key, required this.comicId, this.seed});

  final String comicId;
  final ComicBrief? seed;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  ComicDetail? _detail;
  ComicBrief? _brief;
  bool _loading = true;
  String? _error;
  bool _favBusy = false;
  bool _switchBusy = false;
  bool _descExpanded = false;
  bool _exporting = false;
  ApiClient? _api;

  /// 右上角「更多」浮窗的锚点（三点按钮）
  final GlobalKey _moreKey = GlobalKey();

  /// 更换封面后自增，作为封面 URL 的查询参数绕过图片缓存
  int _coverNonce = 0;

  /// 在线书（id 形如 `online:...`）的缓存全本 / 导出到书库。
  bool get _isOnline => widget.comicId.startsWith('online:');
  int _cachedCount = 0;
  OnlineCacheJob? _cacheJob;
  OnlineImportJob? _importJob;
  Timer? _jobTimer;

  /// 目标书库（导出到书库用），空 = 等用户在浮层里挑
  LibraryInfo? _importLibrary;
  String _importFormat = 'txt';

  /// 封面图要手动带 Cookie，否则后端返回 401，头图会一直是破图。
  Map<String, String> _headers = const <String, String>{};

  /// 本书书签（详情页只展示与跳转，新增/编辑在阅读器里）
  List<ReadingBookmark> _bookmarks = const <ReadingBookmark>[];

  @override
  void initState() {
    super.initState();
    _brief = widget.seed;
  }

  @override
  void dispose() {
    _jobTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_api != null) return;
    // 不在 initState 里碰 InheritedWidget：会话没就绪时先等通知
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    _api = api;
    _load();
  }

  Future<void> _load() async {
    final api = _api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 详情和 Cookie 头并发取，别为了封面多等一个来回
      final headersFuture = _headersOf(api);
      final detail = await api.comic(widget.comicId);
      final headers = await headersFuture;
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _brief = detail.brief;
        _headers = headers;
        _loading = false;
      });
      unawaited(_loadBookmarks(api));
      if (_isOnline) _refreshJobs();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  /// Cookie 头拿不到就当空，头图退化成渐变底，不影响整页
  Future<Map<String, String>> _headersOf(ApiClient api) async {
    try {
      return await api.cookieHeaders();
    } catch (_) {
      return const <String, String>{};
    }
  }

  Future<void> _loadBookmarks(ApiClient api) async {
    try {
      final list = await api.bookmarks(widget.comicId);
      if (!mounted) return;
      setState(() => _bookmarks = list);
    } catch (_) {
      // 线上书 / 后端未支持书签时静默忽略
    }
  }

  Future<void> _openBookmark(ReadingBookmark b) async {
    final brief = _detail?.brief ?? _brief;
    if (brief == null) return;
    Haptics.tap();
    if (brief.isNovel) {
      await context.push(
        '/read-novel/${Uri.encodeComponent(brief.id)}'
        '?title=${Uri.encodeComponent(brief.title)}'
        '&chapter=${b.index}'
        '&ratio=${b.positionRatio.toStringAsFixed(4)}',
      );
    } else {
      await context.push(
        '/read/${Uri.encodeComponent(brief.id)}'
        '?title=${Uri.encodeComponent(brief.title)}'
        '&page=${b.index}',
      );
    }
    if (!mounted) return;
    await _load();
    final api = _api;
    if (api != null) unawaited(_loadBookmarks(api));
  }

  Future<void> _removeBookmark(ReadingBookmark b) async {
    final api = _api;
    if (api == null) return;
    final isNovel = _detail?.brief.isNovel ?? _brief?.isNovel ?? false;
    final label = b.name.isNotEmpty
        ? b.name
        : '第 ${b.index + 1} ${isNovel ? '章' : '页'}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书签'),
        content: Text(
          '确定删除书签「$label」吗？',
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              '删除',
              style: TextStyle(color: Color(0xFFE5484D)),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await api.deleteBookmark(widget.comicId, b.id);
      if (!mounted) return;
      Haptics.medium();
      setState(() {
        _bookmarks = _bookmarks
            .where((e) => e.id != b.id)
            .toList(growable: false);
      });
      _toast('已删除书签');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  // ---------------------------------------------------------------- 在线书：缓存全本 / 导出到书库

  /// 同时拉缓存状态和导入状态。两者任一在跑就起轮询，停了就撤。
  Future<void> _refreshJobs() async {
    final api = _api;
    if (api == null || !_isOnline) return;
    try {
      final results = await Future.wait(<Future<dynamic>>[
        api.onlineCacheStatus(widget.comicId),
        api.onlineImportStatus(widget.comicId),
      ]);
      if (!mounted) return;
      final cache = results[0] as (int, OnlineCacheJob?);
      final import = results[1] as OnlineImportJob?;
      setState(() {
        _cachedCount = cache.$1;
        _cacheJob = cache.$2;
        _importJob = import;
      });
      if ((_cacheJob?.isRunning ?? false) || (_importJob?.isRunning ?? false)) {
        _startPolling();
      } else {
        _jobTimer?.cancel();
        _jobTimer = null;
      }
    } on ApiException {
      // 这两个是附加信息，失败不影响详情正文
    }
  }

  void _startPolling() {
    if (_jobTimer != null) return;
    _jobTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _refreshJobs(),
    );
  }

  Future<void> _startCacheAll() async {
    final api = _api;
    if (api == null) return;
    try {
      final job = await api.startOnlineCacheAll(widget.comicId);
      if (!mounted) return;
      setState(() => _cacheJob = job);
      _toast(
        job.isRunning
            ? '已开始缓存全本'
            : (job.message.isNotEmpty ? job.message : '缓存任务已提交'),
      );
      _startPolling();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('缓存失败：${e.message}');
    }
  }

  Future<void> _cancelCache() async {
    final api = _api;
    if (api == null) return;
    try {
      await api.cancelOnlineCache(widget.comicId);
      if (!mounted) return;
      setState(() => _cacheJob = null);
      _toast('已取消缓存（已缓存的章节保留）');
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('取消失败：${e.message}');
    }
  }

  /// 缓存行的 trailing 文案
  String get _cacheTrailing {
    final job = _cacheJob;
    if (job != null && job.isRunning) {
      if (job.total > 0) return '${job.done}/${job.total} 章';
      return '${job.done} 章';
    }
    if (job != null && job.status == 'failed') return '失败 · ${job.message}';
    if (_cachedCount > 0) return '已缓存 $_cachedCount 章';
    return '未缓存';
  }

  /// 「导出到书库」行的 trailing 文案
  String get _importTrailing {
    final job = _importJob;
    if (job != null && job.isRunning) {
      if (job.total > 0)
        return '${job.done}/${job.total} · ${_stageLabel(job.stage)}';
      return _stageLabel(job.stage);
    }
    if (job != null && job.status == 'done') return '已入库';
    if (job != null && job.status == 'failed') return '失败 · ${job.message}';
    if (_importLibrary != null)
      return '${_importLibrary!.name} · ${_importFormat.toUpperCase()}';
    return '选书库';
  }

  String _stageLabel(String stage) => switch (stage) {
    'fetching' => '抓取章节',
    'merging' => '合并',
    'writing' => '写入',
    'scanning' => '扫描入库',
    'finished' => '完成',
    _ => '处理中',
  };

  /// 点「缓存全本」：跑着就取消，没跑就启动
  void _onCacheTap() {
    if (_cacheJob?.isRunning ?? false) {
      _cancelCache();
    } else {
      _startCacheAll();
    }
  }

  /// 点「导出到书库」：弹出选目标书库 + 格式，确认后启动
  Future<void> _onExportTap() async {
    final api = _api;
    if (api == null) return;
    if (_importJob?.isRunning ?? false) {
      _toast('正在导入中：${_stageLabel(_importJob!.stage)}');
      return;
    }
    // 拉可写的书库（canManage）
    List<LibraryInfo> libs;
    try {
      libs = await api.libraries();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('读取书库失败：${e.message}');
      return;
    }
    if (!mounted) return;
    // 在线书是文字书，只允许导出到小说书库（漫画库后端会 400 拒绝）。
    final novelLibs = libs
        .where((l) => l.canManage && l.isNovel)
        .toList(growable: false);
    if (novelLibs.isEmpty) {
      _toast('没有可用的小说书库，请先在网页端建一个小说库');
      return;
    }
    final initial =
        (_importLibrary != null &&
            novelLibs.any((l) => l.id == _importLibrary!.id))
        ? _importLibrary
        : novelLibs.first;
    final picked = await showDialog<_ExportChoice>(
      context: context,
      builder: (dctx) => _ExportDialog(
        libraries: novelLibs,
        initial: initial,
        initialFormat: _importFormat,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _importLibrary = picked.library;
      _importFormat = picked.format;
    });
    try {
      final job = await api.startOnlineImport(
        widget.comicId,
        libraryId: picked.library.id,
        format: picked.format,
      );
      if (!mounted) return;
      setState(() => _importJob = job);
      _toast('已开始导出到「${picked.library.name}」');
      _startPolling();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(
        e.isUnauthorized ? '登录已过期，请重新登录' : '导出失败：${e.message}（需要对该书库有管理权限）',
      );
    }
  }

  /// 在线书换源：候选源按响应速度排，选中后把新源加入书架、旧源移出书架，
  /// 这样书架里这本书就指向新源，点开从新源读。
  Future<void> _onSwitchSource() async {
    final api = _api;
    if (api == null || !_isOnline) return;
    setState(() => _switchBusy = true);
    try {
      final candidates = await api.onlineAlternatives(widget.comicId);
      if (!mounted) return;
      setState(() => _switchBusy = false);
      if (candidates.isEmpty) {
        _toast('这本书暂时没有别的源');
        return;
      }
      final picked = await showModalBottomSheet<OnlineHit>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (sheetCtx) => _SourceSwitchSheet(
          currentId: widget.comicId,
          candidates: candidates,
          c: sheetCtx.colors,
        ),
      );
      if (picked == null || !mounted) return;
      if (picked.virtualId == widget.comicId) {
        _toast('已经是这个源了');
        return;
      }
      setState(() => _switchBusy = true);
      // 先把新源加进来（缓存简介/目录），再把旧源移出书架
      final warning = await api.setOnlineLibrary(
        picked.virtualId,
        inLibrary: true,
        book: picked.book,
      );
      await api.setOnlineLibrary(widget.comicId, inLibrary: false);
      if (!mounted) return;
      setState(() => _switchBusy = false);
      _toast(
        '已换到「${picked.instanceName}」${warning.isNotEmpty ? '（目录：$warning）' : ''}',
      );
      // 当前详情页指向的旧源已移出书架，退回书架让用户重新进
      context.pop();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _switchBusy = false);
      _toast(e.isUnauthorized ? '登录已过期，请重新登录' : '换源失败：${e.message}');
    }
  }

  /// 头图地址：优先后端给的 coverUrl（单本/系列首本的缩略图相对路径），
  /// 没给才退回按 id 拼 thumbnail。小说 epub 同样走 thumbnail（后端渲染首页图）。
  String _coverImageUrl(ApiClient? api, ComicBrief? brief) {
    if (api == null || brief == null) return '';
    final base = brief.coverUrl.isNotEmpty
        ? api.absolute(brief.coverUrl)
        : api.thumbnailUrl(brief.id);
    if (_coverNonce == 0) return base;
    return '$base${base.contains('?') ? '&' : '?'}v=$_coverNonce';
  }

  Future<void> _toggleFavorite() async {
    final brief = _brief;
    if (brief == null || _favBusy) return;
    final api = _api;
    if (api == null) return;

    setState(() => _favBusy = true);
    // 乐观更新：先翻转 UI，失败再改回来。收藏是高频轻操作，等接口会显得卡。
    final next = !brief.isFavorite;
    _applyFavorite(next);
    try {
      final actual = await api.toggleFavorite(widget.comicId);
      if (!mounted) return;
      Haptics.medium();
      _applyFavorite(actual);
    } on ApiException catch (e) {
      if (!mounted) return;
      _applyFavorite(!next);
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  void _applyFavorite(bool value) {
    final brief = _brief;
    if (brief == null) return;
    setState(() => _brief = brief.copyWith(isFavorite: value));
  }

  Future<void> _onDownloadTap() async {
    final svc = DownloadService.instance;
    final t = svc.taskOf(widget.comicId);
    if (t != null && (t.status == DownloadStatus.done || t.isActive)) {
      context.push('/downloads');
      return;
    }
    final api = _api;
    await svc.enqueue(
      comicId: widget.comicId,
      title: _detail?.brief.title ?? _brief?.title ?? '未命名作品',
      coverUrl: api != null ? api.thumbnailUrl(widget.comicId) : '',
      kind: (_detail?.brief.isNovel ?? _brief?.isNovel ?? false)
          ? 'novel'
          : 'comic',
    );
    if (mounted) _toast('已加入下载队列，可在下载管理查看');
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  /// 带「撤销」的提示：分类 / 标签这类批量改动后可以一键退回
  void _toastUndo(String text, Future<void> Function() undo) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              try {
                await undo();
                if (mounted) _toast('已撤销');
              } on ApiException catch (e) {
                if (mounted) _toast('撤销失败：${e.message}');
              } catch (e) {
                if (mounted) _toast('撤销失败：$e');
              }
            },
          ),
        ),
      );
  }

  /// 点作者 / 分类 / 标签 → 开着收窄条件的书架
  void _openFilter(ComicFilter filter) {
    context.push('/library', extra: filter);
  }

  /// 分类在详情里只有名字，后端 `category` 要的是 slug，先反查再跳
  Future<void> _openCategory(String name) async {
    final api = SessionScope.of(context).apiOrNull;
    String key = name;
    if (api != null) {
      try {
        key = await api.categorySlug(name) ?? name;
      } on ApiException {
        // 反查失败就按名字试一次，总比什么都不做强
      }
    }
    if (!mounted) return;
    _openFilter(ComicFilter(category: key, scopeName: name));
  }

  // ---------------------------------------------------------------- 分类 / 标签维护

  bool get _canManage => _detail?.canManage ?? false;

  /// 移除前的确认框。分类和标签都是「只解绑本书」，说清楚免得以为会删词条。
  Future<bool> _confirmRemove(String kind, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('移除$kind'),
        content: Text('确定从本书移除$kind「$name」吗？\n只解除这本书的关联，不会删除$kind本身。'),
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

  Future<void> _removeCategory(String name) async {
    final api = _api;
    if (api == null) return;
    if (!await _confirmRemove('分类', name)) return;
    try {
      // 后端按 slug 解绑，详情里只有中文名，先反查
      final slug = await api.categorySlug(name) ?? name;
      await api.removeComicCategory(widget.comicId, slug);
      if (!mounted) return;
      Haptics.medium();
      _toastUndo('已移除分类「$name」', () async {
        await api.addComicCategories(widget.comicId, <String>[slug]);
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  Future<void> _removeTag(String name) async {
    final api = _api;
    if (api == null) return;
    if (!await _confirmRemove('标签', name)) return;
    try {
      await api.removeComicTag(widget.comicId, name);
      if (!mounted) return;
      Haptics.medium();
      _toastUndo('已移除标签「$name」', () async {
        await api.addComicTags(widget.comicId, <String>[name]);
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  Future<void> _addTag() async {
    final api = _api;
    if (api == null) return;
    final picked = await TagPicker.show(
      context,
      api: api,
      current: _brief?.tags ?? const <String>[],
    );
    if (picked == null || picked.isEmpty) return;
    try {
      await api.addComicTags(widget.comicId, picked);
      if (!mounted) return;
      Haptics.medium();
      _toastUndo('已添加 ${picked.length} 个标签', () async {
        for (final name in picked) {
          await api.removeComicTag(widget.comicId, name);
        }
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  Future<void> _addCategory() async {
    final api = _api;
    if (api == null) return;
    final result = await CategoryPicker.show(
      context,
      api: api,
      current: _detail?.categories ?? const <String>[],
    );
    if (result == null || result.isEmpty) return;
    try {
      final slugs = <String>[...result.slugs];
      // 新建的分类要先落库拿到 slug，再挂到书上
      for (final name in result.created) {
        final cat = await api.createCategory(name);
        if (cat.key.isNotEmpty) slugs.add(cat.key);
      }
      if (slugs.isEmpty) return;
      await api.addComicCategories(widget.comicId, slugs);
      if (!mounted) return;
      final total = result.slugs.length + result.created.length;
      Haptics.medium();
      _toastUndo('已添加 $total 个分类', () async {
        for (final slug in slugs) {
          await api.removeComicCategory(widget.comicId, slug);
        }
        if (mounted) await _load();
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  Future<void> _startReading() async {
    final brief = _brief;
    if (brief == null) return;
    if (brief.isNovel) {
      // 小说：`lastReadPage` 在小说里就是章节号，ratio 是章节内比例
      await context.push(
        '/read-novel/${Uri.encodeComponent(brief.id)}'
        '?title=${Uri.encodeComponent(brief.title)}'
        '&chapter=${brief.lastReadPage ?? 0}'
        '&ratio=${(brief.positionRatio ?? 0).toStringAsFixed(4)}',
      );
      if (mounted) _load();
      return;
    }
    await context.push(
      '/read/${Uri.encodeComponent(brief.id)}'
      '?title=${Uri.encodeComponent(brief.title)}'
      '&page=${brief.lastReadPage ?? 0}',
    );
    // 回来时进度已经变了，重新拉一次详情
    if (mounted) _load();
  }

  /// 三点菜单：贴着按钮展开「导出 / 分享 / 刷新」浮窗，不再用底部弹窗
  Future<void> _showMoreMenu() async {
    final action = await showMorePopover(context, anchor: _moreKey);
    if (action == null || !mounted) return;
    switch (action) {
      case MoreAction.export:
        await _exportOriginal();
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

  /// 更换封面：上传图片 / 第一张图 / 图片链接 / 恢复默认。
  Future<void> _changeCover() async {
    final api = _api;
    if (api == null) return;
    if (_detail?.canManage != true) {
      _toast('你没有这本书的管理权限');
      return;
    }
    final action = await showCoverChangeSheet(context);
    if (action == null || !mounted) return;
    String? url;
    if (action == 'url') {
      url = await showCoverUrlDialog(context);
      if (url == null || url.isEmpty || !mounted) return;
    }
    if (action == 'upload') {
      final picked = await FilePicker.pickFiles(type: FileType.image);
      final path = picked.isEmpty ? null : picked.first.path;
      if (path == null || path.isEmpty || !mounted) return;
      try {
        await api.uploadComicCover(widget.comicId, path);
      } on ApiException catch (e) {
        if (!mounted) return;
        _toast('更换封面失败：${e.message}');
        return;
      }
    } else if (action == 'url') {
      try {
        await api.updateComicCover(widget.comicId, url: url);
      } on ApiException catch (e) {
        if (!mounted) return;
        _toast('更换封面失败：${e.message}');
        return;
      }
    } else {
      try {
        await api.updateComicCover(
          widget.comicId,
          reset: action == 'reset',
          useFirstPage: action == 'first',
        );
      } on ApiException catch (e) {
        if (!mounted) return;
        _toast('更换封面失败：${e.message}');
        return;
      }
    }
    if (!mounted) return;
    await _evictCoverCache(api);
    if (!mounted) return;
    setState(() => _coverNonce++);
    await _load();
    if (mounted) _toast('封面已更新');
  }

  Future<void> _evictCoverCache(ApiClient api) async {
    final brief = _detail?.brief ?? _brief;
    final urls = <String>{
      api.thumbnailUrl(widget.comicId),
      if (brief != null && brief.coverUrl.isNotEmpty)
        api.absolute(brief.coverUrl),
      if (brief != null) api.thumbnailUrl(brief.id),
    };
    for (final u in urls) {
      try {
        await DefaultCacheManager().removeFile(u);
      } catch (_) {}
    }
  }

  /// 转移书库（单本）：拉可写书库、排除源库，确认后转移并跳到新 ID。
  Future<void> _moveToLibrary() async {
    final api = _api;
    if (api == null) return;
    if (_detail?.canManage != true) {
      _toast('你没有这本书的管理权限');
      return;
    }
    final brief = _detail?.brief ?? _brief;
    if (brief == null || brief.isOnline) {
      _toast('在线书籍不能转移到书库');
      return;
    }
    List<LibraryInfo> libs;
    try {
      libs = await api.libraries();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('读取书库失败：${e.message}');
      return;
    }
    if (!mounted) return;
    // 排除源书库、锁定/停用、无管理权限的库
    final targets = <LibraryRef>[
      for (final l in libs)
        if (l.id != brief.libraryId && l.canManage && !l.locked && l.enabled)
          LibraryRef(id: l.id, name: l.name, typeLabel: l.typeLabel),
    ];
    if (targets.isEmpty) {
      _toast('没有可转移到的书库');
      return;
    }
    final choice = await showMoveToLibraryDialog(
      context,
      title: '转移书库',
      libraries: targets,
      count: 1,
    );
    if (choice == null || !mounted) return;
    try {
      final result = await api.moveComicToLibrary(
        widget.comicId,
        choice.libraryId,
        conflictStrategy: choice.conflictStrategy,
      );
      if (!mounted) return;
      _toast('已转移到「${choice.libraryName}」');
      // ID 变了，跳到新 ID 的详情页，避免旧 ID 已失效
      context.go('/comic/${Uri.encodeComponent(result.id)}');
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.isUnauthorized ? '登录已过期，请重新登录' : '转移失败：${e.message}');
    }
  }

  /// 刷新：重拉详情与封面请求头
  Future<void> _refreshPage() async {
    await _load();
    if (!mounted) return;
    final err = _error;
    if (err != null && err.isNotEmpty) {
      _toast(err);
    } else if (_detail != null) {
      _toast('已刷新');
    }
  }

  /// 导出原文件到设备（系统「另存为」）
  Future<void> _exportOriginal() async {
    if (_isOnline) {
      _toast('在线书籍没有本地文件，无法导出');
      return;
    }
    if (_exporting) return;
    final api = _api;
    if (api == null) return;
    final brief = _detail?.brief ?? _brief;
    setState(() => _exporting = true);
    _toast('正在准备导出文件…');
    try {
      final saved = await ExportService.instance.exportComic(
        api: api,
        comicId: widget.comicId,
        title: brief?.title ?? 'export',
        isNovel: brief?.isNovel ?? false,
      );
      if (!mounted) return;
      _toast(saved == null ? '已取消导出' : '已导出到所选位置');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// 分享：弹出只读分享链接对话框（创建 / 复制 / 撤销）
  Future<void> _openShare() async {
    if (_isOnline) {
      _toast('在线书籍暂不支持分享');
      return;
    }
    final api = _api;
    if (api == null) return;
    final brief = _detail?.brief ?? _brief;
    await showShareDialog(
      context,
      api: api,
      comicId: widget.comicId,
      canManage: SessionScope.of(context).user?.isAdmin ?? false,
      title: brief?.title ?? '未命名作品',
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final brief = _brief;
    final author = brief?.author;
    final publisher = _detail?.publisher;

    return Scaffold(
      body: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: _Hero(
              brief: brief,
              moreKey: _moreKey,
              coverUrl: _coverImageUrl(_api, brief),
              headers: _headers,
              onBack: () => context.pop(),
              onFavorite: _toggleFavorite,
              onMore: _showMoreMenu,
              onAuthor: author == null || author.isEmpty
                  ? null
                  : () => _openFilter(
                      ComicFilter(author: author, scopeName: author),
                    ),
              onPublisher: publisher == null || publisher.isEmpty
                  ? null
                  : () => _openFilter(
                      ComicFilter(publisher: publisher, scopeName: publisher),
                    ),
              meta: _metaLine(),
            ),
          ),
          SliverToBoxAdapter(child: _buildBody(c, brief)),
        ],
      ),
    );
  }

  /// 头图底部那行小字：作者 · 出版方 · 页数 · 文件大小
  _HeroMeta _metaLine() {
    final brief = _brief;
    final detail = _detail;
    final total = brief?.total ?? 0;
    return _HeroMeta(
      author: brief?.author,
      publisher: detail?.publisher,
      unitLabel: brief == null || total <= 0
          ? null
          : (brief.isNovel ? '$total 章' : '$total 页'),
      sizeLabel: _formatSize(detail?.fileSize),
    );
  }

  Widget _buildBody(AppColors c, ComicBrief? brief) {
    if (_error != null && _detail == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          children: <Widget>[
            ErrorBanner(_error!),
            const SizedBox(height: 16),
            PrimaryButton(label: '重试', onPressed: _load),
          ],
        ),
      );
    }

    if (brief == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 60),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    final detail = _detail;
    final categories = detail?.categories ?? const <String>[];
    final tags = brief.tags;
    final desc = detail?.description ?? '';
    final total = brief.total;
    final read = brief.lastReadPage ?? 0;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
              child: _ReadButton(
                label: brief.hasProgress ? '继续阅读' : '开始阅读',
                suffix: brief.hasProgress && total > 0
                    ? ' · 第 ${(read + 1).clamp(1, total)}/$total ${brief.isNovel ? '章' : '页'}'
                    : (total > 0
                          ? ' · 共 $total ${brief.isNovel ? '章' : '页'}'
                          : ''),
                onTap: _startReading,
              ),
            ),
            // 分类 / 标签：管理员可长按胶囊移除，末尾「添加」胶囊用于新增。
            // 一本书可能一个分类都没有，管理员仍要能加，所以条件带上 _canManage。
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
                    if (_canManage) _AddPill(label: '添加', onTap: _addCategory),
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
                        onTap: () => _openFilter(
                          ComicFilter(
                            tags: <String>[name],
                            tagNames: <String>[name],
                          ),
                        ),
                        onLongPress: _canManage ? () => _removeTag(name) : null,
                      ),
                    if (_canManage) _AddPill(label: '添加', onTap: _addTag),
                  ],
                ),
              ),
            if (_bookmarks.isNotEmpty)
              _InfoCard(
                title: '书签',
                trailing: '共 ${_bookmarks.length} 个 · 长按删除',
                child: Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: <Widget>[
                    for (final b in _bookmarks)
                      _Pill(
                        label: b.name.isNotEmpty
                            ? b.name
                            : (b.chapterTitle.isNotEmpty
                                  ? b.chapterTitle
                                  : '第 ${b.index + 1} ${brief.isNovel ? '章' : '页'}'),
                        onTap: () => _openBookmark(b),
                        onLongPress: () => _removeBookmark(b),
                      ),
                  ],
                ),
              ),
            if (desc.isNotEmpty)
              _InfoCard(
                title: '简介',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      desc,
                      maxLines: _descExpanded ? null : 3,
                      overflow: _descExpanded ? null : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.75,
                        color: c.text2,
                      ),
                    ),
                    if (desc.length > 70)
                      GestureDetector(
                        onTap: () =>
                            setState(() => _descExpanded = !_descExpanded),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            _descExpanded ? '收起' : '展开',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: c.accent,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 18),
            _ActionCard(
              rows: <Widget>[
                if (_isOnline) ...<Widget>[
                  _ActionRow(
                    icon: Icons.swap_horiz_outlined,
                    label: '换源',
                    trailing: _switchBusy ? '查询中' : '切换书源',
                    onTap: () {
                      if (!_switchBusy) _onSwitchSource();
                    },
                  ),
                  _ActionRow(
                    icon: (_cacheJob?.isRunning ?? false)
                        ? Icons.stop_circle_outlined
                        : Icons.download_outlined,
                    label: (_cacheJob?.isRunning ?? false) ? '取消缓存' : '缓存全本',
                    trailing: _cacheTrailing,
                    onTap: _onCacheTap,
                  ),
                  _ActionRow(
                    icon: Icons.drive_file_move_outlined,
                    label: '导出到书库',
                    trailing: _importTrailing,
                    onTap: _onExportTap,
                  ),
                ] else
                  ValueListenableBuilder<List<DownloadTask>>(
                    valueListenable: DownloadService.instance.tasks,
                    builder: (context, _, _) {
                      final t = DownloadService.instance.taskOf(widget.comicId);
                      final label = switch (t?.status) {
                        DownloadStatus.done => '已离线缓存',
                        DownloadStatus.downloading => '缓存中',
                        DownloadStatus.queued => '排队中',
                        DownloadStatus.paused => '已暂停',
                        DownloadStatus.failed => '缓存失败',
                        _ => '离线缓存',
                      };
                      final trailing = switch (t?.status) {
                        DownloadStatus.done => '离线可读',
                        DownloadStatus.downloading =>
                          '${((t?.progress ?? 0) * 100).round()}%',
                        DownloadStatus.queued => '等待中',
                        DownloadStatus.paused => '已暂停',
                        DownloadStatus.failed => '点击重试',
                        _ => '未缓存',
                      };
                      return _ActionRow(
                        icon: t?.status == DownloadStatus.done
                            ? Icons.offline_bolt_outlined
                            : Icons.download_outlined,
                        label: label,
                        trailing: trailing,
                        onTap: () {
                          _onDownloadTap();
                        },
                      );
                    },
                  ),
                _ActionRow(
                  icon: Icons.auto_fix_high_outlined,
                  label: '编辑元数据',
                  trailing: detail?.canManage == true ? '可编辑' : '无权限',
                  onTap: detail?.canManage != true
                      ? () => _toast('你没有这本书的管理权限')
                      : () async {
                          final changed = await context.push<bool>(
                            '/comic/${widget.comicId}/edit-meta',
                          );
                          if (changed == true && mounted) _load();
                        },
                ),
                _ActionRow(
                  icon: Icons.travel_explore_outlined,
                  label: '刮削元数据',
                  trailing: detail?.canManage == true ? '在线搜索' : '无权限',
                  onTap: detail?.canManage != true
                      ? () => _toast('你没有这本书的管理权限')
                      : () async {
                          final changed = await context.push<bool>(
                            '/scrape?id=${Uri.encodeComponent(widget.comicId)}'
                            '&title=${Uri.encodeComponent(brief.title)}',
                          );
                          if (changed == true && mounted) _load();
                        },
                ),
                _ActionRow(
                  icon: Icons.description_outlined,
                  label: '数据来源',
                  trailing: (detail?.metadataSource.isNotEmpty ?? false)
                      ? detail!.metadataSource
                      : '未识别',
                  onTap: () => _showMetaSheet(),
                ),
              ],
            ),
            if (_loading) ...<Widget>[
              const SizedBox(height: 20),
              Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.sub,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 28),
          ],
        ),
      ),
    );
  }

  void _showMetaSheet() {
    final detail = _detail;
    final brief = _brief;
    if (detail == null || brief == null) return;

    final rows = <MapEntry<String, String>>[
      if (brief.author != null) MapEntry('作者', brief.author!),
      if (detail.publisher != null && detail.publisher!.isNotEmpty)
        MapEntry('出版方', detail.publisher!),
      if (detail.year != null) MapEntry('年份', '${detail.year}'),
      if (detail.categories.isNotEmpty)
        MapEntry('分类', detail.categories.join('、')),
      if (brief.tags.isNotEmpty) MapEntry('标签', brief.tags.join('、')),
      if (brief.total > 0)
        MapEntry(brief.isNovel ? '章节数' : '页数', '${brief.total}'),
      if (detail.fileSize != null)
        MapEntry('文件大小', _formatSize(detail.fileSize)!),
      if (detail.addedAt != null)
        MapEntry('加入时间', _formatDate(detail.addedAt!)),
      MapEntry('类型', brief.isNovel ? '小说' : '漫画'),
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return _SheetPanel(
          title: '详细元数据',
          subtitle: detail.metadataSource.isNotEmpty
              ? detail.metadataSource
              : '来源未标注',
          colors: c,
          children: <Widget>[
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 76,
                      child: Text(
                        row.key,
                        style: TextStyle(fontSize: 12.5, color: c.sub),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        row.value,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.55,
                          color: c.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }
}

// ============================================================
// 头图
// ============================================================

class _HeroMeta {
  const _HeroMeta({
    this.author,
    this.publisher,
    this.unitLabel,
    this.sizeLabel,
  });

  final String? author;
  final String? publisher;
  final String? unitLabel;
  final String? sizeLabel;
}

class _Hero extends StatelessWidget {
  const _Hero({
    required this.brief,
    required this.moreKey,
    required this.coverUrl,
    required this.headers,
    required this.onBack,
    required this.onFavorite,
    required this.onMore,
    required this.meta,
    this.onAuthor,
    this.onPublisher,
  });

  final ComicBrief? brief;

  /// 右上角三点按钮的锚点，用于定位「更多操作」浮窗
  final GlobalKey moreKey;

  /// 头图用的封面地址。空串表示没封面（后端没给），退回原型的蓝紫渐变底。
  final String coverUrl;
  final Map<String, String> headers;
  final VoidCallback onBack;
  final VoidCallback onFavorite;
  final VoidCallback onMore;
  final _HeroMeta meta;
  final VoidCallback? onAuthor;
  final VoidCallback? onPublisher;

  @override
  Widget build(BuildContext context) {
    final progress = brief?.progress ?? 0;

    // 没封面时退回原型的蓝紫渐变（150deg, #8E9BD6 → #3F4780）
    const fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-0.35, -1),
          end: Alignment(0.35, 1),
          colors: <Color>[Color(0xFF8E9BD6), Color(0xFF3F4780)],
        ),
      ),
    );

    // 共享元素：从列表封面点进来时封面平滑放大到头图（封面为空时不挂 Hero）
    final cover = coverUrl.isEmpty
        ? fallback
        : CachedNetworkImage(
            imageUrl: coverUrl,
            httpHeaders: headers,
            fit: BoxFit.cover,
            fadeInDuration: const Duration(milliseconds: 180),
            placeholder: (_, _) => fallback,
            errorWidget: (_, _, _) => fallback,
          );
    final b = brief;
    final heroCover = b == null
        ? cover
        : Hero(tag: 'comic-cover-${b.id}', child: cover);

    return SizedBox(
      height: 356,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 封面原图直接铺满，跟系列详情页（P15）的头图一个做法
          heroCover,
          // 遮罩：顶 42% 暗压住状态栏 → 34% 透明 → 底 82% 暗托住标题
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: <double>[0, 0.34, 1],
                colors: <Color>[
                  Color(0x6B0A0C14),
                  Color(0x000A0C14),
                  Color(0xD10A0C14),
                ],
              ),
            ),
          ),
          // 顶部三个圆钮
          Positioned(
            left: 14,
            right: 14,
            top: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: <Widget>[
                    _GlassButton(icon: Icons.arrow_back, onTap: onBack),
                    const Spacer(),
                    _GlassButton(
                      icon: brief?.isFavorite == true
                          ? Icons.favorite
                          : Icons.favorite_border,
                      color: brief?.isFavorite == true
                          ? const Color(0xFFF43F5E)
                          : const Color(0xFFFFFFFF),
                      onTap: onFavorite,
                    ),
                    const SizedBox(width: 9),
                    _GlassButton(
                      key: moreKey,
                      icon: Icons.more_horiz,
                      onTap: onMore,
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 底部阅读进度（8dp + 深色轨道 + 末端把手，见 CoverProgressBar）
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: CoverProgressBar(progress: progress),
          ),
          // 标题 + 元信息，压在封面底部（跟系列详情页一致）
          Positioned(
            left: 18,
            right: 18,
            bottom: 18,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      brief?.title ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w600,
                        height: 1.28,
                        letterSpacing: -0.2,
                        color: Color(0xFFFFFFFF),
                      ),
                    ),
                    const SizedBox(height: 7),
                    _MetaLine(
                      meta: meta,
                      onAuthor: onAuthor,
                      onPublisher: onPublisher,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.meta, this.onAuthor, this.onPublisher});

  final _HeroMeta meta;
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

    return Row(
      children: <Widget>[
        if (meta.author != null && meta.author!.isNotEmpty) ...<Widget>[
          Flexible(
            child: GestureDetector(
              onTap: onAuthor,
              child: Text(
                meta.author!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: base.copyWith(
                  decoration: TextDecoration.underline,
                  decorationStyle: TextDecorationStyle.dashed,
                  decorationColor: const Color(0x80FFFFFF),
                ),
              ),
            ),
          ),
          dot,
        ],
        if (meta.publisher != null && meta.publisher!.isNotEmpty) ...<Widget>[
          Flexible(
            child: GestureDetector(
              onTap: onPublisher,
              child: Text(
                meta.publisher!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: base.copyWith(
                  decoration: TextDecoration.underline,
                  decorationStyle: TextDecorationStyle.dashed,
                  decorationColor: const Color(0x80FFFFFF),
                ),
              ),
            ),
          ),
          dot,
        ],
        if (meta.unitLabel != null) ...<Widget>[
          Text(meta.unitLabel!, style: base),
          dot,
        ],
        if (meta.sizeLabel != null)
          Flexible(
            child: Text(
              meta.sizeLabel!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: base,
            ),
          ),
      ],
    );
  }
}

class _GlassButton extends StatelessWidget {
  const _GlassButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x5717191E),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: Icon(icon, size: 19, color: color ?? const Color(0xFFFFFFFF)),
        ),
      ),
    );
  }
}

// ============================================================
// 内容区小组件
// ============================================================

/// 主按钮：原型 `.btn` 是 135deg 渐变 + 落影，不是纯色
class _ReadButton extends StatelessWidget {
  const _ReadButton({
    required this.label,
    required this.suffix,
    required this.onTap,
  });

  final String label;
  final String suffix;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        // 主 CTA：三段渐变 + 12 圆角 + 主色柔阴影
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: c.brandGradient,
          borderRadius: BorderRadius.circular(AppRadii.lg),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: c.accent.withValues(alpha: 0.28),
              offset: const Offset(0, 4),
              blurRadius: 14,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.play_arrow_rounded,
              size: 20,
              color: Color(0xFFFFFFFF),
            ),
            const SizedBox(width: 5),
            Text(
              '$label$suffix',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Color(0xFFFFFFFF),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 详情页信息分区卡片：标题（左侧竖向渐变刻度）+ 内容，统一背景卡片。
class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 10, 20, 0),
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

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.onTap, this.onLongPress});

  final String label;
  final VoidCallback onTap;

  /// 管理员长按移除（分类 / 标签）
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.outer),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, color: c.text2)),
      ),
    );
  }
}

/// 「+ 添加」胶囊：跟在分类 / 标签后面，虚线感的浅紫描边，和可点标签区分开。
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

class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: <Widget>[
          for (var i = 0; i < rows.length; i++) ...<Widget>[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                color: c.line,
                indent: 13,
                endIndent: 13,
              ),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.trailing,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String trailing;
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
              alignment: Alignment.center,
              child: Icon(icon, size: 15, color: c.accent),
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
            Flexible(
              child: Text(
                trailing,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right, size: 14, color: Color(0xFFB9BFCB)),
          ],
        ),
      ),
    );
  }
}

class _SheetPanel extends StatelessWidget {
  const _SheetPanel({
    required this.title,
    required this.children,
    required this.colors,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final List<Widget> children;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.line,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              if (subtitle != null) ...<Widget>[
                const SizedBox(height: 3),
                Text(subtitle!, style: TextStyle(fontSize: 11.5, color: c.sub)),
              ],
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// 格式化
// ============================================================

String? _formatSize(int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  const mb = 1024 * 1024;
  if (bytes >= 1024 * mb) {
    return '${(bytes / (1024 * mb)).toStringAsFixed(1)} GB';
  }
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}

/// 2026-01-02T15:04:05Z → 2026-01-02
String _formatDate(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '${local.year}-$m-$d';
}

/// 「导出到书库」对话框的返回值
class _ExportChoice {
  const _ExportChoice({required this.library, required this.format});
  final LibraryInfo library;
  final String format;
}

/// 选目标书库 + 导出格式（TXT / EPUB）
class _ExportDialog extends StatefulWidget {
  const _ExportDialog({
    required this.libraries,
    required this.initial,
    required this.initialFormat,
  });

  final List<LibraryInfo> libraries;
  final LibraryInfo? initial;
  final String initialFormat;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  late LibraryInfo? _lib = widget.initial;
  late String _format = widget.initialFormat;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final libs = widget.libraries;
    return AlertDialog(
      title: const Text('导出到书库'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '把已缓存的章节合并成文件写入小说书库，之后作为本地书阅读，不再依赖书源。仅支持小说书库。',
              style: TextStyle(fontSize: 12, color: c.sub, height: 1.6),
            ),
            const SizedBox(height: 16),
            if (libs.isEmpty)
              Text(
                '没有可写的书库，请先在网页端建一个书库。',
                style: TextStyle(fontSize: 12.5, color: c.sub),
              )
            else ...<Widget>[
              Text('目标书库', style: TextStyle(fontSize: 12, color: c.muted)),
              const SizedBox(height: 6),
              Container(
                decoration: BoxDecoration(
                  color: c.fill,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                child: DropdownButton<LibraryInfo>(
                  value: _lib ?? libs.first,
                  isExpanded: true,
                  underline: const SizedBox.shrink(),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  items: <DropdownMenuItem<LibraryInfo>>[
                    for (final l in libs)
                      DropdownMenuItem<LibraryInfo>(
                        value: l,
                        child: Text(
                          '${l.name} · ${l.typeLabel.isEmpty ? "混合" : l.typeLabel}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => _lib = v),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Text('文件格式', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                for (final f in <String>['txt', 'epub'])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(f.toUpperCase()),
                      selected: _format == f,
                      onSelected: (_) => setState(() => _format = f),
                    ),
                  ),
              ],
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
          onPressed: libs.isEmpty
              ? null
              : () => Navigator.of(context).pop(
                  _ExportChoice(library: _lib ?? libs.first, format: _format),
                ),
          child: const Text('开始导出'),
        ),
      ],
    );
  }
}

/// 换源候选面板：列出同一本书在其它书源的命中，按响应速度排。
class _SourceSwitchSheet extends StatelessWidget {
  const _SourceSwitchSheet({
    required this.currentId,
    required this.candidates,
    required this.c,
  });

  final String currentId;
  final List<OnlineHit> candidates;
  final AppColors c;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: c.card,
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
    ),
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Center(
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: c.line,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '切换书源',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text('选中的源会加入书架并替换当前源', style: TextStyle(fontSize: 12, color: c.sub)),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.55,
          ),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: candidates.length,
            itemBuilder: (context, i) {
              final hit = candidates[i];
              final isCurrent = hit.virtualId == currentId;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: isCurrent ? c.accentWash : c.fill,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.cloud_outlined,
                    size: 17,
                    color: isCurrent ? c.accent : c.sub,
                  ),
                ),
                title: Text(
                  hit.instanceName,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: c.ink,
                  ),
                ),
                subtitle: Text(
                  [
                    if (hit.latencyMs > 0) '${hit.latencyMs}ms',
                    if (hit.chapterCount > 0) '${hit.chapterCount} 章',
                    if (hit.latestChapter.isNotEmpty) hit.latestChapter,
                  ].join(' · '),
                  style: TextStyle(fontSize: 11, color: c.sub),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: isCurrent
                    ? Text(
                        '当前',
                        style: TextStyle(fontSize: 12, color: c.accent),
                      )
                    : Icon(Icons.chevron_right, size: 18, color: c.muted),
                onTap: isCurrent ? null : () => Navigator.pop(context, hit),
              );
            },
          ),
        ),
      ],
    ),
  );
}
