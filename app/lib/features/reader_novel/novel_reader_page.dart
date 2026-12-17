import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/novel_cache.dart';
import '../../core/progress_sync.dart';
import '../../core/session_scope.dart';
import 'novel_doc.dart';
import 'novel_panels.dart';
import 'novel_settings.dart';

/// 小说阅读器（原型 P9 / P9c / P9b / P9d）。
///
/// 沉浸式正文 + 点按三区分页 + 呼出菜单 + 12 套主题 + TextPainter 真分页。
/// 分页按「章节 × 排版参数 × 可视尺寸」缓存，改字号只重排当前章。
class NovelReaderPage extends StatefulWidget {
  const NovelReaderPage({
    super.key,
    required this.comicId,
    this.title = '',
    this.startChapter,
    this.startRatio,
  });

  final String comicId;
  final String title;

  /// 0 基章节下标（后端 `lastReadPage` 对小说就是章节号）
  final int? startChapter;

  /// 章节内位置比例，续读时用
  final double? startRatio;

  @override
  State<NovelReaderPage> createState() => _NovelReaderPageState();
}

/// 预取缓存的章节正文（不含排版）。
class _CachedChapter {
  const _CachedChapter({required this.title, required this.paragraphs});

  final String title;
  final List<String> paragraphs;
}

class _NovelReaderPageState extends State<NovelReaderPage>
    with SingleTickerProviderStateMixin {
  ApiClient? _api;

  ComicPages _toc = ComicPages.empty;
  NovelSettings _settings = const NovelSettings();

  bool _booting = true;
  bool _chapterLoading = false;
  String? _error;

  int _chapter = 0;
  String _chapterTitle = '';
  List<String> _paragraphs = const <String>[];

  NovelChapterLayout? _layout;
  String _layoutKey = '';
  String? _layoutPending;

  final Map<String, NovelChapterLayout> _cache = <String, NovelChapterLayout>{};

  /// 相邻章节正文预取，配合 [_cache] 里的预排版，支持跨章跟手翻页。
  final Map<int, _CachedChapter> _chapterCache = <int, _CachedChapter>{};
  Timer? _prefetchTimer;

  /// 后台预取范围：下一章多取几章（用户往下读最常见），上一章少一点。
  static const int _prefetchForward = 3;
  static const int _prefetchBack = 2;
  static const int _maxLayoutCache = _prefetchForward + _prefetchBack + 4;
  static const int _maxChapterCache = _prefetchForward + _prefetchBack + 3;

  /// 跨会话正文缓存的隔离标识 / 目录指纹
  String _cacheScope = '';
  String _tocFingerprint = '';

  /// 章节切换令牌：快速连点/预取回来晚了，旧请求的结果直接丢弃
  int _openToken = 0;

  /// 当前排版用的可视尺寸（跨章取排版缓存时拼 key 用）
  double _lastW = 0;
  double _lastH = 0;

  /// 跨章跟手：目标章（相邻章）的排版缓存。null = 没有缓存，不跟手。
  NovelChapterLayout? _turnCrossLayout;
  int _turnCrossChapter = -1;
  int _turnCrossPage = 0;

  /// 本章正文插图（url → 已解码位图）。自己解码、自己 dispose，
  /// 不挂在全局 ImageCache 上 —— 那边一淘汰，手里的 ui.Image 再画就崩。
  final Map<String, ui.Image> _images = <String, ui.Image>{};
  final Set<String> _imagesLoading = <String>{};

  /// 图片缓存上限。当前章用到的图不参与淘汰，其余按插入顺序丢掉。
  static const int _maxCachedImages = 48;

  int _page = 0;
  bool _menu = false;
  bool _bookmarked = false;

  /// 跟手翻页：0 → 1 是一次完整翻页。点击翻页和拖动翻页共用这一个控制器，
  /// 这样「拖一半松手回弹」和「点一下整页翻过去」是同一条曲线。
  late final AnimationController _turnCtrl;
  int _turnDir = 1;
  double _dragDx = 0;
  bool _dragActive = false;

  double _height = 0;

  int? _pendingPage;
  double? _pendingRatio;

  /// 调排版参数时固定住的阅读位置。连续拖动滑杆会触发多次重排，
  /// 每次都用「当前页比例」会把位置一路往后带，必须只取第一次。
  double? _layoutAnchor;

  /// 章节内进度滑杆的拖动值（松手才真正翻页，拖动中只预览）
  double? _sliderPage;

  Timer? _saveTimer;
  bool _saving = false;

  Timer? _autoTimer;

  FlutterTts? _tts;
  bool _speaking = false;

  String? _toastText;
  Timer? _toastTimer;

  /// 搜索：本章命中、当前选中的那条
  List<NovelHit> _hits = const <NovelHit>[];
  NovelHit? _activeHit;

  /// 从全书搜索跳章过来时要定位的词，等这一章排好版再算页码
  String? _pendingSearch;

  /// 下一次重排要把「当前命中」重新定位一次（搜索跳转后紧跟着尺寸变化用）
  bool _pendingHitFocus = false;

  final FocusNode _focus = FocusNode(debugLabel: 'novel-reader');

  @override
  void initState() {
    super.initState();
    _turnCtrl =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 260),
        )..addStatusListener((status) {
          if (status != AnimationStatus.completed) return;
          // 先提交页码再清零：顺序反了会先画回旧页闪一帧
          _commitTurn(_turnDir);
          _turnCtrl.value = 0;
        });
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // 按键走全局 handler：弹层开合会把焦点抢走，Focus 节点不可靠，
    // 音量键 / 方向键必须随时能翻页
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_api != null) return;
    // 直接被外部唤起时，这一页可能比启动握手更早渲染；
    // api 取不到就等 SessionScope 通知（依赖已注册，会再进来一次）
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    _api = api;
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final api = _api;
    if (api == null) return;
    try {
      final settings = await NovelSettings.load();
      final toc = await api.pages(widget.comicId);
      if (!mounted) return;
      // 跨会话缓存：按服务器 + 账号隔离，目录指纹变了整本作废重下
      final session = SessionScope.of(context);
      _cacheScope = NovelDiskCache.scopeKey(
        api.baseUrl,
        session.user?.username,
      );
      _tocFingerprint = NovelDiskCache.tocFingerprint(toc);
      await NovelDiskCache.instance.prepareBook(
        _cacheScope,
        widget.comicId,
        _tocFingerprint,
      );
      if (!mounted) return;
      final chapters = toc.entries.length;
      final start = (widget.startChapter ?? 0).clamp(
        0,
        chapters == 0 ? 0 : chapters - 1,
      );
      setState(() {
        _settings = settings;
        _toc = toc;
        _booting = false;
        if (chapters == 0) _error = '这本书没有可读的章节';
      });
      if (chapters == 0) return;
      _syncAutoTimer();
      await _openChapter(chapters == 0 ? 0 : start, ratio: widget.startRatio);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _booting = false;
        _error = e.message;
      });
    }
  }

  // ---------------------------------------------------------------
  // 章节
  // ---------------------------------------------------------------

  String _keyFor(double w, double h) => _keyForChapter(_chapter, w, h);

  String _keyForChapter(int chapter, double w, double h) =>
      '$chapter|${_settings.signature}|${w.round()}x${h.round()}';

  int _resolveChapterPage(NovelChapterLayout layout, int? page, double? ratio) {
    if (layout.pageCount <= 0) return 0;
    if (page != null) {
      return page < 0
          ? layout.pageCount - 1
          : page.clamp(0, layout.pageCount - 1);
    }
    if (ratio != null) {
      return NovelLayoutEngine.pageForRatio(layout.pageCount, ratio);
    }
    return _page.clamp(0, layout.pageCount - 1);
  }

  /// 用已知尺寸同步拿本章排版：缓存有就复用，没有就当场排。
  NovelChapterLayout? _layoutForChapter(int chapter, List<String> paragraphs) {
    if (_lastW <= 0 || _lastH <= 0 || paragraphs.isEmpty) return null;
    final key = _keyForChapter(chapter, _lastW, _lastH);
    final cached = _cache[key];
    if (cached != null) return cached;
    final laid = NovelLayoutEngine.layout(
      paragraphs: paragraphs,
      settings: _settings,
      maxWidth: _lastW,
      maxHeight: _lastH,
      images: _images,
    );
    _cache[key] = laid;
    _trimCache(key);
    return laid;
  }

  /// 把一章正文/排版一次性换到屏幕上。有尺寸时同一帧出内容，避免先空白再排版。
  void _showChapter(
    int target,
    String title,
    List<String> paragraphs, {
    int? page,
    double? ratio,
  }) {
    final paras = paragraphs.isEmpty
        ? const <String>['（这一章没有可显示的正文，可能是纯图片章节）']
        : paragraphs;
    final prev = _layout;
    final prevInCache =
        prev != null && _cache.values.any((l) => identical(l, prev));
    final laid = _layoutForChapter(target, paras);
    _layoutPending = null;

    if (laid != null) {
      final key = _keyForChapter(target, _lastW, _lastH);
      final pageNo = _resolveChapterPage(laid, page, ratio);
      setState(() {
        _chapter = target;
        _chapterTitle = title;
        _paragraphs = paras;
        _layout = laid;
        _layoutKey = key;
        _page = pageNo;
        _chapterLoading = false;
        _error = null;
        _bookmarked = false;
        _menu = false;
        _hits = const <NovelHit>[];
        _activeHit = null;
      });
      _pendingPage = null;
      _pendingRatio = null;
      if (prev != null && !identical(prev, laid) && !prevInCache) {
        prev.dispose();
      }
      if (paragraphs.isNotEmpty) unawaited(_loadImages(paragraphs));
      _schedulePrefetch();
      _scheduleProgressSave();
      if (_settings.autoSeconds > 0) _syncAutoTimer();
      if (_speaking) unawaited(_restartSpeak());
      return;
    }

    // 冷启动还没有可视尺寸：先挂正文，首帧拿到尺寸后自动分页
    setState(() {
      _chapter = target;
      _chapterTitle = title;
      _paragraphs = paras;
      _layout = null;
      _layoutKey = '';
      _page = 0;
      _chapterLoading = false;
      _error = null;
      _bookmarked = false;
      _menu = false;
      _hits = const <NovelHit>[];
      _activeHit = null;
    });
    if (prev != null && !prevInCache) prev.dispose();
    if (paragraphs.isNotEmpty) unawaited(_loadImages(paragraphs));
    _syncAutoTimer();
    if (_speaking) unawaited(_restartSpeak());
  }

  Future<void> _openChapter(
    int index, {
    int? page,
    double? ratio,
    int skipEmpty = 0,
  }) async {
    final api = _api;
    if (api == null || _toc.entries.isEmpty) return;
    final target = index.clamp(0, _toc.entries.length - 1);
    final token = ++_openToken;

    _pendingPage = page;
    _pendingRatio = ratio;
    _layoutAnchor = null;
    _saveTimer?.cancel();
    _layoutPending = null;
    _prefetchTimer?.cancel();
    _turnCtrl.value = 0;
    _dragActive = false;
    _turnCrossLayout = null;
    _turnCrossChapter = -1;
    _turnCrossPage = 0;

    // 章节一换就回写一次，退出时至少记得读到第几章
    unawaited(_saveProgress(chapterOverride: target, ratioOverride: 0));

    // 内存预取命中：正文 + 排版都在，同一帧直接换章，不经过 loading / 空白页
    final mem = _chapterCache[target];
    if (mem != null && mem.paragraphs.isNotEmpty) {
      _showChapter(target, mem.title, mem.paragraphs, page: page, ratio: ratio);
      return;
    }

    // 进入加载态前先记下旧版面归属：孤儿版面要释放，缓存里的由 _cache 管
    final oldLayout = _layout;
    final oldInCache =
        oldLayout != null && _cache.values.any((l) => identical(l, oldLayout));
    setState(() {
      _chapter = target;
      _chapterLoading = true;
      _error = null;
      _layout = null;
      _layoutKey = '';
      _page = 0;
      _bookmarked = false;
      _menu = false;
      _paragraphs = const <String>[];
      _chapterTitle = _toc.entries[target].label;
    });
    if (oldLayout != null && !oldInCache) oldLayout.dispose();

    // 跨会话磁盘缓存命中：不占网络
    try {
      final disk = await NovelDiskCache.instance.readChapter(
        _cacheScope,
        widget.comicId,
        target,
      );
      if (!mounted || token != _openToken) return;
      if (disk != null && disk.paragraphs.isNotEmpty) {
        final cached = _CachedChapter(
          title: disk.title.isNotEmpty
              ? disk.title
              : _toc.entries[target].label,
          paragraphs: disk.paragraphs,
        );
        _chapterCache[target] = cached;
        _trimChapterCache();
        _showChapter(
          target,
          cached.title,
          cached.paragraphs,
          page: page,
          ratio: ratio,
        );
        return;
      }
    } catch (_) {
      // 磁盘缓存读失败就继续走网络
    }

    if (!mounted || token != _openToken) return;
    try {
      final content = await api.chapter(widget.comicId, target);
      if (!mounted || token != _openToken) return;
      final paras = chapterParagraphs(content);

      // 封面 / 版权页这类纯图片章节没有正文，自动往后找一章能读的（最多跳 3 章）
      if (paras.isEmpty && skipEmpty < 3 && target < _toc.entries.length - 1) {
        await _openChapter(target + 1, page: 0, skipEmpty: skipEmpty + 1);
        return;
      }

      final title = content.title.isNotEmpty
          ? content.title
          : _toc.entries[target].label;
      if (paras.isNotEmpty) {
        _chapterCache[target] = _CachedChapter(title: title, paragraphs: paras);
        _trimChapterCache();
        unawaited(
          NovelDiskCache.instance.writeChapter(
            _cacheScope,
            widget.comicId,
            target,
            title,
            paras,
          ),
        );
      }
      _showChapter(target, title, paras, page: page, ratio: ratio);
    } on ApiException catch (e) {
      if (!mounted || token != _openToken) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _chapterLoading = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted || token != _openToken) return;
      setState(() {
        _chapterLoading = false;
        _error = '章节解析失败';
      });
    }
  }

  void _scheduleLayout(double w, double h) {
    if (_chapterLoading || _paragraphs.isEmpty || w <= 0 || h <= 0) return;
    _lastW = w;
    _lastH = h;
    final key = _keyFor(w, h);
    if (_layoutPending == key) return;
    _layoutPending = key;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layoutPending != key) return;
      _layoutPending = null;

      final prev = _layout;
      final prevWasInCache =
          prev != null && _cache.values.any((l) => identical(l, prev));
      final cached = _cache[key];
      final layout =
          cached ??
          NovelLayoutEngine.layout(
            paragraphs: _paragraphs,
            settings: _settings,
            maxWidth: w,
            maxHeight: h,
            images: _images,
          );
      if (cached == null) {
        _cache[key] = layout;
        _trimCache(key);
      }

      // 待定页码 / 比例：重新排版后尽量停在原位置
      var target = _pendingPage;
      if (target == null && _pendingRatio != null) {
        target = NovelLayoutEngine.pageForRatio(
          layout.pageCount,
          _pendingRatio!,
        );
      }
      _pendingPage = null;
      _pendingRatio = null;

      // 刚做过章内搜索定位、紧接着又重排了一次（典型场景：搜索页返回后键盘收起，
      // 阅读区高度变了）：把命中位置重新算一遍，别退回第一页
      if (target == null && _pendingHitFocus) {
        final active = _activeHit;
        final hitPage = active == null ? null : pageOfHit(layout, active);
        if (hitPage != null) target = hitPage;
      }
      _pendingHitFocus = false;

      // 纯重排（尺寸变化）：没有任何待定位置时保持当前页，不要回到第 1 页
      final int page;
      if (target == null) {
        page = _page.clamp(0, layout.pageCount - 1);
      } else if (target < 0) {
        page = layout.pageCount - 1;
      } else {
        page = target.clamp(0, layout.pageCount - 1);
      }

      setState(() {
        _layout = layout;
        _layoutKey = key;
        _page = page;
      });
      // 兜底用的旧版面已不在缓存里 → 新排版接上后释放
      if (prev != null && !identical(prev, layout) && !prevWasInCache) {
        prev.dispose();
      }
      // 排版稳定后预取相邻章节，翻到章首/章尾才能跟手跨章
      _schedulePrefetch();

      // 从全书搜索跳过来的：这一章排好版了，把它定位到第一处命中
      final pending = _pendingSearch;
      if (pending != null) {
        _pendingSearch = null;
        _applyChapterSearch(layout, pending);
        return;
      }

      _scheduleProgressSave();
    });
  }

  void _trimCache(String keep) {
    // 当前章 + 预取范围 + 跨章目标章都要留着
    const max = _maxLayoutCache;
    if (_cache.length <= max) return;
    final keys = _cache.keys.where((k) => k != keep).toList(growable: false);
    for (final k in keys) {
      if (_cache.length <= max) break;
      if (_turnCrossChapter >= 0 && k.startsWith('$_turnCrossChapter|')) {
        continue;
      }
      _cache.remove(k)?.dispose();
    }
  }

  void _trimChapterCache() {
    const max = _maxChapterCache;
    if (_chapterCache.length <= max) return;
    final keys = _chapterCache.keys.toList(growable: false);
    for (final k in keys) {
      if (_chapterCache.length <= max) break;
      if (k == _chapter || k == _turnCrossChapter) continue;
      _chapterCache.remove(k);
    }
  }

  /// 排版稳定后延迟预取相邻章节的正文 + 排版。
  ///
  /// 延迟到用户开始读当前页之后再算，避免刚翻页时和动画抢帧。
  void _schedulePrefetch() {
    _prefetchTimer?.cancel();
    _prefetchTimer = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      unawaited(_prefetchNeighbors());
    });
  }

  Future<void> _prefetchNeighbors() async {
    final api = _api;
    final layout = _layout;
    if (api == null || layout == null) return;
    if (_lastW <= 0 || _lastH <= 0) return;
    final cur = _chapter;
    final sig = _settings.signature;

    bool stillValid() =>
        mounted && _chapter == cur && _settings.signature == sig;

    Future<_CachedChapter?> loadContent(int index) async {
      final mem = _chapterCache[index];
      if (mem != null) return mem;

      // 先看跨会话磁盘缓存
      try {
        final disk = await NovelDiskCache.instance.readChapter(
          _cacheScope,
          widget.comicId,
          index,
        );
        if (!stillValid()) return null;
        if (disk != null && disk.paragraphs.isNotEmpty) {
          final cached = _CachedChapter(
            title: disk.title.isNotEmpty
                ? disk.title
                : _toc.entries[index].label,
            paragraphs: disk.paragraphs,
          );
          _chapterCache[index] = cached;
          _trimChapterCache();
          return cached;
        }
      } catch (_) {}

      if (!stillValid()) return null;
      try {
        final content = await api.chapter(widget.comicId, index);
        if (!stillValid()) return null;
        final paras = chapterParagraphs(content);
        if (paras.isEmpty) {
          _chapterCache[index] = const _CachedChapter(
            title: '',
            paragraphs: <String>[],
          );
          return null;
        }
        final title = content.title.isNotEmpty
            ? content.title
            : _toc.entries[index].label;
        final cached = _CachedChapter(title: title, paragraphs: paras);
        _chapterCache[index] = cached;
        _trimChapterCache();
        unawaited(
          NovelDiskCache.instance.writeChapter(
            _cacheScope,
            widget.comicId,
            index,
            title,
            paras,
          ),
        );
        return cached;
      } catch (_) {
        return null; // 预取失败不打扰阅读，真正翻章时会再拉
      }
    }

    Future<void> one(int index) async {
      if (index < 0 || index >= _toc.entries.length) return;
      if (!stillValid()) return;
      final key = _keyForChapter(index, _lastW, _lastH);
      if (_cache.containsKey(key)) return;

      final cached = await loadContent(index);
      if (cached == null || cached.paragraphs.isEmpty) return;
      if (!stillValid()) return;
      if (_cache.containsKey(key)) return;
      final laid = NovelLayoutEngine.layout(
        paragraphs: cached.paragraphs,
        settings: _settings,
        maxWidth: _lastW,
        maxHeight: _lastH,
        images: _images,
      );
      if (!stillValid()) {
        laid.dispose();
        return;
      }
      if (_cache.containsKey(key)) {
        laid.dispose();
        return;
      }
      _cache[key] = laid;
      _trimCache(_layoutKey);
    }

    // 由近到远：先下一章、再上一章，然后往后两章 / 往前两章……
    final order = <int>[];
    final span = _prefetchForward > _prefetchBack
        ? _prefetchForward
        : _prefetchBack;
    for (var d = 1; d <= span; d++) {
      if (d <= _prefetchForward) order.add(cur + d);
      if (d <= _prefetchBack) order.add(cur - d);
    }
    await Future.wait(order.map(one));
  }

  /// 章首 / 章尾继续拖时，要对齐的是哪一章
  int _crossTargetChapter(int dir, NovelChapterLayout layout) {
    if (dir > 0 &&
        _page >= layout.pageCount - 1 &&
        _chapter < _toc.entries.length - 1) {
      return _chapter + 1;
    }
    if (dir < 0 && _page <= 0 && _chapter > 0) {
      return _chapter - 1;
    }
    return -1;
  }

  NovelChapterLayout? _crossLayoutFor(int chapter) {
    if (chapter < 0 || _lastW <= 0 || _lastH <= 0) return null;
    return _cache[_keyForChapter(chapter, _lastW, _lastH)];
  }

  /// 把本章出现的 EPUB 插图下载并解码。
  ///
  /// 走 [ApiClient.fetchBytes]：自动带会话 Cookie（`<img>` 直连会 401），
  /// 解码时按宽度降采样，整本书的图也不会把内存吃掉。
  Future<void> _loadImages(List<String> paragraphs) async {
    final api = _api;
    if (api == null) return;

    final pending = <String>[];
    for (final p in paragraphs) {
      if (!isImageParagraph(p)) continue;
      final url = imageUrlOf(p);
      if (url.isEmpty ||
          _images.containsKey(url) ||
          _imagesLoading.contains(url)) {
        continue;
      }
      _imagesLoading.add(url);
      pending.add(url);
    }
    if (pending.isEmpty) return;

    final chapter = _chapter;
    var loadedAny = false;
    await Future.wait(
      pending.map((url) async {
        try {
          final bytes = await api.fetchBytes(url);
          if (bytes.isEmpty) return;
          final codec = await ui.instantiateImageCodec(
            bytes,
            targetWidth: 1400,
            allowUpscaling: false,
          );
          final frame = await codec.getNextFrame();
          final img = frame.image;
          if (!mounted || _chapter != chapter) {
            img.dispose();
            return;
          }
          _images[url] = img;
          loadedAny = true;
        } catch (_) {
          // 单张图失败不该影响正文阅读
        } finally {
          _imagesLoading.remove(url);
        }
      }),
    );

    if (!mounted || !loadedAny || _chapter != chapter) return;
    // 图片占了就别无限攒：只保留最近若干张，当前章用到的绝不淘汰
    final inUse = <String>{};
    for (final p in _paragraphs) {
      if (isImageParagraph(p)) inUse.add(imageUrlOf(p));
    }
    for (final url in _images.keys.toList(growable: false)) {
      if (_images.length <= _maxCachedImages) break;
      if (inUse.contains(url)) continue;
      _images.remove(url)?.dispose();
    }
    // 图片尺寸变了 → 之前按占位高排的版全部作废，重排当前章。
    // 当前版面先留着当兜底，等新排版算完再替换，避免先闪一帧空白。
    final keep = _layout;
    for (final l in _cache.values) {
      if (!identical(l, keep)) l.dispose();
    }
    _cache.clear();
    setState(() {
      _layoutKey = '';
      _layoutPending = null;
      _turnCrossLayout = null;
      _turnCrossChapter = -1;
      _turnCrossPage = 0;
    });
  }

  // ---------------------------------------------------------------
  // 翻页
  // ---------------------------------------------------------------

  /// 九宫格「上一章 / 下一章」：直接跳到相邻章节开头（不依赖当前页码）。
  void _jumpChapter(int delta) {
    if (_chapterLoading || _toc.entries.isEmpty) return;
    final target = _chapter + delta;
    if (target < 0) {
      _toast('已经是第一章了');
      return;
    }
    if (target >= _toc.entries.length) {
      _toast('已经是最后一章了');
      return;
    }
    _layoutAnchor = null;
    _activeHit = null;
    _stopSpeak();
    unawaited(_openChapter(target, page: 0));
  }

  void _turn(int delta) {
    final layout = _layout;
    if (layout == null) return;
    _layoutAnchor = null;
    _activeHit = null;

    final next = _page + delta;
    // 跨章：目标页不在当前 layout 里，没法做跟手动画，走原来的加载流程
    if (next < 0) {
      if (_chapter > 0) {
        _stopSpeak();
        unawaited(_openChapter(_chapter - 1, page: -1));
      } else {
        _toast('已经是第一页了');
      }
      return;
    }
    if (next >= layout.pageCount) {
      if (_chapter < _toc.entries.length - 1) {
        _stopSpeak();
        unawaited(_openChapter(_chapter + 1, page: 0));
      } else {
        _stopSpeak();
        _toast('已经是最后一章了');
      }
      return;
    }

    // 无动效 / 动画还没跑完：直接落页，不要叠加第二条动画
    if (_settings.effect == NovelPageEffect.none || _turnCtrl.isAnimating) {
      _commitTurn(delta);
      return;
    }
    // 目标页要在 build 里预先建好（动画每帧只换变换），
    // 所以方向变化必须走一次 setState。
    setState(() => _turnDir = delta);
    _turnCtrl.forward(from: 0);
  }

  /// 真正把页码落到下一屏（动画结束或被点了「无」动效时调用）
  void _commitTurn(int delta) {
    final cross = _turnCrossLayout;
    if (cross != null) {
      _commitCrossChapter(cross);
      return;
    }
    final layout = _layout;
    if (layout == null) return;
    final next = (_page + delta).clamp(0, layout.pageCount - 1);
    if (next == _page) return;
    setState(() {
      _page = next;
      _bookmarked = false;
    });
    _scheduleProgressSave();
    // 手动翻页后自动翻页重新计时，别刚翻完又被自动翻走
    if (_settings.autoSeconds > 0) _syncAutoTimer();
    // 朗读中手动翻页：换页继续读，不要念旧页
    if (_speaking) unawaited(_restartSpeak());
  }

  /// 跨章跟手落定：直接用预取的正文 + 排版切到相邻章，不再等网络。
  void _commitCrossChapter(NovelChapterLayout layout) {
    final targetChapter = _turnCrossChapter;
    final targetPage = _turnCrossPage.clamp(0, layout.pageCount - 1);
    final cached = _chapterCache[targetChapter];
    _turnCrossLayout = null;
    _turnCrossChapter = -1;
    _turnCrossPage = 0;
    _dragDx = 0;
    if (cached == null || cached.paragraphs.isEmpty) {
      unawaited(_openChapter(targetChapter, page: targetPage));
      return;
    }
    final key = _keyForChapter(targetChapter, _lastW, _lastH);
    setState(() {
      _chapter = targetChapter;
      _chapterTitle = cached.title;
      _paragraphs = cached.paragraphs;
      _layout = layout;
      _layoutKey = key;
      _page = targetPage;
      _bookmarked = false;
      _menu = false;
      _error = null;
      _chapterLoading = false;
      _hits = const <NovelHit>[];
      _activeHit = null;
    });
    _layoutAnchor = null;
    _scheduleProgressSave();
    if (_settings.autoSeconds > 0) _syncAutoTimer();
    if (_speaking) unawaited(_restartSpeak());
    unawaited(_loadImages(cached.paragraphs));
    _schedulePrefetch();
  }

  // ---- 拖动翻页（跟手） ----

  void _onDragStart(DragStartDetails d) {
    if (_menu || _layout == null) return;
    _dragActive = true;
    _dragDx = 0;
    _turnCrossLayout = null;
    _turnCrossChapter = -1;
    _turnCrossPage = 0;
  }

  void _onDragUpdate(DragUpdateDetails d, double width) {
    if (!_dragActive || _menu || width <= 0) return;
    if (_settings.effect == NovelPageEffect.none) return;
    final layout = _layout;
    if (layout == null) return;

    _dragDx += d.delta.dx;
    final dir = _dragDx < 0 ? 1 : -1;
    final target = _page + dir;

    // 章首 / 章尾：相邻章已预取排版就跟手跨章；没预取到则不跟手，
    // 松手后由 _onDragEnd → _turn 走原来的加载流程。
    NovelChapterLayout? crossLayout;
    var crossChapter = -1;
    var crossPage = 0;
    if (target < 0 || target >= layout.pageCount) {
      final neighbor = _crossTargetChapter(dir, layout);
      if (neighbor < 0) return;
      crossLayout = _crossLayoutFor(neighbor);
      if (crossLayout == null || crossLayout.pageCount == 0) return;
      crossChapter = neighbor;
      crossPage = dir < 0 ? crossLayout.pageCount - 1 : 0;
    }

    // 方向锁：只有在回弹到 0 附近时才允许换方向，避免来回抖
    if (dir != _turnDir && _turnCtrl.value > 0.001) return;

    final changed =
        dir != _turnDir ||
        crossLayout != _turnCrossLayout ||
        crossChapter != _turnCrossChapter ||
        crossPage != _turnCrossPage;
    _layoutAnchor = null;
    _activeHit = null;
    if (changed) {
      setState(() {
        _turnDir = dir;
        _turnCrossLayout = crossLayout;
        _turnCrossChapter = crossChapter;
        _turnCrossPage = crossPage;
      });
    }
    _turnCtrl.value = (_dragDx.abs() / width).clamp(0.0, 1.0);
  }

  void _onDragEnd(DragEndDetails d) {
    if (!_dragActive) return;
    _dragActive = false;
    if (_settings.effect == NovelPageEffect.none) return;
    final velocity = (d.primaryVelocity ?? 0).abs();
    if (_turnCtrl.value <= 0.001) {
      // 没拖出跟手进度：要么只是轻划，要么在章首/章尾继续滑但相邻章
      // 还没预取排版。后者和点击一样直接翻章（走加载）。
      final layout = _layout;
      if (layout != null && (_dragDx.abs() > 44 || velocity > 380)) {
        final dir = _dragDx < 0 ? 1 : -1;
        if (_crossTargetChapter(dir, layout) >= 0) _turn(dir);
      }
      return;
    }
    if (_turnCtrl.value > 0.28 || velocity > 380) {
      if (_turnCtrl.value >= 0.999) {
        // 已拖到 100%：控制器已在终点，forward 不会再触发完成回调
        _commitTurn(_turnDir);
        _turnCtrl.value = 0;
      } else {
        _turnCtrl.forward();
      }
    } else {
      _turnCtrl.reverse().then((_) {
        if (!mounted) return;
        _turnCtrl.value = 0;
        if (_turnCrossLayout != null) {
          setState(() {
            _turnCrossLayout = null;
            _turnCrossChapter = -1;
            _turnCrossPage = 0;
          });
        }
      });
    }
  }

  Future<void> _restartSpeak() async {
    try {
      await _tts?.stop();
    } catch (_) {}
    if (!mounted || !_speaking) return;
    await _speakPage();
  }

  void _jumpToChapter(int index) {
    _layoutAnchor = null;
    _activeHit = null;
    _hits = const <NovelHit>[];
    if (index == _chapter) return;
    _stopSpeak();
    unawaited(_openChapter(index, page: 0));
  }

  // ---------------------------------------------------------------
  // 进度
  // ---------------------------------------------------------------

  double get _chapterRatio {
    final layout = _layout;
    if (layout == null) return 0;
    return layout.ratioOf(_page);
  }

  double get _overallRatio {
    final total = _toc.entries.length;
    if (total <= 0) return 0;
    return ((_chapter + _chapterRatio) / total).clamp(0.0, 1.0);
  }

  void _scheduleProgressSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_saveProgress());
    });
  }

  Future<void> _saveProgress({
    int? chapterOverride,
    double? ratioOverride,
  }) async {
    if (_toc.totalPages <= 0 || _saving) return;
    _saving = true;
    try {
      // 先写本地队列：离线阅读的进度不会丢，连上书库后自动补传
      await ProgressSync.instance.record(
        comicId: widget.comicId,
        title: _toc.title.isNotEmpty ? _toc.title : widget.title,
        kind: 'novel',
        page: chapterOverride ?? _chapter,
        totalPages: _toc.totalPages,
        ratio: ratioOverride ?? _chapterRatio,
      );
      final api = _api;
      if (api != null) {
        // 不 await 网络提交：断网时别让下一次保存卡在超时里
        unawaited(ProgressSync.instance.syncAll(api));
      }
    } catch (_) {
      // 进度写失败不该打扰阅读
    } finally {
      _saving = false;
    }
  }

  // ---------------------------------------------------------------
  // 设置
  // ---------------------------------------------------------------

  Future<void> _applySettings(NovelSettings incoming) async {
    var next = incoming;
    // 记住用户在设置里挑的主题属于哪一边，底栏「夜间」按钮才能来回切
    if (next.theme != _settings.theme) {
      next = next.palette.isNight
          ? next.copyWith(nightTheme: next.theme)
          : next.copyWith(dayTheme: next.theme);
    }
    if (next.signature == _settings.signature) {
      // 只改了开关类设置（音量键 / 自动翻页 / 页脚），不用重排，但要重设定时器
      setState(() => _settings = next);
      _syncAutoTimer();
      await next.save();
      return;
    }
    if (next.layoutSignature != _settings.layoutSignature) {
      _layoutAnchor ??= _chapterRatio;
      _pendingRatio = _layoutAnchor;
      _pendingPage = null;
    } else {
      // 只改了主题 / 翻页动效：页数不会变，停在原页就行
      _pendingPage = _page;
      _pendingRatio = null;
    }
    setState(() {
      _settings = next;
      // 旧版面先留着顶到新排版完成，期间不出现空白帧。
      // 旧排版还挂在旧 signature 的 _cache key 下，新排版算好后自然替换。
      _layoutKey = '';
      _layoutPending = null;
      _turnCrossLayout = null;
      _turnCrossChapter = -1;
      _turnCrossPage = 0;
    });
    _syncAutoTimer();
    await next.save();
  }

  /// 底栏的「夜间 / 日间」一键切换：只换主题，不重排版面参数，
  /// 所以阅读位置不会跳。
  Future<void> _toggleNight() async {
    final next = _settings.toggleNight();
    await _applySettings(next);
    if (!mounted) return;
    _toast(
      next.palette.isNight
          ? '夜间模式 · ${next.palette.name}'
          : '日间模式 · ${next.palette.name}',
    );
  }

  // ---------------------------------------------------------------
  // 朗读
  // ---------------------------------------------------------------

  Future<FlutterTts?> _ensureTts() async {
    final cached = _tts;
    if (cached != null) return cached;
    final tts = FlutterTts();
    try {
      // 有些机器（含模拟器）系统里没设默认语音引擎，tts_default_synth 是 null，
      // 这时 speak() 会静默失败 —— 显式挑一个引擎指过去。
      try {
        final def = await tts.getDefaultEngine;
        if (def == null || '$def'.trim().isEmpty || '$def' == 'null') {
          final engines = await tts.getEngines;
          if (engines is List && engines.isNotEmpty) {
            await tts.setEngine('${engines.first}');
          }
        }
      } catch (_) {}

      // 先问系统有没有中文语音。没装中文语音包时退回默认语言，
      // 能出声总比静默失败强，但要明确提示用户。
      var zhOk = false;
      var lang = 'zh-CN';
      try {
        final a = await tts.isLanguageAvailable('zh-CN');
        zhOk = a == true || a == 1;
      } catch (_) {
        zhOk = false;
      }
      if (!zhOk) {
        try {
          final b = await tts.isLanguageAvailable('zh');
          if (b == true || b == 1) {
            zhOk = true;
            lang = 'zh';
          }
        } catch (_) {}
      }
      await tts.setLanguage(lang);
      await tts.setSpeechRate(0.5);
      await tts.setPitch(1.0);
      await tts.setVolume(1.0);
      // 读完一页再回调，用来接着念下一页
      await tts.awaitSpeakCompletion(true);
      tts.setCompletionHandler(() {
        if (!mounted || !_speaking) return;
        // 一页读完自动往下一页
        final layout = _layout;
        if (layout == null) return;
        if (_page + 1 < layout.pageCount) {
          setState(() {
            _page = _page + 1;
            _bookmarked = false;
          });
          _scheduleProgressSave();
          unawaited(_speakPage());
        } else if (_chapter < _toc.entries.length - 1) {
          unawaited(
            _openChapter(_chapter + 1, page: 0).then((_) {
              if (_speaking) unawaited(_speakPage());
            }),
          );
        } else {
          unawaited(_stopSpeak());
        }
      });
      tts.setErrorHandler((_) {
        if (!mounted || !_speaking) return;
        // 合成报错（Android 常见 -7）基本都是系统缺中文语音包，
        // 必须说清楚去哪儿装，否则用户只会觉得「点朗读没反应」。
        _toast('朗读失败：系统语音引擎缺中文语音包，去「设置 - 无障碍 - 文字转语音」下载');
        unawaited(_stopSpeak());
      });
      _tts = tts;
      if (!zhOk && mounted) _toast('系统没装中文语音包，朗读可能不准');
      return tts;
    } catch (_) {
      if (mounted) _toast('系统语音引擎不可用，检查「设置 - 无障碍 - 文字转语音」');
      try {
        await tts.stop();
      } catch (_) {}
      return null;
    }
  }

  Future<void> _speakPage() async {
    final layout = _layout;
    if (layout == null || _page >= layout.pageCount) return;
    final text = pagesText(_paragraphs, layout.pages[_page]);
    if (text.trim().isEmpty) return;
    final tts = await _ensureTts();
    if (tts == null) return;
    try {
      // 开了 awaitSpeakCompletion，这个 await 会等到整页念完
      final result = await tts.speak(text);
      if (!mounted || !_speaking) return;
      if (result != 1) {
        _toast('朗读没有启动，系统缺少可用的语音引擎');
        await _stopSpeak();
      }
    } catch (_) {
      if (!mounted) return;
      _toast('朗读启动失败');
      await _stopSpeak();
    }
  }

  Future<void> _toggleSpeak() async {
    if (_speaking) {
      await _stopSpeak();
      return;
    }
    if (_layout == null) return;
    setState(() => _speaking = true);
    await _speakPage();
  }

  Future<void> _stopSpeak() async {
    if (!_speaking && _tts == null) return;
    if (mounted) setState(() => _speaking = false);
    try {
      await _tts?.stop();
    } catch (_) {}
  }

  /// 自动翻页用「一次性定时器 + 每翻一页重新计时」，
  /// 不用 Timer.periodic —— 周期定时器在多处被重复创建时会叠加触发，
  /// 表现就是一次跳好几页。
  void _syncAutoTimer() {
    _autoTimer?.cancel();
    _autoTimer = null;
    final seconds = _settings.autoSeconds;
    if (seconds <= 0 || !mounted) return;
    _autoTimer = Timer(Duration(seconds: seconds), () {
      if (!mounted) return;
      if (!_menu && !_chapterLoading) _turn(1);
      _syncAutoTimer();
    });
  }

  // ---------------------------------------------------------------
  // 书签
  // ---------------------------------------------------------------

  Future<void> _toggleBookmark() async {
    final api = _api;
    if (api == null) return;
    if (_bookmarked) {
      _toast('这一页已经加过书签了');
      return;
    }
    try {
      await api.upsertBookmark(
        widget.comicId,
        chapterIndex: _chapter,
        positionRatio: _chapterRatio,
        chapterTitle: _chapterTitle,
        name: '$_chapterTitle · 第 ${_page + 1} 页',
      );
      if (!mounted) return;
      setState(() => _bookmarked = true);
      _toast('已添加书签 · $_chapterTitle');
    } on ApiException catch (e) {
      _toast(e.message);
    }
  }

  // ---------------------------------------------------------------
  // 交互
  // ---------------------------------------------------------------

  void _handleTap(TapUpDetails d, double w, double h) {
    if (_menu) {
      setState(() => _menu = false);
      return;
    }
    if (w <= 0 || h <= 0) return;
    // 九宫格点击区（原型 P9b）：按落点算出格子，执行该格配置的动作
    final col = ((d.localPosition.dx / w) * 3).floor().clamp(0, 2);
    final row = ((d.localPosition.dy / h) * 3).floor().clamp(0, 2);
    final grid = _settings.tapGrid;
    final action = grid[row * 3 + col];
    switch (action) {
      case NovelTapAction.prevPage:
        _turn(-1);
        break;
      case NovelTapAction.nextPage:
        _turn(1);
        break;
      case NovelTapAction.prevChapter:
        _jumpChapter(-1);
        break;
      case NovelTapAction.nextChapter:
        _jumpChapter(1);
        break;
      case NovelTapAction.menu:
        setState(() => _menu = true);
        break;
      case NovelTapAction.toc:
        unawaited(_openToc());
        break;
      case NovelTapAction.speak:
        unawaited(_toggleSpeak());
        break;
      case NovelTapAction.bookmark:
        unawaited(_toggleBookmark());
        break;
      case NovelTapAction.none:
        break;
    }
  }

  bool _onKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // 弹出层打开时把按键让给弹层
    if (Navigator.of(context).canPop() &&
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final key = event.logicalKey;
    if (_settings.volumeKeys &&
        (key == LogicalKeyboardKey.audioVolumeUp ||
            key == LogicalKeyboardKey.audioVolumeDown)) {
      _turn(key == LogicalKeyboardKey.audioVolumeUp ? -1 : 1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      _turn(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      _turn(1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyM) {
      setState(() => _menu = !_menu);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _menu = false);
      return true;
    }
    return false;
  }

  void _toast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  Future<void> _leave() async {
    await _stopSpeak();
    _saveTimer?.cancel();
    await _saveProgress();
    if (mounted) context.pop();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _autoTimer?.cancel();
    _toastTimer?.cancel();
    _prefetchTimer?.cancel();
    _turnCtrl.dispose();
    _tts?.stop();
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _focus.dispose();
    final current = _layout;
    final currentInCache =
        current != null && _cache.values.any((l) => identical(l, current));
    for (final l in _cache.values) {
      l.dispose();
    }
    _cache.clear();
    if (current != null && !currentInCache) current.dispose();
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    _layout = null;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ---------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final palette = _settings.palette;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: palette.statusIconBrightness,
        statusBarBrightness: palette.isNight
            ? Brightness.dark
            : Brightness.light,
        systemNavigationBarColor: palette.bg,
        systemNavigationBarIconBrightness: palette.statusIconBrightness,
      ),
      child: Scaffold(
        backgroundColor: palette.bg,
        body: Focus(
          focusNode: _focus,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                _height = box.maxHeight;
                // 平板上正文不限宽会变成一行四五十个字，读起来很费劲。
                // 超过 760 就压到 700 并居中，手机端不受影响。
                final readingW = math.min(box.maxWidth, 700.0);
                final gutter = (box.maxWidth - readingW) / 2;
                // 正文排版区 = 屏宽减两侧页边距，屏高去掉上下留白与页脚
                final contentW = (readingW - _settings.marginH * 2).clamp(
                  80.0,
                  readingW,
                );
                final contentH = (_height - 42).clamp(80.0, _height);
                return Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: Center(
                        child: SizedBox(
                          width: readingW,
                          child: _buildBody(palette, box, contentW, contentH),
                        ),
                      ),
                    ),
                    Positioned(
                      left: gutter + 26,
                      right: gutter + 26,
                      bottom: 10,
                      child: _buildFooter(palette),
                    ),
                    Positioned.fill(
                      child: Center(
                        child: SizedBox(
                          width: readingW,
                          child: _buildMenu(palette),
                        ),
                      ),
                    ),
                    // 提示条：不占位，自己维护显示时长
                    if (_toastText != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 96,
                        child: Center(child: _toastBox(palette)),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    NovelTheme palette,
    BoxConstraints box,
    double w,
    double h,
  ) {
    final hPad = _settings.marginH;
    // 手势用的宽度 = 正文宽 + 两侧页边距，和点按分区保持一致
    final gestureW = w + hPad * 2;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: _menu
          ? null
          : (d) => _handleTap(d, gestureW, _height > 0 ? _height : h),
      onHorizontalDragStart: _menu ? null : _onDragStart,
      onHorizontalDragUpdate: _menu ? null : (d) => _onDragUpdate(d, gestureW),
      onHorizontalDragEnd: _menu ? null : _onDragEnd,
      child: _buildContent(palette, w, h),
    );
  }

  Widget _buildContent(NovelTheme palette, double w, double h) {
    if (_booting || _chapterLoading || (_layout == null && _error == null)) {
      if (!_booting && !_chapterLoading && _error == null) {
        _scheduleLayout(w, h);
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.sub,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _chapterLoading ? '正在解析本章…' : (_booting ? '正在读取目录…' : '正在排版…'),
              style: TextStyle(fontSize: 11.5, color: palette.sub),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: palette.sub, height: 1.6),
            ),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () => _openChapter(_chapter),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  border: Border.all(color: palette.line),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '重试',
                  style: TextStyle(fontSize: 12.5, color: palette.ctrl),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final layout = _layout;
    if (layout == null) return const SizedBox.expand();
    final fresh =
        _layoutKey == _keyFor(w, h) && layout.signature == _settings.signature;
    if (!fresh) {
      // 字号 / 边距 / 图片加载触发的重排：先用旧版面兜底，新排版好了无缝替换
      _scheduleLayout(w, h);
    }

    // 换章不再做淡入淡出：预取命中直接瞬切，避免闪一下空白
    return ClipRect(child: _buildTurnStack(layout, palette, w));
  }

  /// 一页的绘制层。Stack / Transform 里直接复用，动画期间每帧只换变换，
  /// painter 自身的 shouldRepaint 会挡住无意义的重绘。
  Widget _pageLayer(
    NovelChapterLayout layout,
    int index,
    NovelTheme palette, {
    List<NovelHit>? hits,
  }) {
    final page = layout.pages[index.clamp(0, layout.pageCount - 1)];
    final source = hits ?? _hits;
    final pageHits = source.isEmpty
        ? const <NovelHit>[]
        : source
              .where(
                (h) => page.slices.any((sl) => sl.paragraph == h.paragraph),
              )
              .toList(growable: false);
    // 每一页都是一张「不透明的纸」：仿真翻页旋转时要挡住下面的页，
    // 否则两层文字会叠在一起变成糊字。底色铺满整宽，页边距也算在纸里。
    return ColoredBox(
      color: palette.bg,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          _settings.marginH,
          12,
          _settings.marginH,
          30,
        ),
        child: SizedBox.expand(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: NovelPagePainter(
                layout: layout,
                page: page,
                paraGap: _settings.paraGap,
                hits: pageHits,
                activeHit: _activeHit,
                highlight: palette.isNight
                    ? const Color(0x55E8B84B)
                    : const Color(0x66FFD971),
                activeHighlight: palette.isNight
                    ? const Color(0x99E8B84B)
                    : const Color(0x99FFC93C),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 翻页合成：当前页 + 目标页，按 `_turnCtrl` 的进度做变换。
  ///
  /// 两层都在 build 里建好，动画每帧只改 Transform —— 拖动时不会因为
  /// 每帧重新排版 / 重绘而掉帧。
  Widget _buildTurnStack(
    NovelChapterLayout layout,
    NovelTheme palette,
    double w,
  ) {
    final effect = _settings.effect;
    final current = _pageLayer(layout, _page, palette);

    if (effect == NovelPageEffect.none) return current;

    final target = _page + _turnDir;
    final hasTarget = target >= 0 && target < layout.pageCount;
    final cross = _turnCrossLayout;
    // 目标页在本章就用本章页；越界且相邻章已预取排版就用相邻章的页，
    // 这样跨章和章内一样跟手（只换 Transform，不重排）。
    final Widget? next = hasTarget
        ? _pageLayer(layout, target, palette)
        : (cross != null && cross.pageCount > 0
              ? _pageLayer(
                  cross,
                  _turnCrossPage.clamp(0, cross.pageCount - 1),
                  palette,
                  hits: const <NovelHit>[],
                )
              : null);
    final fullW = w + _settings.marginH * 2;

    return AnimatedBuilder(
      animation: _turnCtrl,
      builder: (context, _) {
        final p = _turnCtrl.value;
        if (p <= 0.001) return current;

        final dir = _turnDir;

        switch (effect) {
          case NovelPageEffect.fade:
            // 先淡出再淡入，别让两页文字同时半透明叠在一起
            final outP = (1 - 2 * p).clamp(0.0, 1.0);
            final inP = (2 * p - 1).clamp(0.0, 1.0);
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (next != null) Opacity(opacity: inP, child: next),
                Opacity(opacity: outP, child: current),
              ],
            );
          case NovelPageEffect.slide:
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (next != null)
                  Transform.translate(
                    offset: Offset(dir * fullW * (1 - p), 0),
                    child: next,
                  ),
                Transform.translate(
                  offset: Offset(-dir * fullW * p, 0),
                  child: current,
                ),
              ],
            );
          case NovelPageEffect.cover:
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                current,
                if (next != null)
                  Transform.translate(
                    offset: Offset(dir * fullW * (1 - p), 0),
                    child: next,
                  ),
              ],
            );
          case NovelPageEffect.flip:
            // 两面绕同一条装订线转：当前页 0°→90° 掀起来，
            // 下一页 -90°→0° 跟着转正，接缝在侧边，像真书页。
            const half = math.pi / 2;
            final align = dir > 0
                ? Alignment.centerLeft
                : Alignment.centerRight;
            Matrix4 matrixOf(double deg) => Matrix4.identity()
              ..setEntry(3, 2, 0.0016)
              ..rotateY(deg);
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (next != null)
                  Transform(
                    alignment: align,
                    transform: matrixOf(-dir * (1 - p) * half * 0.96),
                    child: next,
                  ),
                Transform(
                  alignment: align,
                  transform: matrixOf(dir * p * half * 0.96),
                  child: Container(
                    // 掀起的一侧压一点暗，立体感全靠这层
                    foregroundDecoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: dir > 0
                            ? Alignment.centerLeft
                            : Alignment.centerRight,
                        end: dir > 0
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        colors: <Color>[
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.18 * p),
                        ],
                      ),
                    ),
                    child: current,
                  ),
                ),
              ],
            );
          case NovelPageEffect.none:
            return current;
        }
      },
    );
  }

  Widget _buildFooter(NovelTheme palette) {
    final layout = _layout;
    final pageCount = layout?.pageCount ?? 0;
    final pct = (_overallRatio * 100).round();

    return IgnorePointer(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          Expanded(
            child: Text(
              _chapterTitle.isEmpty ? widget.title : _chapterTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: palette.sub),
            ),
          ),
          if (pageCount > 0)
            Text(
              '${_page + 1}/$pageCount',
              style: TextStyle(
                fontSize: 10.5,
                color: palette.sub,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          const SizedBox(width: 10),
          Text(
            '$pct%',
            // 和其他页脚文字保持同一字号与颜色，不再单独加粗
            style: TextStyle(
              fontSize: 10.5,
              color: palette.sub,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenu(NovelTheme palette) {
    final chapters = _toc.entries.length;
    final layout = _layout;
    final pageCount = layout?.pageCount ?? 0;

    return IgnorePointer(
      ignoring: !_menu,
      child: AnimatedOpacity(
        opacity: _menu ? 1 : 0,
        duration: const Duration(milliseconds: 170),
        child: Column(
          children: <Widget>[
            // P9c 顶部横栏
            Container(
              decoration: BoxDecoration(
                color: palette.bar,
                border: Border(
                  bottom: BorderSide(color: palette.line, width: 0.8),
                ),
              ),
              child: Column(
                children: <Widget>[
                  SizedBox(
                    height: 52,
                    child: Row(
                      children: <Widget>[
                        const SizedBox(width: 6),
                        _iconButton(
                          icon: Icons.arrow_back_ios_new_rounded,
                          palette: palette,
                          onTap: _leave,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            widget.title.isEmpty ? _chapterTitle : widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: palette.ink,
                              letterSpacing: -0.01,
                            ),
                          ),
                        ),
                        _iconButton(
                          icon: Icons.search_rounded,
                          palette: palette,
                          onTap: _openSearch,
                        ),
                        const SizedBox(width: 2),
                        _bookmarkPill(palette),
                        const SizedBox(width: 12),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            _chapterTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: palette.sub),
                          ),
                        ),
                        Text(
                          '${_page + 1}/$pageCount · ${(_overallRatio * 100).round()}%',
                          style: TextStyle(
                            fontSize: 11,
                            color: palette.sub,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _menu = false),
                child: Container(
                  width: double.infinity,
                  // 原型 P9c：呼出菜单时正文压一层暗色，视觉上退到背景
                  color: palette.isNight
                      ? Colors.black.withValues(alpha: 0.28)
                      : const Color(0x1A1A140C),
                ),
              ),
            ),
            // P9c 底部工具条
            Container(
              decoration: BoxDecoration(
                color: palette.bar,
                border: Border(
                  top: BorderSide(color: palette.line, width: 0.8),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                      child: Row(
                        children: <Widget>[
                          _textButton('上一章', palette, () {
                            if (_chapter > 0) _jumpToChapter(_chapter - 1);
                          }),
                          // 章内进度：只在本章页之间拖，不跨章。
                          // 跨章交给两侧的「上一章 / 下一章」，和原型一致。
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3,
                                activeTrackColor: const Color(0xFFD9443F),
                                inactiveTrackColor: palette.line,
                                thumbColor: const Color(0xFFD9443F),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 12,
                                ),
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6.5,
                                ),
                                valueIndicatorColor: const Color(0xFFD9443F),
                                valueIndicatorTextStyle: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              child: Slider(
                                min: 0,
                                max: pageCount <= 1
                                    ? 1
                                    : (pageCount - 1).toDouble(),
                                divisions: pageCount <= 1
                                    ? null
                                    : pageCount - 1,
                                label: pageCount <= 1
                                    ? null
                                    : '${((_sliderPage ?? _page).round() + 1)}/$pageCount',
                                value: (_sliderPage ?? _page.toDouble()).clamp(
                                  0,
                                  pageCount <= 1
                                      ? 1
                                      : (pageCount - 1).toDouble(),
                                ),
                                onChanged: pageCount <= 1
                                    ? null
                                    : (v) => setState(() => _sliderPage = v),
                                onChangeEnd: pageCount <= 1
                                    ? null
                                    : (v) {
                                        final target = v.round();
                                        setState(() => _sliderPage = null);
                                        _goToPage(target);
                                      },
                              ),
                            ),
                          ),
                          _textButton('下一章', palette, () {
                            if (_chapter < chapters - 1)
                              _jumpToChapter(_chapter + 1);
                          }),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                      child: Row(
                        children: <Widget>[
                          _gridItem(
                            Icons.menu_book_outlined,
                            '目录',
                            palette,
                            _openToc,
                          ),
                          _gridItem(
                            _speaking
                                ? Icons.stop_circle_outlined
                                : Icons.headphones_rounded,
                            _speaking ? '停止' : '朗读',
                            palette,
                            _toggleSpeak,
                          ),
                          _gridItem(
                            palette.isNight
                                ? Icons.light_mode_rounded
                                : Icons.dark_mode_rounded,
                            palette.isNight ? '日间' : '夜间',
                            palette,
                            _toggleNight,
                          ),
                          _gridItem(
                            Icons.settings_outlined,
                            '设置',
                            palette,
                            () => showNovelSettingsPanel(
                              context,
                              settings: _settings,
                              onChanged: _applySettings,
                            ).whenComplete(_afterSheet),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _iconButton({
    required IconData icon,
    required NovelTheme palette,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: Colors.transparent),
        child: Icon(icon, size: 18, color: palette.ctrl),
      ),
    );
  }

  Widget _bookmarkPill(NovelTheme palette) {
    return GestureDetector(
      onTap: _toggleBookmark,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: palette.card,
          border: Border.all(color: palette.line),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              _bookmarked
                  ? Icons.bookmark_added
                  : Icons.bookmark_border_rounded,
              size: 14,
              color: _bookmarked ? const Color(0xFFD9443F) : palette.ctrl,
            ),
            const SizedBox(width: 4),
            Text(
              _bookmarked ? '已加书签' : '添加书签',
              style: TextStyle(fontSize: 11.5, color: palette.ink),
            ),
          ],
        ),
      ),
    );
  }

  Widget _textButton(String label, NovelTheme palette, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Text(
          label,
          style: TextStyle(fontSize: 12.5, color: palette.ctrl),
        ),
      ),
    );
  }

  Widget _gridItem(
    IconData icon,
    String label,
    NovelTheme palette,
    VoidCallback onTap,
  ) {
    return Expanded(
      child: InkResponse(
        onTap: onTap,
        radius: 34,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: <Widget>[
              Icon(icon, size: 22, color: palette.ctrl),
              const SizedBox(height: 6),
              Text(label, style: TextStyle(fontSize: 11, color: palette.ctrl)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toastBox(NovelTheme palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: palette.isNight
            ? Colors.white.withValues(alpha: 0.14)
            : const Color(0xF2111827),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        _toastText ?? '',
        style: TextStyle(
          fontSize: 12,
          color: palette.isNight ? palette.ink : Colors.white,
        ),
      ),
    );
  }

  /// 章内直接跳到某一页（滑杆松手时调用）
  void _goToPage(int target) {
    final layout = _layout;
    if (layout == null) return;
    final next = target.clamp(0, layout.pageCount - 1);
    if (next == _page) return;
    _turnCtrl.value = 0;
    setState(() {
      _page = next;
      _bookmarked = false;
      _activeHit = null;
    });
    _layoutAnchor = null;
    _syncAutoTimer();
    _scheduleProgressSave();
    if (_speaking) unawaited(_restartSpeak());
  }

  Future<void> _openSearch() async {
    final api = _api;
    if (api == null) return;
    await showNovelSearch(
      context,
      palette: _settings.palette,
      bookTitle: widget.title.trim().isEmpty ? _chapterTitle : widget.title,
      onSearch: (q) => api.searchNovel(widget.comicId, q),
      onPick: _jumpToSearchHit,
    );
    _afterSheet();
  }

  /// 全书搜索里点了一条：跳到那一章，并在章内定位到第一处命中。
  void _jumpToSearchHit(NovelSearchHit hit, String query) {
    setState(() => _menu = false);
    final layout = _layout;
    if (hit.chapterIndex == _chapter && layout != null) {
      _applyChapterSearch(layout, query);
      return;
    }
    _pendingSearch = query;
    _jumpToChapter(hit.chapterIndex);
  }

  /// 在本章排版结果里找词并跳到第一处命中，同时把整章命中都标上高亮。
  void _applyChapterSearch(NovelChapterLayout layout, String query) {
    final hits = searchLayout(layout, query);
    if (hits.isEmpty) return;
    final first = hits.first;
    final target = pageOfHit(layout, first);
    setState(() {
      _hits = hits;
      _activeHit = first;
      _bookmarked = false;
      if (target != null) {
        _page = target;
      }
    });
    // 搜索页返回后键盘收起会再排一次版，届时按命中重算页码
    _pendingHitFocus = true;
    _layoutAnchor = null;
    _scheduleProgressSave();
  }

  Future<void> _openToc() async {
    if (_toc.entries.isEmpty) return;
    final current = _chapter;
    await showNovelToc(
      context,
      palette: _settings.palette,
      entries: _toc.entries,
      current: current,
      onPick: _jumpToChapter,
    );
    _afterSheet();
  }

  /// 弹层关闭后：锚点失效（重新从当前页取），并把焦点还回来
  void _afterSheet() {
    _layoutAnchor = null;
    _focus.requestFocus();
  }
}
