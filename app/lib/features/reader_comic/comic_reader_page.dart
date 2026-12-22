import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/offline_library.dart';
import '../../core/progress_sync.dart';
import '../../core/haptics.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'comic_settings.dart';
import '../../widgets/ui.dart';

/// 漫画 / 图片型书目的阅读器（原型 P8）。
///
/// 三区点击翻页、工具栏常显、目录与画质弹层、进度回写，
/// 单页与双页共用同一个 PageView（双页把两个页号合成一个 spread）。
class ComicReaderPage extends StatefulWidget {
  const ComicReaderPage({
    super.key,
    required this.comicId,
    this.title = '',
    this.startPage,
  });

  final String comicId;
  final String title;

  /// 0 基起始页；不传就从第 0 页开始
  final int? startPage;

  @override
  State<ComicReaderPage> createState() => _ComicReaderPageState();
}

class _ComicReaderPageState extends State<ComicReaderPage> {
  /// 背景跟着设置里的背景档位走（纯黑 / 深灰 / 米白）
  Color get _bg => _settings.backdrop.color;

  ApiClient? _api;
  Map<String, String> _headers = const <String, String>{};

  ComicPages? _pages;
  String? _error;
  bool _loading = true;

  /// 这本书在所属系列里的位置（上一话 / 下一话）。
  /// 单本漫画为空 —— 此时工具栏不显示上下话按钮。
  SeriesNav _nav = SeriesNav.empty;

  ComicSettings _settings = const ComicSettings();

  PageController? _pc;

  /// 长条模式的竖向滚动控制器
  final ScrollController _stripCtrl = ScrollController();
  final FocusNode _focus = FocusNode();

  /// 长条模式：ListView 本体与「已构建页」的 key，用来读出每页在视口里的真实位置。
  /// 长条页高由图片比例决定且懒加载，不能再用「页数比例 × maxScrollExtent」估算。
  final GlobalKey _stripViewKey = GlobalKey();
  final Map<int, GlobalKey> _stripKeys = <int, GlobalKey>{};
  final Set<int> _stripBuilt = <int>{};

  /// 长条跳页令牌：新跳页或用户触摸都会让旧的跳页流程作废
  int _stripJumpToken = 0;

  /// 每个 spread 包含的 0 基页号
  List<List<int>> _spreads = const <List<int>>[];

  /// 当前 spread 的首页号（= 进度上报的 page）
  int _index = 0;

  /// 长条模式首次打开正在定位到记录页：期间禁止滚动回调覆盖进度
  bool _restoringStrip = false;

  bool _bars = true;
  bool _zoomed = false;

  /// 拖动进度滑杆时的预览值，松手才跳页
  double? _slideValue;

  Timer? _saveTimer;
  bool _saving = false;

  /// 自动翻页计时器（间隔来自设置，0 = 关）
  Timer? _autoTimer;

  /// 正在由计时器触发翻页，用来区分「手动翻」和「自动翻」
  bool _autoTicking = false;

  /// 已经做过章节级预取的下一话 comicId（防重复拉）
  final Set<String> _volumePrecached = <String>{};

  /// 正在跳下一话：到底后的继续滑动只触发一次
  bool _jumpingVolume = false;

  /// 本书书签（后端 `/api/comics/:id/bookmarks`），按页号升序
  List<ReadingBookmark> _bookmarks = const <ReadingBookmark>[];

  /// 原生音量键通道：阅读器打开期间接管，实现音量键翻页
  static const MethodChannel _keyChannel = MethodChannel('nowen/keys');

  /// 当前页对应的书签（同一页只记一个）
  ReadingBookmark? get _currentBookmark {
    for (final b in _bookmarks) {
      if (b.index == _index) return b;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 长条模式的滚动监听只挂一次，不能在 build 里重复挂
    _stripCtrl.addListener(_onStripScroll);
    _keyChannel.setMethodCallHandler(_onKeyChannel);
  }

  /// 原生侧收到音量键（仅在接管期间发来）
  Future<dynamic> _onKeyChannel(MethodCall call) async {
    if (call.method != 'volumeKey') return null;
    if (!mounted || !_settings.volumeKeys) return null;
    if ('${call.arguments}' == 'up') {
      _prev();
    } else {
      _next();
    }
    return null;
  }

  void _syncVolumeCapture() {
    unawaited(() async {
      try {
        await _keyChannel.invokeMethod<void>(
          'setCapture',
          _settings.volumeKeys && mounted,
        );
      } catch (_) {
        // 非 Android 宿主 / 通道不可用时忽略
      }
    }());
  }

  /// 只在阅读器内放开屏幕方向，退出时恢复全局竖屏锁定
  void _syncOrientation() {
    final list = switch (_settings.orientation) {
      ComicOrientation.portrait => const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ],
      ComicOrientation.landscape => const <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
      ComicOrientation.auto => const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
    };
    unawaited(SystemChrome.setPreferredOrientations(list));
  }

  Future<void> _loadBookmarks() async {
    final api = _api;
    if (api == null) return;
    try {
      final list = await api.bookmarks(widget.comicId);
      if (!mounted) return;
      setState(() => _bookmarks = list);
    } catch (_) {
      // 书签接口失败不影响阅读
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_api != null) return;
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    _api = api;
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final api = _api;
    if (api == null) return;
    final settingsFuture = ComicSettings.load();
    final headersFuture = api.cookieHeaders();
    final settings = await settingsFuture;
    final headers = await headersFuture;
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _headers = headers;
    });
    _syncImmersive();
    _syncOrientation();
    _syncVolumeCapture();
    unawaited(_loadBookmarks());
    await _load();
  }

  /// 当前生效的画质（本地选择的档位）
  ComicQuality get _quality => _settings.quality;

  Future<void> _load() async {
    final api = _api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 系列导航和页面并行取，失败也不影响阅读；
      // 本地（离线）书别等网络反查系列，最多等 1.5 秒就按单本模式继续。
      // 注意：反查系列一旦要把上万条系列翻几十页，可能耗几十秒，
      // 所以**不能 await 它再放行页面**——先渲染，nav 回来再后台补上。
      final navFuture = (api.isLocal(widget.comicId)
              ? api
                    .seriesNavOf(widget.comicId)
                    .timeout(
                      const Duration(milliseconds: 1500),
                      onTimeout: () => SeriesNav.empty,
                    )
              : api.seriesNavOf(widget.comicId))
          .catchError((Object _) => SeriesNav.empty);
      final pages = await api.pages(widget.comicId);
      if (!mounted) return;

      _buildSpreads(pages, _settings.pageMode.isDouble);
      final want = widget.startPage ?? 0;
      final maxPage = (pages.entries.isEmpty ? 1 : pages.entries.length) - 1;
      final safeWant = want.clamp(0, maxPage);
      final pos = _spreadOf(safeWant);
      // 双页一屏两页：进度页码统一记这一屏的首页号
      final startIdx = _spreads.isEmpty ? safeWant : _spreads[pos].first;

      setState(() {
        _pages = pages;
        _loading = false;
        _index = startIdx;
        _nav = SeriesNav.empty;
        _pc = PageController(initialPage: pos, keepPage: false);
      });
      // initialPage 在首帧偶发不生效（尤其 reverse / 页面重建时）：
      // 底栏 _index 已是记录页，画面却停在第 1 页。首帧后强制对齐一次。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _pc == null || !_pc!.hasClients) return;
        if (_pc!.page?.round() != pos) _pc!.jumpToPage(pos);
      });
      // 长条模式没有 PageView，滚动控制器初始停在顶部（第 1 页）。
      // 首帧后精确滚到记录页（按真实布局位置，不再用页数比例估算）；
      // 定位期间屏蔽滚动回调，避免它把进度写回 0。
      if (_settings.pageMode == ComicPageMode.strip) {
        _restoreStripPage(safeWant);
      }
      _precacheAround(pos);

      // 系列信息（上一话/下一话/第几话）后台回填：晚到不影响已显示的页面
      unawaited(navFuture.then((nav) {
        if (!mounted || nav.isEmpty) return;
        setState(() => _nav = nav);
        _maybePrecacheNextVolume();
      }));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '目录加载失败：$e';
        _loading = false;
      });
    }
  }

  void _buildSpreads(ComicPages pages, bool doublePage) {
    final n = pages.entries.length;
    if (!doublePage) {
      _spreads = <List<int>>[
        for (var i = 0; i < n; i++) <int>[i],
      ];
      return;
    }
    // 双页：第 0 页单独占一屏（封面不右移），之后两页一屏
    final out = <List<int>>[];
    var i = 0;
    if (n > 0) {
      out.add(<int>[0]);
      i = 1;
    }
    while (i < n) {
      out.add(<int>[i, if (i + 1 < n) i + 1]);
      i += 2;
    }
    _spreads = out;
  }

  int _spreadOf(int pageIndex) {
    for (var i = 0; i < _spreads.length; i++) {
      if (_spreads[i].contains(pageIndex)) return i;
    }
    return 0;
  }

  void _precacheAround(int pos) {
    final pages = _pages;
    if (pages == null || _pages == null) return;

    void precacheSpread(int s) {
      if (s < 0 || s >= _spreads.length) return;
      for (final page in _spreads[s]) {
        if (page >= pages.entries.length) continue;
        unawaited(
          precacheImage(
            CachedNetworkImageProvider(_urlFor(page), headers: _headers),
            context,
          ).catchError((_) {}),
        );
      }
    }

    // 向后：保留已看过方向的 precacheBack 页
    var need = _settings.precacheBack;
    for (var s = pos - 1; s >= 0 && need > 0; s--) {
      precacheSpread(s);
      need -= _spreads[s].length;
    }
    // 向前：预取即将阅读方向的 precacheForward 页
    need = _settings.precacheForward;
    for (var s = pos + 1; s < _spreads.length && need > 0; s++) {
      precacheSpread(s);
      need -= _spreads[s].length;
    }
    _maybePrecacheNextVolume();
  }

  /// 章节级预取：快读完本话时，后台拉下一话的前 N 页。
  /// 只在系列漫画且 volumePrecache > 0 时生效；每话只触发一次。
  void _maybePrecacheNextVolume() {
    final pages = _pages;
    final next = _nav.next;
    if (pages == null || pages.entries.isEmpty || next == null) return;
    final count = _settings.volumePrecache;
    if (count <= 0) return;
    // 剩余 ≤ 3 页时开始预取
    if (pages.entries.length - 1 - _index > 3) return;
    if (!_volumePrecached.add(next.comic.id)) return;
    final api = _api;
    if (api == null) return;
    unawaited(() async {
      try {
        final np = await api.pages(next.comic.id);
        if (!mounted || _pages == null) return;
        final q = _quality;
        for (var i = 0; i < np.entries.length && i < count; i++) {
          unawaited(
            precacheImage(
              CachedNetworkImageProvider(
                api.pageUrl(
                  next.comic.id,
                  i,
                  thresholdKB: q.thresholdKB,
                  maxWidth: q.maxWidth,
                  quality: q.quality,
                  targetKB: q.targetKB,
                ),
                headers: _headers,
              ),
              context,
            ).catchError((_) {}),
          );
        }
      } catch (_) {
        // 失败允许之后重试
        _volumePrecached.remove(next.comic.id);
      }
    }());
  }

  String _urlFor(int pageIndex) {
    final q = _quality;
    return _api!.pageUrl(
      widget.comicId,
      pageIndex,
      thresholdKB: q.thresholdKB,
      maxWidth: q.maxWidth,
      quality: q.quality,
      targetKB: q.targetKB,
    );
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _autoTimer?.cancel();
    unawaited(_flushProgress());
    _pc?.dispose();
    _stripCtrl.dispose();
    _focus.dispose();
    _keyChannel.setMethodCallHandler(null);
    // 退出阅读器：交还音量键，并把屏幕方向锁回全局竖屏
    unawaited(() async {
      try {
        await _keyChannel.invokeMethod<void>('setCapture', false);
      } catch (_) {}
    }());
    unawaited(
      SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]),
    );
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  /// 沉浸阅读：隐藏系统状态栏和导航栏。设置里可以关掉，关掉就回到 edgeToEdge。
  void _syncImmersive() {
    SystemChrome.setEnabledSystemUIMode(
      _settings.immersive
          ? SystemUiMode.immersiveSticky
          : SystemUiMode.edgeToEdge,
    );
  }

  // ---------------------------------------------------------------
  // 进度
  // ---------------------------------------------------------------

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 900), _flushProgress);
  }

  Future<void> _flushProgress() async {
    final pages = _pages;
    if (pages == null || _saving) return;
    _saving = true;
    try {
      final total = pages.entries.length;
      // 先写本地队列：离线阅读的进度不会丢，连上书库后自动补传
      await ProgressSync.instance.record(
        comicId: widget.comicId,
        title: pages.title.isNotEmpty ? pages.title : widget.title,
        kind: 'comic',
        page: _index,
        totalPages: total,
        ratio: total <= 1 ? 1 : (_index + 1) / total,
      );
      final api = _api;
      if (api != null) {
        // 不 await 网络提交：断网时别让下一次翻页卡在超时里
        unawaited(ProgressSync.instance.syncAll(api));
      }
    } catch (_) {
      // 进度保存失败不打断阅读
    } finally {
      _saving = false;
    }
  }

  void _onSpreadChanged(int pos) {
    // PageView 末尾多挂了一屏「下一话」，滑到它就等于要继续看
    if (pos >= _spreads.length) {
      _jumpNextVolume();
      return;
    }
    final pageIndex = _spreads.isEmpty
        ? 0
        : _spreads[pos.clamp(0, _spreads.length - 1)].first;
    setState(() => _index = pageIndex);
    _scheduleSave();
    _precacheAround(pos);
    // 手动翻完一页重新计时，别刚翻完又被自动翻走（自动翻页自己排下一次）
    if (!_autoTicking && _settings.autoSeconds > 0) _syncAutoTimer();
  }

  void _next() {
    // 长条模式：左右点击改成向下滚一屏
    if (_settings.pageMode == ComicPageMode.strip) {
      _stripScroll(1);
      return;
    }
    if (_spreads.isEmpty) return;
    final pos = _currentPos;
    if (pos >= _spreads.length - 1) {
      // 本话读完：有下一话就直接进，没有才提示
      if (_nav.next != null) {
        _jumpNextVolume();
        return;
      }
      _toast('已经是最后一页');
      return;
    }
    Haptics.tap();
    _pc?.nextPage(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _prev() {
    // 长条模式：左右点击改成向上滚一屏
    if (_settings.pageMode == ComicPageMode.strip) {
      _stripScroll(-1);
      return;
    }
    final pos = _currentPos;
    if (pos <= 0) {
      _toast('已经是第一页');
      return;
    }
    Haptics.tap();
    _pc?.previousPage(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  int get _currentPos {
    if (_pc == null || !_pc!.hasClients) return _spreadOf(_index);
    return _pc!.page?.round() ?? _spreadOf(_index);
  }

  /// 进度条滑杆的单位：单页/长条 = 每一页；双页 = 每一屏（spread）。
  int get _sliderSlots {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return 1;
    if (_settings.pageMode == ComicPageMode.double && _spreads.isNotEmpty) {
      return _spreads.length;
    }
    return pages.entries.length;
  }

  /// 滑杆槽位对应的 0 基页号（双页取该屏首页）。
  int _pageOfSlot(int slot) {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return 0;
    if (_settings.pageMode == ComicPageMode.double && _spreads.isNotEmpty) {
      return _spreads[slot.clamp(0, _spreads.length - 1)].first;
    }
    return slot.clamp(0, pages.entries.length - 1);
  }

  /// 当前页在滑杆上的槽位。
  int _slotOfPage(int pageIndex) {
    if (_settings.pageMode == ComicPageMode.double && _spreads.isNotEmpty) {
      return _spreadOf(pageIndex);
    }
    return pageIndex;
  }

  void _jumpToSlot(int slot) {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;
    final pageIndex = _pageOfSlot(slot);
    if (_settings.pageMode == ComicPageMode.strip) {
      // 长条：按真实布局位置精确跳（异步多帧校正，见 _stripJumpToPage）
      unawaited(_stripJumpToPage(pageIndex));
      return;
    }
    final pos = _slotOfPage(pageIndex);
    _pc?.jumpToPage(pos);
    setState(() => _index = pageIndex);
    _scheduleSave();
    _precacheAround(pos);
  }

  // ---------------------------------------------------------------
  // 设置
  // ---------------------------------------------------------------

  Future<void> _apply(ComicSettings next) async {
    final page = _index;
    // 只有「阅读方式」会改变分页结构（spread 数量），其余（亮度 / 背景 / 画质 /
    // 方向 / 自动翻页 / 沉浸）都只是换参数。以前这里无条件重建 PageController，
    // 拖亮度滑块时每帧重建一次，画面跟着闪——现在只在这两种模式互切时才重建。
    final modeChanged = next.pageMode != _settings.pageMode;

    setState(() {
      _settings = next;
      _zoomed = false;
      if (modeChanged) {
        _buildSpreads(_pages ?? ComicPages.empty, next.pageMode.isDouble);
      }
    });

    if (modeChanged && _pages != null) {
      final pos = _spreadOf(page);
      final old = _pc;
      _pc = PageController(initialPage: pos, keepPage: false);
      setState(() => _index = page);
      WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());

      // 切到长条模式：滚到当前页，别跳回开头（分次校正 + 屏蔽滚动回调）
      if (next.pageMode == ComicPageMode.strip) {
        _restoreStripPage(page);
      }
    }
    _syncImmersive();
    _syncOrientation();
    _syncVolumeCapture();
    _syncAutoTimer();
    unawaited(next.save());
  }

  // ---------------------------------------------------------------
  // 自动翻页
  // ---------------------------------------------------------------

  /// 按设置排下一次自动翻页。用一次性 Timer 而不是 periodic：
  /// periodic 会和翻页回调里的重排互相触发，实测会出现一秒钟翻好几页。
  void _syncAutoTimer() {
    _autoTimer?.cancel();
    _autoTimer = null;
    final seconds = _settings.autoSeconds;
    // 长条模式没有可靠的「下一页」概念（高度是懒加载估的），不给自动翻
    if (seconds <= 0 || _settings.pageMode == ComicPageMode.strip) return;
    _autoTimer = Timer(Duration(seconds: seconds), () {
      if (!mounted) return;
      _autoTicking = true;
      _autoAdvance();
      _autoTicking = false;
      // 这一页翻完了再排下一次；到末尾 _stopAuto 会把间隔清回 0
      if (_autoTimer != null || _settings.autoSeconds > 0) _syncAutoTimer();
    });
  }

  void _autoAdvance() {
    if (!mounted) return;
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;

    if (_settings.pageMode == ComicPageMode.strip) {
      final pos = _stripCtrl.hasClients ? _stripCtrl.position : null;
      if (pos != null && pos.pixels >= pos.maxScrollExtent - 1) {
        _stopAuto();
        return;
      }
      _stripScroll(1);
      return;
    }
    // 按 spread 推进（双页时一屏是两页，按页号 +1 会原地不动），
    // 也不用 _pc.page —— PageView 被重建时它会漂，一算就跳到末尾。
    final curPos = _spreadOf(_index);
    if (curPos >= _spreads.length - 1) {
      _stopAuto();
      return;
    }
    final nextPos = curPos + 1;
    final next = _spreads[nextPos].first;
    final pos = nextPos;
    _pc?.animateToPage(
      pos,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOut,
    );
    setState(() => _index = next);
    _scheduleSave();
  }

  /// 读到末尾自动停，并把设置里的间隔清回「关」
  void _stopAuto() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (_settings.autoSeconds == 0) return;
    final next = _settings.copyWith(autoSeconds: 0);
    setState(() => _settings = next);
    unawaited(next.save());
    _toast('已自动读到末页，自动翻页已关闭');
  }

  // ---------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: KeyboardListener(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: _buildBody()),
            if (_pages != null) ...<Widget>[
              // 亮度遮罩：盖一层黑，越暗盖得越厚（不动系统亮度，不用权限）
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _settings.dimOpacity,
                    duration: const Duration(milliseconds: 160),
                    child: const ColoredBox(color: Color(0xFF000000)),
                  ),
                ),
              ),
              _buildTapZones(),
              _buildTopBar(),
              _buildBottomBar(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 2.2,
            color: Color(0xFF8E9BD6),
          ),
        ),
      );
    }
    if (_error != null) {
      return _ErrorView(message: _error!, onRetry: _load);
    }
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) {
      return const _ErrorView(message: '这本书没有可显示的页面');
    }

    // 长条模式：竖向连续滚动，所有页一次铺开
    if (_settings.pageMode == ComicPageMode.strip) {
      return _buildStrip(pages);
    }

    final hasNext = _nav.next != null;
    return PageView.builder(
      controller: _pc,
      reverse: _settings.direction == ComicDirection.rtl,
      physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
      itemCount: _spreads.length + (hasNext ? 1 : 0),
      onPageChanged: _onSpreadChanged,
      itemBuilder: (_, i) {
        if (hasNext && i == _spreads.length) {
          return _NextVolumePage(volume: _nav.next!);
        }
        final group = _spreads[i];
        if (group.length == 1) {
          return _ZoomablePage(
            key: ValueKey<int>(group.first),
            url: _urlFor(group.first),
            headers: _headers,
            onZoomChanged: (z) {
              if (_zoomed != z) setState(() => _zoomed = z);
            },
          );
        }
        return Row(
          children: <Widget>[
            for (final p in group)
              Expanded(
                child: _ZoomablePage(
                  key: ValueKey<int>(p),
                  url: _urlFor(p),
                  headers: _headers,
                  onZoomChanged: (z) {
                    if (_zoomed != z) setState(() => _zoomed = z);
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  // ---------------------------------------------------------------
  // 长条模式：按真实布局位置跳页 / 读取当前页
  // ---------------------------------------------------------------

  void _cancelStripJump() {
    _stripJumpToken++;
    _restoringStrip = false;
  }

  /// 读取当前已构建页面相对滚动视口顶部（y=0）的上下边界。
  ///
  /// ListView.builder 只构建可视区及缓存区内的页，但已构建页的 RenderBox
  /// 给出的是**真实**高度与位置，不受懒加载估算影响。
  List<_StripBox> _stripBoxes() {
    final viewRo = _stripViewKey.currentContext?.findRenderObject();
    if (viewRo is! RenderBox || !viewRo.attached) return const <_StripBox>[];
    final originTop = viewRo.localToGlobal(Offset.zero).dy;
    final out = <_StripBox>[];
    for (final i in _stripBuilt.toList(growable: false)) {
      final ctx = _stripKeys[i]?.currentContext;
      if (ctx == null) {
        // 已经滚出构建范围被回收了，顺手清理
        _stripBuilt.remove(i);
        continue;
      }
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;
      final top = ro.localToGlobal(Offset.zero).dy - originTop;
      out.add(_StripBox(i, top, top + ro.size.height));
    }
    return out;
  }

  /// 视口顶部（坐标 [y]）当前压在哪一页。找不到精确覆盖时取最近的下方页。
  int? _stripPageAtTop(double y, List<_StripBox> boxes) {
    if (boxes.isEmpty) return null;
    int? below;
    var belowTop = double.infinity;
    for (final b in boxes) {
      if (b.top <= y + 0.5 && b.bottom > y + 0.5) return b.index;
      if (b.top > y && b.top < belowTop) {
        below = b.index;
        belowTop = b.top;
      }
    }
    if (below != null) return below;
    var best = boxes.first;
    for (final b in boxes) {
      if (b.bottom > best.bottom) best = b;
    }
    return best.index;
  }

  /// 长条模式：精确跳到某一页，并把这一页顶部对齐视口顶部。
  ///
  /// 页高随图片比例变化、又是懒加载，旧的「页数比例 × maxScrollExtent」完全不准
  /// （实测拖到中间会直接跳到倒数几页）。这里：已构建的页面直接量 RenderBox
  /// 位置，未构建时用当前可见区的页高步进逼近，目标页构建后按真实位置对齐；
  /// 最后短暂守候，抵消相邻页图片加载引起的高度变化。全程屏蔽滚动回调。
  Future<void> _stripJumpToPage(int page) async {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;
    final total = pages.entries.length;
    final target = page.clamp(0, total - 1);
    final token = ++_stripJumpToken;
    _restoringStrip = true;
    if (mounted && _index != target) setState(() => _index = target);

    bool alive() => mounted && token == _stripJumpToken && _pages != null;

    // 等 ListView 挂上并完成首帧布局（刚切换阅读方式 / 首次加载时）
    for (var i = 0; i < 20; i++) {
      if (_stripCtrl.hasClients && _stripBoxes().isNotEmpty) break;
      await WidgetsBinding.instance.endOfFrame;
      if (!alive()) return;
    }
    if (!alive()) return;
    if (!_stripCtrl.hasClients) {
      _restoringStrip = false;
      return;
    }

    double? offsetAt;
    int? pageAt;
    for (var iter = 0; iter < 16; iter++) {
      if (!alive()) return;
      final pos = _stripCtrl.position;
      final boxes = _stripBoxes();
      if (boxes.isEmpty) {
        await WidgetsBinding.instance.endOfFrame;
        continue;
      }
      _StripBox? tb;
      for (final b in boxes) {
        if (b.index == target) {
          tb = b;
          break;
        }
      }
      if (tb != null) {
        // 目标页已构建：按它顶部与视口顶部的真实偏差对齐
        final delta = tb.top;
        if (delta.abs() <= 0.5) break;
        final next = (pos.pixels + delta).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if ((next - pos.pixels).abs() <= 0.5) break;
        _stripCtrl.jumpTo(next);
      } else {
        // 目标页还没构建：用当前视口所在页 + 局部页高估算要滚多少
        final cur = _stripPageAtTop(0, boxes) ?? 0;
        if (cur == target) break;
        final hs = <double>[
          for (final b in boxes)
            if (b.bottom - b.top > 1) b.bottom - b.top,
        ]..sort();
        var avg = hs.isEmpty ? 400.0 : hs[hs.length ~/ 2];
        // 有两次落点后用「偏移差 / 页差」作步长，页高不一致时也能收敛
        if (offsetAt != null && pageAt != null && cur != pageAt) {
          final slope = (pos.pixels - offsetAt) / (cur - pageAt);
          if (slope.isFinite && slope > 1) avg = slope;
        }
        offsetAt = pos.pixels;
        pageAt = cur;
        final next = (pos.pixels + (target - cur) * avg).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if ((next - pos.pixels).abs() <= 0.5) break;
        _stripCtrl.jumpTo(next);
      }
      // 等新区域完成布局、构建出目标附近的页
      await WidgetsBinding.instance.endOfFrame;
      if (!alive()) return;
      await WidgetsBinding.instance.endOfFrame;
    }

    // 落点守候：上一页/目标页的图片加载后页高会变，把目标页挤离顶部，这里持续拉回；
    // 连续多次稳定，或用户触摸（Listener 取消令牌）就停。
    var stable = 0;
    for (var i = 0; i < 30; i++) {
      if (!alive()) return;
      final boxes = _stripBoxes();
      _StripBox? tb;
      for (final b in boxes) {
        if (b.index == target) {
          tb = b;
          break;
        }
      }
      if (tb == null) break;
      final pos = _stripCtrl.position;
      final delta = tb.top;
      if (delta.abs() > 1) {
        final next = (pos.pixels + delta).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if ((next - pos.pixels).abs() > 0.5) {
          stable = 0;
          _stripCtrl.jumpTo(next);
          await WidgetsBinding.instance.endOfFrame;
          continue;
        }
      }
      stable++;
      if (stable >= 6) break;
      await Future<void>.delayed(const Duration(milliseconds: 90));
    }

    if (!alive()) return;
    _restoringStrip = false;
    // 以最终实际画面为准同步底栏页码：滚到底取最后一页（末页可能顶不到视口顶）
    final pos = _stripCtrl.position;
    final atEnd = pos.pixels > 0 && pos.extentAfter <= 1;
    final topPage = _stripPageAtTop(0, _stripBoxes());
    final finalPage = atEnd ? total - 1 : (topPage ?? target);
    if (mounted && finalPage != _index) {
      setState(() => _index = finalPage);
      _scheduleSave();
    }
    _maybePrecacheNextVolume();
  }

  /// 长条模式：滚到记录页（打开 / 切到长条时调用）。
  void _restoreStripPage(int page) {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;
    unawaited(_stripJumpToPage(page.clamp(0, pages.entries.length - 1)));
  }

  /// 长条模式滚动回调：按实际布局判断当前页，更新进度
  void _onStripScroll() {
    // 程序化跳页期间屏蔽，避免中间落点把进度写乱
    if (_restoringStrip) return;
    if (!_stripCtrl.hasClients) return;
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;
    final total = pages.entries.length;
    final position = _stripCtrl.position;
    if (position.maxScrollExtent <= 0) return;
    final boxes = _stripBoxes();
    if (boxes.isEmpty) return;
    final atEnd = position.pixels > 0 && position.extentAfter <= 1;
    // 滚到底还继续往上拉：进下一话
    if (atEnd && _nav.next != null) {
      _jumpNextVolume();
      return;
    }
    final page = atEnd ? total - 1 : (_stripPageAtTop(0, boxes) ?? _index);
    if (page == _index) return;
    setState(() => _index = page);
    _scheduleSave();
    _maybePrecacheNextVolume();
  }

  /// 长条模式左右点击时的滚动：向下/向上滚一屏
  void _stripScroll(int dir) {
    if (!_stripCtrl.hasClients) return;
    _cancelStripJump();
    final position = _stripCtrl.position;
    final delta = dir * MediaQuery.of(context).size.height * 0.85;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < 1) {
      if (dir > 0 && _nav.next != null) {
        _jumpNextVolume();
        return;
      }
      _toast(dir > 0 ? '已经是最后一页' : '已经是第一页');
      return;
    }
    _stripCtrl.jumpTo(target);
    // jumpTo 的通知在布局前触发，等这一帧布局完再按真实位置算页码
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onStripScroll();
    });
  }

  /// 长条模式：一整条竖向长图，滚到底就是下一话。
  ///
  /// 用 ListView.builder 懒加载，滚到哪加载到哪；当前页由 [_stripBoxes]
  /// 读已构建页的真实位置得出。
  Widget _buildStrip(ComicPages pages) {
    return Listener(
      // 用户一触摸就放弃程序化跳页，把控制权交还手势
      onPointerDown: (_) {
        if (_restoringStrip) {
          _cancelStripJump();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onStripScroll();
          });
        }
      },
      child: ListView.builder(
        key: _stripViewKey,
        controller: _stripCtrl,
        padding: EdgeInsets.zero,
        itemCount: pages.entries.length,
        itemBuilder: (_, i) {
          _stripBuilt.add(i);
          final key = _stripKeys.putIfAbsent(i, () => GlobalKey());
          return KeyedSubtree(
            key: key,
            child: _StripPage(
              key: ValueKey<int>(i),
              url: _urlFor(i),
              headers: _headers,
              onZoomChanged: (z) {
                if (_zoomed != z) setState(() => _zoomed = z);
              },
            ),
          );
        },
      ),
    );
  }

  /// 三区点击。方向会跟着「翻页方向」镜像：右→左阅读时，下一页在左侧。
  ///
  /// 关键：行为必须是 [HitTestBehavior.translucent]，不能用 opaque。
  /// 这三个 zone 是盖在 [_buildBody] 之上的兄弟节点，opaque 会把整块屏幕的
  /// 指针事件全吃掉，下层的 ListView（长条模式）和 PageView 根本收不到拖动
  /// —— 表现就是「长条模式怎么拖都不动」。translucent 让点击仍归这里，
  /// 同时把指针继续传给下面的滚动视图，轻点 / 拖动由手势竞技场自己分胜负。
  Widget _buildTapZones() {
    final rtl = _settings.direction == ComicDirection.rtl;
    final prevZone = rtl ? Alignment.centerRight : Alignment.centerLeft;
    final nextZone = rtl ? Alignment.centerLeft : Alignment.centerRight;

    Widget zone(Alignment a, double widthFactor, VoidCallback? onTap) => Align(
      alignment: a,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        heightFactor: 1,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: onTap,
        ),
      ),
    );

    return Stack(
      children: <Widget>[
        zone(prevZone, 0.29, _prev),
        zone(nextZone, 0.29, _next),
        // 中间 42%：轻点收起/展开工具栏
        zone(Alignment.center, 0.42, () => setState(() => _bars = !_bars)),
      ],
    );
  }

  Widget _buildTopBar() {
    final pages = _pages;
    if (pages == null) return const SizedBox.shrink();
    // 系列漫画顶栏显示「第 N 话」（原型 P8 的「雨夜行记 · 第 24 话」）。
    // 页码不再写在这里 —— 底部工具条第一行已经有了，两处都写反而显得乱。
    final subText = _nav.hasSeries && _nav.currentIndex >= 0
        ? '第 ${_nav.currentIndex + 1} 话'
        : (_nav.hasSeries ? '${_nav.volumes.length} 话' : '');
    final chapterText = pages.isNovel ? _chapterLabel(pages) : '';

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      left: 0,
      right: 0,
      top: _bars ? 0 : -110,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xF20E1014), Color(0x000E1014)],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
            child: Row(
              children: <Widget>[
                _TapIcon(
                  icon: Icons.arrow_back_ios_new_rounded,
                  size: 19,
                  onTap: () => context.pop(),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        chapterText.isNotEmpty
                            ? '${pages.title} · $chapterText'
                            : pages.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      if (subText.isNotEmpty)
                        Text(
                          subText,
                          style: const TextStyle(
                            color: Color(0x99FFFFFF),
                            fontSize: 10.5,
                          ),
                        ),
                    ],
                  ),
                ),
                // 目录：系列漫画才有一话一话可跳，单本翻页就够了
                if (_nav.hasSeries)
                  _TapIcon(
                    icon: Icons.format_list_bulleted_rounded,
                    size: 20,
                    onTap: _openToc,
                  ),
                const SizedBox(width: 14),
                _TapIcon(
                  icon: _currentBookmark != null
                      ? Icons.bookmarks_rounded
                      : Icons.bookmarks_outlined,
                  size: 20,
                  onTap: _openBookmarks,
                ),
                const SizedBox(width: 14),
                _TapIcon(
                  icon: Icons.tune_rounded,
                  size: 20,
                  onTap: _openSettings,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _chapterLabel(ComicPages pages) {
    final e = _index < pages.entries.length ? pages.entries[_index] : null;
    return e?.label ?? '';
  }

  Widget _buildBottomBar() {
    final pages = _pages;
    if (pages == null) return const SizedBox.shrink();
    final total = pages.entries.length;
    // 滑杆单位：单页/长条 = 页；双页 = 一屏（spread）。
    // 双页若仍按页号做滑杆，拖到一屏的第二页后落地会弹回上一页（定位不准）。
    final slots = _sliderSlots;
    final maxIndex = (slots - 1).clamp(1, 1 << 30).toDouble();
    final baseSlot = _slotOfPage(_index);
    // 拖滑杆时先只改页码预览，松手才真的跳页——否则每挪一格就跳一次，
    // 图片来不及加载，手感像被拽着走。
    final shown = (_slideValue ?? baseSlot.toDouble()).clamp(0.0, maxIndex);
    final shownPage = _pageOfSlot(shown.round());

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      left: 0,
      right: 0,
      bottom: _bars ? 0 : -150,
      // 底栏只剩一条：页码压在滑杆两端。用悬浮毛玻璃条承载，
      // 贴底的整条渐变只在最下面几像素变黑，白字压在亮封面上照样看不清。
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                decoration: BoxDecoration(
                  color: const Color(0xC20F1116),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0x1FFFFFFF)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    // 系列漫画：上一话/下一话做成两端小图标，只在存在时才占位，
                    // 没有的那一侧完全不渲染，滑杆恢复整条宽度（不留空白）
                    if (_nav.previous != null)
                      Semantics(
                        button: true,
                        label: '上一话',
                        child: _TapIcon(
                          icon: Icons.chevron_left,
                          size: 20,
                          onTap: () => _gotoVolume(_nav.previous!),
                        ),
                      ),
                    Expanded(
                      child: Row(
                        children: <Widget>[
                          // 左当前页 / 右总页，数字用等宽字形，翻页时不会左右抖
                          SizedBox(
                            width: 34,
                            child: Text(
                              '${shownPage + 1}',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                color: Color(0xF2FFFFFF),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                fontFeatures: <ui.FontFeature>[
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: SizedBox(
                              height: 26,
                              child: SliderTheme(
                                data: SliderThemeData(
                                  trackHeight: 3.5,
                                  activeTrackColor: const Color(0xFF8E9BD6),
                                  inactiveTrackColor: Colors.white.withValues(
                                    alpha: 0.2,
                                  ),
                                  thumbColor: Colors.white,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 5.5,
                                  ),
                                  overlayShape: SliderComponentShape.noOverlay,
                                ),
                                child: Slider(
                                  min: 0,
                                  max: maxIndex,
                                  value: shown,
                                  onChanged: (v) =>
                                      setState(() => _slideValue = v),
                                  onChangeEnd: (v) {
                                    setState(() => _slideValue = null);
                                    _jumpToSlot(v.round());
                                    // 手动定为别的位置后重新计时，别刚定位就被自动翻走
                                    _syncAutoTimer();
                                  },
                                ),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 34,
                            child: Text(
                              '$total',
                              textAlign: TextAlign.left,
                              style: const TextStyle(
                                color: Color(0x8CFFFFFF),
                                fontSize: 11.5,
                                fontFeatures: <ui.FontFeature>[
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_nav.next != null)
                      Semantics(
                        button: true,
                        label: '下一话',
                        child: _TapIcon(
                          icon: Icons.chevron_right,
                          size: 20,
                          onTap: () => _gotoVolume(_nav.next!),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // 交互
  // ---------------------------------------------------------------

  /// 读到本话最后一屏还继续翻/拉 → 自动进下一话。
  Future<void> _jumpNextVolume() async {
    final next = _nav.next;
    if (next == null || _jumpingVolume) return;
    _jumpingVolume = true;
    _toast('下一话：${next.label.isEmpty ? next.title : next.label}');
    await _gotoVolume(next);
  }

  /// 跳到系列里的相邻一话（上一话 / 下一话）。
  ///
  /// 换的是整本书，所以要重建页面数据；进度按各卷自己的记录走。
  Future<void> _gotoVolume(SeriesVolume volume) async {
    final comicId = volume.comic.id;
    if (comicId == widget.comicId) return;
    await _flushProgress();
    if (!mounted) return;
    context.pushReplacement(
      '/read/${Uri.encodeComponent(comicId)}'
      '?title=${Uri.encodeComponent(volume.title)}',
    );
  }

  /// 目录：列出这个系列的全部话（卷），点一条直接切过去。
  ///
  /// 只有系列漫画才需要目录 —— 单本漫画的目录就是页序本身，
  /// 跟滑动条重复，工具栏里已经不给这个按钮了。
  void _openToc() {
    if (!_nav.hasSeries) return;
    final volumes = _nav.volumes;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _Sheet(
        title: '目录 · ${volumes.length} 话',
        subtitle: _nav.seriesTitle,
        heightFactor: 0.7,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: volumes.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, color: Color(0x14222833)),
          itemBuilder: (_, i) {
            final v = volumes[i];
            final current = v.comic.id == widget.comicId;
            final pages = v.comic.pageCount ?? 0;
            return InkWell(
              onTap: () {
                Navigator.of(context).pop();
                if (!current) _gotoVolume(v);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        v.label.isEmpty ? '第 ${i + 1} 话' : v.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: current
                              ? const Color(0xFF8E9BD6)
                              : const Color(0xFF1B1F27),
                          fontWeight: current
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (pages > 0)
                      Text(
                        '$pages 页',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF9AA1AD),
                        ),
                      ),
                    const SizedBox(width: 8),
                    Text(
                      current
                          ? '当前'
                          : (v.comic.progress > 0.001
                                ? '${(v.comic.progress * 100).round()}%'
                                : ''),
                      style: TextStyle(
                        fontSize: 11,
                        color: current
                            ? const Color(0xFF8E9BD6)
                            : const Color(0xFF9AA1AD),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 阅读方式：单页 / 双页 / 长条。
  ///
  /// 原来的「双页」按钮只是单双切换，现在多了一种竖向长条，所以改成弹层选。
  void _openPageMode() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _Sheet(
        title: '阅读方式',
        subtitle: '长条模式竖向连续滚动，适合长图漫画',
        child: Column(
          children: <Widget>[
            for (final m in ComicPageMode.values)
              InkWell(
                onTap: () {
                  Navigator.of(context).pop();
                  _apply(
                    _settings.copyWith(pageMode: m, doublePage: m.isDouble),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: Color(0x14222833)),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          m.label,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: _settings.pageMode == m
                                ? const Color(0xFF8E9BD6)
                                : const Color(0xFF1B1F27),
                            fontWeight: _settings.pageMode == m
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (_settings.pageMode == m)
                        const Icon(
                          Icons.check_rounded,
                          size: 18,
                          color: Color(0xFF8E9BD6),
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

  void _openQuality() {
    const subtitle = '四档预设 · 触发阈值 64KB · 站点关闭压缩时返回原图';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _Sheet(
        title: '画质档位',
        subtitle: subtitle,
        child: Column(
          children: <Widget>[
            for (final q in ComicQuality.values)
              InkWell(
                onTap: () {
                  Navigator.of(context).pop();
                  _apply(_settings.copyWith(quality: q));
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: Color(0x14222833)),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              q.label,
                              style: const TextStyle(
                                fontSize: 13.5,
                                color: Color(0xFF1B1F27),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${q.desc} · ${q.queryLabel}',
                              style: const TextStyle(
                                fontSize: 10.5,
                                height: 1.35,
                                color: Color(0xFF9AA1AD),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_settings.quality == q)
                        const Icon(
                          Icons.check_rounded,
                          size: 18,
                          color: Color(0xFF4F46E5),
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

  /// 统一设置面板：亮度、背景、自动翻页、沉浸阅读都在这里，
  /// 阅读方式 / 画质 / 方向仍走各自的次级弹层（选项里有参数说明）。
  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _Sheet(
        title: '阅读设置',
        subtitle: '只作用于漫画阅读器，与小说阅读设置互不影响',
        child: StatefulBuilder(
          builder: (ctx, setSheet) {
            void apply(ComicSettings next) {
              _apply(next);
              setSheet(() {});
            }

            const ink = Color(0xFF1B1F27);
            const sub = Color(0xFF6B7280);
            const line = Color(0xFFE9ECF2);

            Widget sectionTitle(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 7),
              child: Text(
                text,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: sub,
                  letterSpacing: 0.4,
                ),
              ),
            );

            /// 分段选择器：白块跟着选中项走，比一列 radiobutton 省一半高度
            Widget choices(
              List<String> labels,
              int selected,
              ValueChanged<int> onPick,
            ) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F5F9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: <Widget>[
                    for (var i = 0; i < labels.length; i++)
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onPick(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 130),
                            height: 30,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: i == selected
                                  ? Colors.white
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: i == selected
                                  ? const <BoxShadow>[
                                      BoxShadow(
                                        color: Color(0x14000000),
                                        blurRadius: 5,
                                        offset: Offset(0, 1),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Text(
                              labels[i],
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: i == selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: i == selected ? ink : sub,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );

            Widget link(String label, String value, VoidCallback onTap) =>
                InkWell(
                  onTap: () {
                    onTap();
                    setSheet(() {});
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            label,
                            style: const TextStyle(fontSize: 13.5, color: ink),
                          ),
                        ),
                        Text(
                          value,
                          style: const TextStyle(fontSize: 12, color: sub),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: Color(0xFFB6BCC7),
                        ),
                      ],
                    ),
                  ),
                );

            const autoOptions = <int>[0, 5, 10, 20];
            final autoIndex = autoOptions
                .indexOf(_settings.autoSeconds)
                .clamp(0, 3);

            return SingleChildScrollView(
              // 加上系统导航栏的高度，不然最后一行「沉浸阅读」会被手势条压住
              padding: EdgeInsets.only(
                bottom: 14 + MediaQuery.viewPaddingOf(ctx).bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  sectionTitle('亮度'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 16, 0),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: SliderTheme(
                            data: SliderThemeData(
                              trackHeight: 3,
                              activeTrackColor: const Color(0xFF8E9BD6),
                              inactiveTrackColor: line,
                              thumbColor: Colors.white,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 8,
                              ),
                              overlayShape: SliderComponentShape.noOverlay,
                            ),
                            child: Slider(
                              min: 0.45,
                              max: 1,
                              value: _settings.brightness,
                              onChanged: (v) =>
                                  apply(_settings.copyWith(brightness: v)),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 42,
                          child: Text(
                            '${(_settings.brightness * 100).round()}%',
                            textAlign: TextAlign.right,
                            style: const TextStyle(fontSize: 12, color: sub),
                          ),
                        ),
                      ],
                    ),
                  ),
                  sectionTitle('背景'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: <Widget>[
                        for (final b in ComicBackdrop.values)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => apply(_settings.copyWith(backdrop: b)),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 14),
                              child: Column(
                                children: <Widget>[
                                  Container(
                                    width: 54,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: b.color,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: _settings.backdrop == b
                                            ? const Color(0xFF4F46E5)
                                            : line,
                                        width: _settings.backdrop == b ? 2 : 1,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    b.label,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: _settings.backdrop == b
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: _settings.backdrop == b
                                          ? ink
                                          : sub,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  sectionTitle('自动翻页'),
                  choices(
                    const <String>['关', '5 秒', '10 秒', '20 秒'],
                    autoIndex,
                    (i) {
                      // 长条模式下滑动的总高度是估出来的（图片懒加载），
                      // 定时滚一屏会一下滑到最后一页，所以这里直接不给开
                      if (autoOptions[i] > 0 &&
                          _settings.pageMode == ComicPageMode.strip) {
                        _toast('长条模式请手动滚动，自动翻页只在单页 / 双页可用');
                        return;
                      }
                      apply(_settings.copyWith(autoSeconds: autoOptions[i]));
                    },
                  ),
                  sectionTitle('其他'),
                  link('阅读方式', _settings.pageMode.label, _openPageMode),
                  Container(
                    height: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    color: line,
                  ),
                  link('画质', _settings.quality.label, _openQuality),
                  Container(
                    height: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    color: line,
                  ),
                  link(
                    '翻页方向',
                    _settings.direction.label,
                    () => _apply(
                      _settings.copyWith(
                        direction: _settings.direction == ComicDirection.rtl
                            ? ComicDirection.ltr
                            : ComicDirection.rtl,
                      ),
                    ),
                  ),
                  sectionTitle('屏幕方向'),
                  choices(
                    const <String>['竖屏', '横屏', '自动旋转'],
                    _settings.orientation.index,
                    (i) => apply(
                      _settings.copyWith(
                        orientation: ComicOrientation.values[i],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 10, 0),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: const <Widget>[
                              Text(
                                '音量键翻页',
                                style: TextStyle(fontSize: 13.5, color: ink),
                              ),
                              SizedBox(height: 2),
                              Text(
                                '音量下 = 下一页，音量上 = 上一页（仅阅读器内接管）',
                                style: TextStyle(fontSize: 10.5, color: sub),
                              ),
                            ],
                          ),
                        ),
                        UiSwitch(
                          value: _settings.volumeKeys,
                          onChanged: (v) =>
                              apply(_settings.copyWith(volumeKeys: v)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 10, 0),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: const <Widget>[
                              Text(
                                '沉浸阅读',
                                style: TextStyle(fontSize: 13.5, color: ink),
                              ),
                              SizedBox(height: 2),
                              Text(
                                '隐藏状态栏与导航栏，全屏看图',
                                style: TextStyle(fontSize: 10.5, color: sub),
                              ),
                            ],
                          ),
                        ),
                        UiSwitch(
                          value: _settings.immersive,
                          onChanged: (v) =>
                              apply(_settings.copyWith(immersive: v)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // 书签 / 笔记
  // ---------------------------------------------------------------

  /// 跳到指定 0 基页号（书签跳转用）：单页 / 双页走 PageView，长条走真实布局定位
  void _gotoPageIndex(int page) {
    final pages = _pages;
    if (pages == null || pages.entries.isEmpty) return;
    final target = page.clamp(0, pages.entries.length - 1);
    Haptics.tap();
    if (_settings.pageMode == ComicPageMode.strip) {
      unawaited(_stripJumpToPage(target));
      _scheduleSave();
      return;
    }
    final pos = _spreadOf(target);
    _pc?.jumpToPage(pos);
    setState(() => _index = _spreads.isEmpty ? target : _spreads[pos].first);
    _scheduleSave();
    _precacheAround(pos);
  }

  Future<({String name, String note})?> _editBookmarkDialog({
    required String title,
    required String initialName,
    String initialNote = '',
  }) async {
    final nameCtrl = TextEditingController(text: initialName);
    final noteCtrl = TextEditingController(text: initialNote);
    final result = await showDialog<({String name, String note})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: nameCtrl,
              maxLength: 40,
              decoration: const InputDecoration(
                labelText: '书签名称',
                counterText: '',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: noteCtrl,
              maxLines: 3,
              minLines: 1,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: '笔记（可选）',
                counterText: '',
              ),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(
              ctx,
            ).pop((name: nameCtrl.text.trim(), note: noteCtrl.text.trim())),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    noteCtrl.dispose();
    return result;
  }

  /// 给当前页加书签（弹窗可写名称和笔记）；本页已有就移除
  Future<void> _toggleCurrentBookmark() async {
    final api = _api;
    final pages = _pages;
    if (api == null || pages == null) return;
    final existing = _currentBookmark;
    try {
      if (existing != null) {
        await api.deleteBookmark(widget.comicId, existing.id);
        if (!mounted) return;
        Haptics.medium();
        setState(() {
          _bookmarks = _bookmarks
              .where((b) => b.id != existing.id)
              .toList(growable: false);
        });
        _toast('已移除本页书签');
        return;
      }
      final total = pages.entries.length;
      final entry = _index < pages.entries.length
          ? pages.entries[_index]
          : null;
      final defaultName = (entry != null && entry.label.isNotEmpty)
          ? entry.label
          : '第 ${_index + 1} 页';
      final draft = await _editBookmarkDialog(
        title: '添加书签',
        initialName: defaultName,
      );
      if (draft == null || !mounted) return;
      final saved = await api.upsertBookmark(
        widget.comicId,
        pageIndex: _index,
        positionRatio: total <= 1 ? 0 : _index / (total - 1),
        chapterTitle: pages.title,
        name: draft.name.isEmpty ? defaultName : draft.name,
        note: draft.note,
      );
      if (!mounted) return;
      Haptics.medium();
      if (saved == null) {
        await _loadBookmarks();
        if (mounted) _toast('已添加书签');
        return;
      }
      setState(() {
        _bookmarks = <ReadingBookmark>[
          ..._bookmarks.where((b) => b.id != saved.id && b.index != _index),
          saved,
        ]..sort((a, b) => a.index.compareTo(b.index));
      });
      _toast('已添加书签 · 第 ${_index + 1} 页');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _editBookmark(ReadingBookmark b) async {
    final api = _api;
    if (api == null) return;
    final fallback = '第 ${b.index + 1} 页';
    final draft = await _editBookmarkDialog(
      title: '编辑书签',
      initialName: b.name.isNotEmpty ? b.name : fallback,
      initialNote: b.note,
    );
    if (draft == null || !mounted) return;
    try {
      final name = draft.name.isEmpty ? fallback : draft.name;
      final saved = await api.upsertBookmark(
        widget.comicId,
        id: b.id,
        pageIndex: b.pageIndex,
        chapterIndex: b.chapterIndex,
        positionRatio: b.positionRatio,
        chapterTitle: b.chapterTitle,
        name: name,
        note: draft.note,
      );
      if (!mounted) return;
      Haptics.medium();
      setState(() {
        final updated =
            saved ??
            ReadingBookmark(
              id: b.id,
              pageIndex: b.pageIndex,
              chapterIndex: b.chapterIndex,
              positionRatio: b.positionRatio,
              chapterTitle: b.chapterTitle,
              name: name,
              note: draft.note,
            );
        _bookmarks = _bookmarks
            .map((e) => e.id == b.id ? updated : e)
            .toList(growable: false);
      });
      _toast('书签已更新');
    } on ApiException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _deleteBookmark(ReadingBookmark b) async {
    final api = _api;
    if (api == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书签'),
        content: Text(
          '确定删除「${b.name.isNotEmpty ? b.name : '第 ${b.index + 1} 页'}」吗？',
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

  /// 书签面板：跳转 / 编辑名称与笔记 / 删除 / 给当前页加书签
  void _openBookmarks() {
    if (_pages == null) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          final current = _currentBookmark;
          return _Sheet(
            title: '书签 · ${_bookmarks.length} 个',
            subtitle: '轻点书签跳到对应页；右侧可编辑笔记或删除',
            heightFactor: 0.68,
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF4F46E5),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () async {
                        await _toggleCurrentBookmark();
                        setSheet(() {});
                      },
                      icon: Icon(
                        current != null
                            ? Icons.bookmark_remove_outlined
                            : Icons.bookmark_add_outlined,
                        size: 17,
                      ),
                      label: Text(
                        current != null
                            ? '移除本页书签（第 ${_index + 1} 页）'
                            : '给当前页加书签（第 ${_index + 1} 页）',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
                ),
                const Divider(height: 1, color: Color(0x14222833)),
                Expanded(
                  child: _bookmarks.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              '还没有书签\n读到想记住的地方，点上面的按钮加一个',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF9AA1AD),
                                height: 1.7,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: _bookmarks.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, color: Color(0x0F222833)),
                          itemBuilder: (_, i) {
                            final b = _bookmarks[i];
                            final title = b.name.isNotEmpty
                                ? b.name
                                : '第 ${b.index + 1} 页';
                            final sub = <String>[
                              if (b.chapterTitle.isNotEmpty) b.chapterTitle,
                              if (b.note.isNotEmpty) b.note,
                            ].join(' · ');
                            return InkWell(
                              onTap: () {
                                Navigator.of(context).pop();
                                _gotoPageIndex(b.index);
                              },
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
                                child: Row(
                                  children: <Widget>[
                                    const Icon(
                                      Icons.bookmark_rounded,
                                      size: 17,
                                      color: Color(0xFFD9443F),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13,
                                              color: Color(0xFF1B1F27),
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '第 ${b.index + 1} 页${sub.isEmpty ? '' : ' · $sub'}',
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF6B7280),
                                              height: 1.4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '编辑',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () async {
                                        await _editBookmark(b);
                                        setSheet(() {});
                                      },
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 17,
                                        color: Color(0xFF6B7280),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '删除',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () async {
                                        await _deleteBookmark(b);
                                        setSheet(() {});
                                      },
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 17,
                                        color: Color(0xFFD9455F),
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
          );
        },
      ),
    );
  }

  void _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return;
    final k = e.logicalKey;
    final rtl = _settings.direction == ComicDirection.rtl;
    if (k == LogicalKeyboardKey.arrowLeft) {
      rtl ? _next() : _prev();
    } else if (k == LogicalKeyboardKey.arrowRight) {
      rtl ? _prev() : _next();
    } else if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.pageDown) {
      _next();
    } else if (k == LogicalKeyboardKey.pageUp) {
      _prev();
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text, style: const TextStyle(fontSize: 13)),
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xE61B1F27),
          duration: const Duration(milliseconds: 1600),
        ),
      );
  }
}

// ================================================================
// 单页 + 双指缩放
// ================================================================

/// 长条模式里的一页：按图片原始比例竖向铺满宽度。
///
/// 和 [_ZoomablePage] 的区别是不做缩放 —— 长条本来就是无限往下拉的，
/// 缩放会和滚动打架。
class _StripPage extends StatelessWidget {
  const _StripPage({
    super.key,
    required this.url,
    required this.headers,
    required this.onZoomChanged,
  });

  final String url;
  final Map<String, String> headers;
  final ValueChanged<bool> onZoomChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _OfflineAwareImage(
          url: url,
          headers: headers,
          fit: BoxFit.fitWidth,
          placeholder: (_, _) => const SizedBox(
            height: 220,
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Color(0x44FFFFFF),
                ),
              ),
            ),
          ),
          errorWidget: (_, _, _) => const SizedBox(
            height: 220,
            child: Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: Color(0x55FFFFFF),
                size: 28,
              ),
            ),
          ),
        ),
        const SizedBox(height: 2),
      ],
    );
  }
}

class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage({
    super.key,
    required this.url,
    required this.headers,
    required this.onZoomChanged,
  });

  final String url;
  final Map<String, String> headers;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage> {
  final TransformationController _ctrl = TransformationController();
  bool _zoomed = false;
  Offset _tapPos = Offset.zero;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_zoomed) {
      _ctrl.value = Matrix4.identity();
      setState(() => _zoomed = false);
      widget.onZoomChanged(false);
      return;
    }
    const scale = 2.4;
    final x = -_tapPos.dx * (scale - 1);
    final y = -_tapPos.dy * (scale - 1);
    _ctrl.value = Matrix4.identity()
      ..translateByDouble(x, y, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    setState(() => _zoomed = true);
    widget.onZoomChanged(true);
  }

  @override
  Widget build(BuildContext context) {
    final image = _OfflineAwareImage(
      url: widget.url,
      headers: widget.headers,
      fit: BoxFit.contain,
      fadeInDuration: const Duration(milliseconds: 120),
      placeholder: (_, _) => const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Color(0x668E9BD6),
          ),
        ),
      ),
      errorWidget: (_, _, _) => const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.broken_image_outlined,
              size: 30,
              color: Color(0x66FFFFFF),
            ),
            SizedBox(height: 8),
            Text(
              '这一页加载失败',
              style: TextStyle(fontSize: 12, color: Color(0x88FFFFFF)),
            ),
          ],
        ),
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTapDown: (d) => _tapPos = d.localPosition,
      onDoubleTap: _toggleZoom,
      onTapUp: (d) => _tapPos = d.localPosition,
      child: _zoomed
          ? InteractiveViewer(
              transformationController: _ctrl,
              minScale: 1,
              maxScale: 4,
              clipBehavior: Clip.none,
              child: SizedBox.expand(child: image),
            )
          : SizedBox.expand(child: image),
    );
  }
}

// ================================================================
// 小部件
// ================================================================

/// 网络页走 CachedNetworkImage（带 Cookie），本地已缓存的书直接读文件。
/// 两者对外表现一致，阅读器其它逻辑不用关心页来自哪里。
class _OfflineAwareImage extends StatelessWidget {
  const _OfflineAwareImage({
    required this.url,
    required this.headers,
    required this.fit,
    required this.placeholder,
    required this.errorWidget,
    this.fadeInDuration,
  });

  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  final Widget Function(BuildContext, String) placeholder;
  final Widget Function(BuildContext, String, Object?) errorWidget;
  final Duration? fadeInDuration;

  @override
  Widget build(BuildContext context) {
    if (!OfflineLibrary.instance.isLocalUri(url)) {
      return CachedNetworkImage(
        imageUrl: url,
        httpHeaders: headers,
        fit: fit,
        fadeInDuration: fadeInDuration ?? Duration.zero,
        placeholder: placeholder,
        errorWidget: errorWidget,
      );
    }
    return FutureBuilder<Uint8List?>(
      future: OfflineLibrary.instance.bytesOf(url),
      builder: (context, snap) {
        if (snap.hasData && snap.data!.isNotEmpty) {
          return Image.memory(snap.data!, fit: fit, gaplessPlayback: true);
        }
        if (snap.hasError) return errorWidget(context, url, snap.error);
        return placeholder(context, url);
      },
    );
  }
}

class _TapIcon extends StatelessWidget {
  const _TapIcon({required this.icon, required this.onTap, this.size = 20});

  final IconData icon;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(icon, size: size, color: Colors.white),
      ),
    );
  }
}

/// 底部弹层外壳。原型里所有阅读器弹层都是同一个圆角面板。
class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.title,
    required this.child,
    this.subtitle,
    this.heightFactor,
  });

  final String title;
  final String? subtitle;
  final Widget child;
  final double? heightFactor;

  @override
  Widget build(BuildContext context) {
    final panel = Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(height: 8),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFDDE1E8),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1B1F27),
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: const Text(
                    '关闭',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF9AA1AD)),
                  ),
                ),
              ],
            ),
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  subtitle!,
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.6,
                    color: Color(0xFF9AA1AD),
                  ),
                ),
              ),
            ),
          Flexible(child: child),
        ],
      ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: heightFactor == null
            ? null
            : MediaQuery.sizeOf(context).height * heightFactor!,
        child: panel,
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.menu_book_outlined,
              size: 34,
              color: Color(0x66FFFFFF),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: Color(0xB3FFFFFF),
              ),
            ),
            if (onRetry != null) ...<Widget>[
              const SizedBox(height: 16),
              TextButton(
                onPressed: onRetry,
                child: const Text(
                  '重试',
                  style: TextStyle(color: Color(0xFF8E9BD6)),
                ),
              ),
            ],
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => context.pop(),
              child: const Text(
                '返回详情',
                style: TextStyle(fontSize: 12, color: Color(0x80FFFFFF)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// PageView 末尾的「下一话」过渡屏：滑到这一屏就自动切下一话。
/// 只出现一瞬间，主要给滑动一个「到底了、正在换话」的视觉反馈。
class _NextVolumePage extends StatelessWidget {
  const _NextVolumePage({required this.volume});

  final SeriesVolume volume;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = volume.label.isEmpty ? volume.title : volume.label;
    return ColoredBox(
      color: c.bg,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.auto_stories_rounded, size: 34, color: c.accent),
            const SizedBox(height: 12),
            Text(
              '下一话',
              style: TextStyle(fontSize: 12, color: c.muted, letterSpacing: 2),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: c.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 长条模式里某一页在滚动视口坐标系中的位置（顶部 / 底部，0 = 视口顶）。
class _StripBox {
  const _StripBox(this.index, this.top, this.bottom);

  final int index;
  final double top;
  final double bottom;
}
