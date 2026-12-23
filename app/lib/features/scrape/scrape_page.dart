import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/notice_center.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// P13 刮削元数据。
///
/// 从单本详情页进入时带 [comicId]，搜索完可以逐字段挑着写回这本书；
/// 从系列详情页进入时带 [seriesId]，搜索/应用走 `/api/series/:id/*`，
/// 还能选择把元数据/标签同步到全部卷；
/// 从设置页进入时两者都没有，只能搜索预览（不能应用）。
///
/// 顶部的「刮削代理」开关读写的是站点设置 `metadataProxyEnabled`，
/// 地址则是 `metadataProxy`。开关打开但没填地址时后端会直接报
/// `metadata_proxy_not_configured`，这里提前提示一句，省得白搜一次。
class ScrapePage extends StatefulWidget {
  const ScrapePage({
    super.key,
    this.comicId,
    this.seriesId,
    this.initialTitle,
    this.initialAuthor,
  });

  final String? comicId;
  final String? seriesId;
  final String? initialTitle;
  final String? initialAuthor;

  @override
  State<ScrapePage> createState() => _ScrapePageState();
}

class _ScrapePageState extends State<ScrapePage> {
  final TextEditingController _query = TextEditingController();

  ApiClient? _api;
  bool _inited = false;

  /// 当前书（有 comicId 时才有），用于字段对比的「原值」列
  ComicDetail? _current;

  /// 当前系列（有 seriesId 时才有），用途同上
  SeriesDetail? _series;

  bool get _isSeries => widget.seriesId != null;

  List<Map<String, dynamic>> _providers = const <Map<String, dynamic>>[];

  /// 空集合 = 全部启用的源
  final Set<String> _sources = <String>{};

  List<Map<String, dynamic>> _results = const <Map<String, dynamic>>[];
  bool _searching = false;
  String? _error;

  bool _proxy = false;
  String _proxyAddr = '';
  bool _proxyFromEnv = false;
  bool _proxyBusy = false;

  bool get _isNovel {
    if (_isSeries) {
      final vols = _series?.volumes;
      if (vols == null || vols.isEmpty) return false;
      return vols.first.comic.isNovel;
    }
    return _current?.brief.isNovel ?? false;
  }

  /// 按当前书的类型过滤数据源：小说只列 novel 源，漫画只列 comic 源。
  /// 后端虽然会按 contentType 自己筛，但把 18+ 漫画源摆在小说页上很误导。
  List<Map<String, dynamic>> get _visibleProviders {
    final want = _isNovel ? 'novel' : 'comic';
    return _providers
        .where((p) {
          final ct = (p['contentType'] as String?) ?? '';
          return ct.isEmpty || ct == want;
        })
        .toList(growable: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inited) return;
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    _inited = true;
    _api = api;
    _query.text = widget.initialTitle ?? '';
    _boot();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    final api = _api;
    if (api == null) return;

    // 三件事互不依赖，各自兜底：设置拿不到不该让整页白掉
    try {
      final settings = await api.siteSettings();
      if (!mounted) return;
      final enabled = settings['metadataProxyEnabled'] == true;
      var addr = (settings['metadataProxyEffective'] as String?)?.trim() ?? '';
      if (addr.isEmpty) {
        addr = (settings['metadataProxy'] as String?)?.trim() ?? '';
      }
      final fromEnv = settings['metadataProxyFromEnv'] == true;
      setState(() {
        _proxyAddr = addr;
        _proxyFromEnv = fromEnv;
        // 地址为空时后端搜一次就 400，开关别摆出「已启用」的假象
        _proxy = enabled && (addr.isNotEmpty || fromEnv);
      });
    } on ApiException {
      // 非管理员或接口异常：保持默认（直连）
    }

    try {
      final providers = await api.metadataProviders();
      if (!mounted) return;
      setState(() {
        _providers = providers
            .where((p) => p['enabled'] != false)
            .toList(growable: false);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }

    if (widget.comicId != null) {
      try {
        final detail = await api.comic(widget.comicId!);
        if (!mounted) return;
        setState(() {
          _current = detail;
          if (_query.text.trim().isEmpty) _query.text = detail.brief.title;
        });
      } on ApiException {
        // 详情拿不到只影响对比列，不影响搜索
      }
    } else if (widget.seriesId != null) {
      try {
        final detail = await api.seriesDetail(widget.seriesId!);
        if (!mounted) return;
        setState(() {
          _series = detail;
          if (_query.text.trim().isEmpty) {
            _query.text = detail.series.title;
          }
        });
      } on ApiException {
        // 系列详情拿不到只影响对比列与类型过滤，不影响搜索
      }
    }
  }

  // ---------------------------------------------------------------- 代理开关

  Future<void> _toggleProxy(bool value) async {
    final api = _api;
    if (api == null || _proxyBusy) return;
    // 没有地址时先别打开：后端会直接 400，不如这里说清楚
    if (value && _proxyAddr.isEmpty && !_proxyFromEnv) {
      _toast('还没填代理地址，先点下面的地址行填一个');
      return;
    }
    final previous = _proxy;
    setState(() {
      _proxy = value;
      _proxyBusy = true;
    });
    try {
      await api.updateSiteSettings(<String, dynamic>{
        'metadataProxyEnabled': value,
      });
      if (!mounted) return;
      setState(() => _proxyBusy = false);
      _toast(value ? '刮削已走代理' : '刮削改为直连');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _proxy = previous;
        _proxyBusy = false;
      });
      _toast(e.message);
    }
  }

  Future<void> _editProxyAddress() async {
    final api = _api;
    if (api == null) return;
    final controller = TextEditingController(text: _proxyAddr);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('代理地址'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'http://127.0.0.1:7890',
            helperText: '支持 http:// 与 socks5://，留空表示清除',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    setState(() => _proxyBusy = true);
    try {
      await api.updateSiteSettings(<String, dynamic>{'metadataProxy': value});
      if (!mounted) return;
      setState(() {
        _proxyAddr = value;
        _proxyBusy = false;
        if (value.isEmpty) _proxy = false;
      });
      _toast(value.isEmpty ? '已清除代理地址' : '代理地址已保存');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _proxyBusy = false);
      _toast(e.message);
    }
  }

  // ---------------------------------------------------------------- 搜索

  Future<void> _search() async {
    final api = _api;
    if (api == null || _searching) return;
    final q = _query.text.trim();
    if (q.isEmpty) {
      _toast('先输入书名或作者');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _error = null;
      _results = const <Map<String, dynamic>>[];
    });
    try {
      final sources = _sources.toList(growable: false);
      final results = _isSeries
          ? await api.searchSeriesMetadata(
              widget.seriesId!,
              q,
              sources: sources,
            )
          : await api.searchMetadata(
              q,
              sources: sources,
              proxy: _proxy,
              contentType: _isNovel ? 'novel' : 'comic',
            );
      if (!mounted) return;
      setState(() {
        _results = results;
        _searching = false;
      });
      if (results.isEmpty) _toast('没有搜到结果，换个关键词或数据源试试');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _error = e.message;
      });
    }
  }

  // ---------------------------------------------------------------- 应用

  Future<void> _openApplySheet(Map<String, dynamic> result) async {
    if (_isSeries) {
      await _openSeriesApplySheet(result);
      return;
    }
    final comicId = widget.comicId;
    if (comicId == null) {
      _toast('从书籍详情页进入才能应用刮削结果');
      return;
    }
    final diffs = _buildDiffs(result);
    final picked = await showModalBottomSheet<_ApplySelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ApplySheet(
        title: (result['title'] as String?)?.trim().isNotEmpty == true
            ? result['title'] as String
            : '刮削结果',
        source: (result['source'] as String?) ?? '',
        diffs: diffs,
      ),
    );
    if (picked == null || picked.fields.isEmpty) return;
    final api = _api;
    if (api == null) return;
    try {
      await api.applyMetadata(
        comicId,
        result,
        fields: picked.fields.toList(growable: false),
      );
      if (!mounted) return;
      final name = (result['title'] as String?)?.trim().isNotEmpty == true
          ? result['title'] as String
          : '这本书';
      await NoticeCenter.add(
        title: '刮削完成',
        body: '《$name》已写入 ${picked.fields.length} 项元数据',
        kind: 'scrape',
      );
      if (!mounted) return;
      _toast('已写入 ${picked.fields.length} 项元数据');
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  /// 系列刮削应用：字段对比 + 同步选项，写回 `/api/series/:id/apply-metadata`。
  Future<void> _openSeriesApplySheet(Map<String, dynamic> result) async {
    final seriesId = widget.seriesId;
    final api = _api;
    if (seriesId == null || api == null) return;
    final diffs = _buildSeriesDiffs(result);
    if (diffs.isEmpty) {
      _toast('这条结果没有可写入的字段');
      return;
    }
    final picked = await showModalBottomSheet<_ApplySelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ApplySheet(
        title: (result['title'] as String?)?.trim().isNotEmpty == true
            ? result['title'] as String
            : '刮削结果',
        source: (result['source'] as String?) ?? '',
        diffs: diffs,
        seriesMode: true,
        defaultOffKeys: const <String>{'title'},
        seriesTitle: _series?.series.title ?? widget.initialTitle ?? '',
      ),
    );
    if (picked == null || picked.fields.isEmpty) return;
    try {
      await api.applySeriesMetadata(
        seriesId,
        result,
        fields: picked.fields.toList(growable: false),
        overwrite: true,
        syncTags: picked.syncTags,
        syncToVolumes: picked.syncToVolumes,
        syncRating: picked.syncToVolumes,
      );
      if (!mounted) return;
      final name = (_series?.series.title ?? widget.initialTitle ?? '').trim();
      final label = name.isEmpty ? '这个系列' : '系列《$name》';
      final syncNote = picked.syncToVolumes ? '，并同步到全部卷' : '';
      await NoticeCenter.add(
        title: '刮削完成',
        body: '$label已写入 ${picked.fields.length} 项元数据$syncNote',
        kind: 'scrape',
      );
      if (!mounted) return;
      _toast('已写入 ${picked.fields.length} 项元数据$syncNote');
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    }
  }

  /// 把一条结果摊成「字段 / 原值 / 新值」。只保留新值非空的字段，
  /// 原值取自 [_current]（详情接口），拿不到就当空。
  List<_FieldDiff> _buildDiffs(Map<String, dynamic> r) {
    final detail = _current;
    String s(Object? v) => v == null ? '' : v.toString().trim();

    final rows = <_FieldDiff>[
      _FieldDiff('title', '书名', s(detail?.brief.title), s(r['title'])),
      _FieldDiff('author', '作者', s(detail?.brief.author), s(r['author'])),
      _FieldDiff(
        'publisher',
        '原作 / 出版',
        s(detail?.publisher),
        s(r['publisher']),
      ),
      _FieldDiff('year', '年份', detail?.year?.toString() ?? '', s(r['year'])),
      _FieldDiff('language', '语言', '', s(r['language'])),
      _FieldDiff('genre', '类型', '', s(r['genre'])),
      _FieldDiff(
        'description',
        '简介',
        s(detail?.description),
        s(r['description']),
      ),
    ];
    return rows.where((d) => d.next.isNotEmpty).toList(growable: false);
  }

  /// 系列结果的字段对比。系列后端认的字段：title / author / publisher / year /
  /// language / genre / tags / description / cover / rating。
  List<_FieldDiff> _buildSeriesDiffs(Map<String, dynamic> r) {
    final s = _series?.series;
    String v(Object? x) => x == null ? '' : x.toString().trim();
    final genre = v(r['genre']);
    final cover = v(r['coverUrl']);
    final rating = r['externalRating'];
    final ratingMax = r['externalRatingMax'];
    final ratingSource = v(r['externalRatingSource']);
    final ratingText = rating is num
        ? '${rating.toStringAsFixed(1)}'
              '${ratingMax is num ? '/${ratingMax.toStringAsFixed(0)}' : ''}'
              '${ratingSource.isEmpty ? '' : '（$ratingSource）'}'
        : '';

    final rows = <_FieldDiff>[
      _FieldDiff('title', '系列名', v(s?.title), v(r['title'])),
      _FieldDiff('author', '作者', v(s?.author), v(r['author'])),
      _FieldDiff('publisher', '原作 / 出版', v(s?.publisher), v(r['publisher'])),
      _FieldDiff('year', '年份', '', v(r['year'])),
      _FieldDiff('language', '语言', '', v(r['language'])),
      _FieldDiff('genre', '类型', v(s?.genre), genre),
      if (genre.isNotEmpty)
        _FieldDiff(
          'tags',
          '标签',
          (s?.tags ?? const <String>[]).join('、'),
          genre,
        ),
      _FieldDiff('description', '简介', v(s?.description), v(r['description'])),
      if (cover.isNotEmpty) _FieldDiff('cover', '封面', '', '使用该封面图片'),
      if (ratingText.isNotEmpty) _FieldDiff('rating', '外部评分', '', ratingText),
    ];
    return rows.where((d) => d.next.isNotEmpty).toList(growable: false);
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Text(
          '刮削元数据',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          _searchCard(c),
          const SizedBox(height: 12),
          _proxyCard(c),
          if (_visibleProviders.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            _sourceCard(c),
          ],
          if (_error != null) ...<Widget>[
            const SizedBox(height: 12),
            _errorCard(c),
          ],
          const SizedBox(height: 16),
          if (_searching)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_results.isEmpty)
            _empty(c)
          else ...<Widget>[
            Text(
              '找到 ${_results.length} 条结果 · 按匹配度排序',
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
            const SizedBox(height: 8),
            for (final r in _results) ...<Widget>[
              _ResultCard(
                data: r,
                onTap: () => _openApplySheet(r),
                showApply: widget.comicId != null,
              ),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ),
    );
  }

  Widget _searchCard(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: UiSearchCard(
                  height: 42,
                  radius: 8,
                  fill: c.fill,
                  border: c.outer,
                  iconColor: c.sub,
                  controller: _query,
                  hint: '书名 / 作者',
                  textStyle: TextStyle(fontSize: 14, color: c.ink),
                  hintStyle: TextStyle(fontSize: 14, color: c.muted),
                  onSubmitted: (_) => _search(),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 42,
                child: FilledButton(
                  onPressed: _searching ? null : _search,
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Text(
                    _searching ? '搜索中' : '搜索',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            _isSeries
                ? '结果可以逐字段挑着写入这个系列，还可以选择把元数据/标签同步到全部卷。'
                : widget.comicId == null
                ? '当前是预览模式：从书籍详情页进入才能把结果写回书里。'
                : '结果可以逐字段挑着写入这本书，不会覆盖你没勾的字段。',
            style: TextStyle(fontSize: 11.5, height: 1.6, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _proxyCard(AppColors c) {
    final enabled = _proxy;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.vpn_lock_outlined, size: 17, color: c.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '刮削代理',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _proxyAddr.isEmpty
                          ? '未配置地址 · 直连'
                          : (_proxyFromEnv
                                ? '$_proxyAddr（来自环境变量）'
                                : _proxyAddr),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: c.sub),
                    ),
                  ],
                ),
              ),
              UiSwitch(
                value: enabled,
                onChanged: _proxyBusy ? null : _toggleProxy,
              ),
            ],
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _proxyBusy ? null : _editProxyAddress,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(40, 8, 6, 2),
              child: Row(
                children: <Widget>[
                  Text(
                    '修改代理地址',
                    style: TextStyle(fontSize: 12, color: c.accent),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 15, color: c.accent),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sourceCard(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '数据源',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const Spacer(),
              Text(
                _sources.isEmpty
                    ? '全部 ${_visibleProviders.length} 个'
                    : '已选 ${_sources.length} 个',
                style: TextStyle(fontSize: 11.5, color: c.sub),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: <Widget>[
              _sourceChip(c, id: '', label: '全部'),
              for (final p in _visibleProviders)
                _sourceChip(
                  c,
                  id: (p['id'] as String?) ?? '',
                  label:
                      (p['displayName'] as String?) ??
                      (p['id'] as String?) ??
                      '未知',
                  adult: p['adult'] == true,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sourceChip(
    AppColors c, {
    required String id,
    required String label,
    bool adult = false,
  }) {
    final on = id.isEmpty ? _sources.isEmpty : _sources.contains(id);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        setState(() {
          if (id.isEmpty) {
            _sources.clear();
          } else if (_sources.contains(id)) {
            _sources.remove(id);
          } else {
            _sources.add(id);
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: on ? c.accent.withValues(alpha: 0.1) : c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: on ? c.accent.withValues(alpha: 0.5) : c.outer,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (adult) ...<Widget>[
              Text(
                '18+',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: on ? c.accent : c.muted,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                color: on ? c.accent : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorCard(AppColors c) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x33E5484D)),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.error_outline, size: 16, color: Color(0xFFE5484D)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(fontSize: 12, height: 1.6, color: c.text2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(AppColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: <Widget>[
          Icon(Icons.travel_explore_outlined, size: 40, color: c.muted),
          const SizedBox(height: 12),
          Text(
            '输入书名后搜索，从 AniList / Bangumi 等数据源补全元数据',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, height: 1.7, color: c.sub),
          ),
        ],
      ),
    );
  }
}

/// 一条字段对比：`key` 是后端认的字段名。
class _FieldDiff {
  const _FieldDiff(this.key, this.label, this.prev, this.next);

  final String key;
  final String label;
  final String prev;
  final String next;

  bool get changed => prev != next;
}

/// 刮削结果卡：封面 + 标题 + 作者/出版/年份 + 来源徽章 + 匹配度。
class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.data,
    required this.onTap,
    required this.showApply,
  });

  final Map<String, dynamic> data;
  final VoidCallback onTap;
  final bool showApply;

  String _s(String key) => (data[key] as String?)?.trim() ?? '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final cover = _s('coverUrl');
    final title = _s('title').isEmpty ? '未命名' : _s('title');
    final author = _s('author');
    final publisher = _s('publisher');
    final year = data['year']?.toString() ?? '';
    final source = _s('source');
    final score = data['score'];

    final meta = <String>[
      if (author.isNotEmpty) author,
      if (publisher.isNotEmpty) publisher,
      if (year.isNotEmpty) year,
    ].join(' · ');

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.line),
          boxShadow: c.cardShadow,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 56,
                height: 80,
                child: cover.isEmpty
                    ? Container(
                        color: c.line.withValues(alpha: 0.5),
                        child: Icon(
                          Icons.image_not_supported_outlined,
                          size: 18,
                          color: c.muted,
                        ),
                      )
                    : CachedNetworkImage(
                        imageUrl: cover,
                        fit: BoxFit.cover,
                        placeholder: (_, _) =>
                            Container(color: c.line.withValues(alpha: 0.4)),
                        errorWidget: (_, _, _) => Container(
                          color: c.line.withValues(alpha: 0.5),
                          child: Icon(
                            Icons.broken_image_outlined,
                            size: 18,
                            color: c.muted,
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      color: c.ink,
                    ),
                  ),
                  if (meta.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: c.sub),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      if (source.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: c.accent.withValues(alpha: 0.09),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            source,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              color: c.accent,
                            ),
                          ),
                        ),
                      if (score is num) ...<Widget>[
                        const SizedBox(width: 6),
                        Text(
                          '匹配 ${score.round()}',
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                        ),
                      ],
                      const Spacer(),
                      if (showApply)
                        Row(
                          children: <Widget>[
                            Text(
                              '选择字段',
                              style: TextStyle(fontSize: 11.5, color: c.accent),
                            ),
                            Icon(
                              Icons.chevron_right,
                              size: 15,
                              color: c.accent,
                            ),
                          ],
                        ),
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
}

/// 应用弹层返回的选择：勾选的字段名 + 系列模式下的同步选项。
class _ApplySelection {
  const _ApplySelection({
    required this.fields,
    this.syncTags = false,
    this.syncToVolumes = false,
  });

  final Set<String> fields;
  final bool syncTags;
  final bool syncToVolumes;
}

/// 应用弹层：字段对比 + 勾选，返回 [_ApplySelection]。
class _ApplySheet extends StatefulWidget {
  const _ApplySheet({
    required this.title,
    required this.source,
    required this.diffs,
    this.seriesMode = false,
    this.defaultOffKeys = const <String>{},
    this.seriesTitle = '',
  });

  final String title;
  final String source;
  final List<_FieldDiff> diffs;

  /// 系列刮削：多出「同步标签/元数据到所有卷」两个开关
  final bool seriesMode;

  /// 初始不勾选的字段（例如系列名，避免一键改掉系列标题）
  final Set<String> defaultOffKeys;
  final String seriesTitle;

  @override
  State<_ApplySheet> createState() => _ApplySheetState();
}

class _ApplySheetState extends State<_ApplySheet> {
  late final Set<String> _picked = <String>{
    // 默认只勾「新值非空且与原值不同」的字段，避免一键把原值改成一样的东西
    for (final d in widget.diffs)
      if (d.changed && !widget.defaultOffKeys.contains(d.key)) d.key,
  };

  bool _syncTags = true;
  bool _syncToVolumes = true;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final maxH = MediaQuery.of(context).size.height * 0.78;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.outer,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: c.ink,
                          ),
                        ),
                        if (widget.source.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 3),
                          Text(
                            '来自 ${widget.source}',
                            style: TextStyle(fontSize: 11.5, color: c.sub),
                          ),
                        ],
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      if (_picked.length == widget.diffs.length) {
                        _picked.clear();
                      } else {
                        _picked
                          ..clear()
                          ..addAll(widget.diffs.map((d) => d.key));
                      }
                    }),
                    child: Text(
                      _picked.length == widget.diffs.length ? '全不选' : '全选',
                      style: TextStyle(fontSize: 12.5, color: c.accent),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                itemCount: widget.diffs.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final d = widget.diffs[index];
                  final on = _picked.contains(d.key);
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() {
                      if (on) {
                        _picked.remove(d.key);
                      } else {
                        _picked.add(d.key);
                      }
                    }),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
                      decoration: BoxDecoration(
                        color: on ? c.accent.withValues(alpha: 0.06) : c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: on ? c.accent.withValues(alpha: 0.4) : c.line,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(
                                on
                                    ? Icons.check_circle
                                    : Icons.radio_button_unchecked,
                                size: 16,
                                color: on ? c.accent : c.muted,
                              ),
                              const SizedBox(width: 7),
                              Text(
                                d.label,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                              if (d.changed) ...<Widget>[
                                const SizedBox(width: 6),
                                Text(
                                  '有变化',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: c.accent,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 6),
                          _valueLine(c, '原', d.prev.isEmpty ? '（空）' : d.prev),
                          const SizedBox(height: 3),
                          _valueLine(
                            c,
                            '新',
                            d.next.length > 120
                                ? '${d.next.substring(0, 120)}…'
                                : d.next,
                            highlight: true,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            if (widget.seriesMode && _picked.contains('title')) ...<Widget>[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
                decoration: BoxDecoration(
                  color: const Color(0xFFD97706).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFFD97706).withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  '已勾选「系列名」：写入后当前系列名'
                  '${widget.seriesTitle.isEmpty ? '' : '「${widget.seriesTitle}」'}'
                  '会被刮削结果的标题替换。',
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
            ],
            if (widget.seriesMode)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Column(
                  children: <Widget>[
                    _seriesOptionRow(
                      c,
                      label: '同步标签到所有卷',
                      value: _syncTags,
                      onChanged: (v) => setState(() => _syncTags = v),
                    ),
                    _seriesOptionRow(
                      c,
                      label: '同步元数据到所有卷',
                      hint: '已勾选的作者 / 简介 / 年份等同时写入各卷',
                      value: _syncToVolumes,
                      onChanged: (v) => setState(() => _syncToVolumes = v),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: _picked.isEmpty
                      ? null
                      : () => Navigator.pop(
                          context,
                          _ApplySelection(
                            fields: Set<String>.from(_picked),
                            syncTags: widget.seriesMode && _syncTags,
                            syncToVolumes: widget.seriesMode && _syncToVolumes,
                          ),
                        ),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    _picked.isEmpty ? '至少选一项' : '写入 ${_picked.length} 项',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _seriesOptionRow(
    AppColors c, {
    required String label,
    String hint = '',
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: <Widget>[
            Checkbox(
              value: value,
              onChanged: (v) => onChanged(v ?? false),
              activeColor: c.accent,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  if (hint.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        hint,
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 1.4,
                          color: c.sub,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _valueLine(
    AppColors c,
    String tag,
    String text, {
    bool highlight = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          margin: const EdgeInsets.only(top: 1),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          decoration: BoxDecoration(
            color: c.fill,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(tag, style: TextStyle(fontSize: 9.5, color: c.sub)),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.55,
              color: highlight ? c.text2 : c.sub,
            ),
          ),
        ),
      ],
    );
  }
}
