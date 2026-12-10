import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/popover.dart';

/// 在线搜索（原型 P5）。
///
/// 和本地搜索最大的区别是「慢且不可预期」：一次要问几十个书源，有的秒回、
/// 有的十几秒才答、有的一直失败。所以这里全部围绕「渐进」做——
/// 用后端 SSE 流式接口，谁先答谁先上屏，顶上一行进度告诉你问到第几个源了。
class OnlineSearchView extends StatefulWidget {
  const OnlineSearchView({super.key, this.onQueryPicked});

  /// 点空态里的热词时，把关键词回写给父页搜索框，免得输入框还空着
  /// 而结果已经出来了。
  final ValueChanged<String>? onQueryPicked;

  @override
  State<OnlineSearchView> createState() => OnlineSearchViewState();
}

class OnlineSearchViewState extends State<OnlineSearchView> {
  List<SourceInstance> _instances = const <SourceInstance>[];
  List<OnlineGroup> _groups = <OnlineGroup>[];
  final List<_SourceFailure> _failures = <_SourceFailure>[];
  final Set<String> _answered = <String>{};

  /// 已经加入书架的书（虚拟 ID）。后端返回的 inLibrary 只在搜索那一刻有效，
  /// 加完一本要立刻把按钮翻成「已在书架」，不能等下次搜索。
  final Set<String> _added = <String>{};

  Map<String, String> _headers = const <String, String>{};
  CancelToken? _token;
  String _query = '';
  bool _searching = false;
  bool _finished = false;
  bool _showFailures = false;

  int _libCount = 0;
  Object? _bootError;
  bool _booted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_booted) return;
    _booted = true;
    _boot();
  }

  @override
  void dispose() {
    _token?.cancel('dispose');
    super.dispose();
  }

  Future<void> _boot() async {
    final api = SessionScope.of(context).api;
    try {
      final results = await Future.wait<Object>(<Future<Object>>[
        api.sourceInstances(),
        api.onlineLibraryCount(),
        api.cookieHeaders(),
      ]);
      if (!mounted) return;
      setState(() {
        _instances = results[0] as List<SourceInstance>;
        _libCount = results[1] as int;
        _headers = results[2] as Map<String, String>;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _bootError = e);
    }
  }

  /// 父页的搜索框按下回车 / 点搜索按钮时调这里
  Future<void> search(String raw) async {
    final keyword = raw.trim();
    if (keyword.isEmpty) {
      clear();
      return;
    }

    _token?.cancel('new-search');
    final token = CancelToken();
    setState(() {
      _token = token;
      _query = keyword;
      _groups = <OnlineGroup>[];
      _failures.clear();
      _answered.clear();
      _added.clear();
      _searching = true;
      _finished = false;
      _showFailures = false;
    });

    final api = SessionScope.of(context).api;
    try {
      await api.onlineSearchStream(
        keyword,
        cancelToken: token,
        onGroup: (group) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            // 同一本书可能在流里被追加了新的源：按 key 合并而不是覆盖
            final i = _groups.indexWhere((g) => g.key == group.key);
            if (i >= 0) {
              final merged = <String, OnlineHit>{
                for (final h in _groups[i].sources) h.instanceId: h,
                for (final h in group.sources) h.instanceId: h,
              };
              _groups[i] = OnlineGroup(
                key: group.key,
                title: group.title,
                author: group.author,
                description: group.description.isEmpty
                    ? _groups[i].description
                    : group.description,
                coverUrl: group.coverUrl.isEmpty
                    ? _groups[i].coverUrl
                    : group.coverUrl,
                type: group.type,
                relevance: group.relevance.isEmpty
                    ? _groups[i].relevance
                    : group.relevance,
                sources: merged.values.toList(growable: false),
              );
            } else {
              _groups.add(group);
            }
            for (final h in group.sources) {
              _answered.add(h.instanceId);
            }
          });
        },
        onFailure: (instanceId, source, message) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            if (instanceId.isNotEmpty) _answered.add(instanceId);
            _failures.add(_SourceFailure(source, message));
          });
        },
      );
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() => _failures.add(_SourceFailure('搜索中断', _plain(e))));
    } finally {
      if (mounted && identical(_token, token)) {
        setState(() {
          _searching = false;
          _finished = true;
          _token = null;
        });
      }
    }
  }

  void clear() {
    _token?.cancel('clear');
    setState(() {
      _token = null;
      _query = '';
      _groups = <OnlineGroup>[];
      _failures.clear();
      _answered.clear();
      _searching = false;
      _finished = false;
    });
  }

  void cancel() {
    _token?.cancel('user-cancel');
    setState(() {
      _token = null;
      _searching = false;
      _finished = true;
    });
  }

  int get _sourceCount => _instances.isEmpty ? 0 : _instances.length;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (_bootError != null) return _errorPane(c, _bootError!);
    if (_query.isEmpty) return _startPane(c);
    return _resultPane(c);
  }

  // ---------------------------------------------------------------- 空态

  Widget _startPane(AppColors c) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: _entryCard(
                c,
                icon: Icons.grid_view_rounded,
                title: '发现',
                sub: '书源分组 · 榜单',
                tint: c.accentWash,
                fg: c.accent,
                onTap: () => context.push('/discover'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _entryCard(
                c,
                icon: Icons.cloud_outlined,
                title: '在线小说',
                sub: '仅小说 · 已加入 $_libCount 本',
                tint: const Color(0x1FF59E0B),
                fg: const Color(0xFFB45309),
                onTap: () => _toast(
                  _libCount == 0
                      ? '还没有加入任何在线小说，搜到喜欢的点「加入书架」'
                      : '已加入的 $_libCount 本在线小说会出现在首页书架里',
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.hub_outlined, size: 16, color: c.accent),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  _sourceCount == 0
                      ? '正在读取书源…'
                      : '搜索会同时问 $_sourceCount 个在线书源，结果按作品合并',
                  style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.5),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Text(
          '试试这些',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.text2,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final word in const <String>[
              '斗罗大陆',
              '诡秘之主',
              '大奉打更人',
              '完美世界',
              '凡人修仙传',
            ])
              GestureDetector(
                onTap: () {
                  widget.onQueryPicked?.call(word);
                  search(word);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: c.line),
                    boxShadow: c.cardShadow,
                  ),
                  child: Text(
                    word,
                    style: TextStyle(fontSize: 12.5, color: c.text2),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 22),
        Text(
          '怎么用',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.text2,
          ),
        ),
        const SizedBox(height: 10),
        for (final tip in const <String>[
          '在上面的搜索框输入书名或作者，回车就开始跨源搜索',
          '同一个作品命中多个源时会合并成一条，点「换源」挑最快的那家',
          '「加入书架」只存小说，加入后会缓存简介和目录，源站挂了也能看',
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 5, right: 8),
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: c.muted,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    tip,
                    style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.6),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _entryCard(
    AppColors c, {
    required IconData icon,
    required String title,
    required String sub,
    required Color tint,
    required Color fg,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.line),
          boxShadow: c.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: tint,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 17, color: fg),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 结果

  Widget _resultPane(AppColors c) {
    // 后端只在「标题和作者都完全不提关键词」时标 relevance=low，实际跑下来
    // 站点自带的模糊搜索经常把不相干的书塞进来（搜「斗罗」给你一本《词苑萃编》），
    // 所以这里再按关键词本地分一次组，把那些压到分隔线后面。
    final strong = <OnlineGroup>[];
    final weak = <OnlineGroup>[];
    for (final g in _groups) {
      if (!g.isLowRelevance && _mentions(g, _query)) {
        strong.add(g);
      } else {
        weak.add(g);
      }
    }
    // 命中源多的排前面：多个源都收了这本书，说明它更可能是要找的那本，
    // 而且这种条目才有「换源」可点。原顺序是流式到达顺序（谁先答谁在前），
    // 那个顺序对用户没有意义。
    final strongSorted = _byHitCount(strong);
    final weakSorted = _byHitCount(weak);

    return ListView(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 28),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _progressRow(c),
        ),
        if (_finished && _groups.isEmpty && _failures.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 26, 16, 0),
            child: _silentPane(c),
          ),
        for (final g in strongSorted)
          _OnlineRow(
            group: g,
            headers: _headers,
            added: _isAdded(g),
            onAdd: (hit) => _addToShelf(g, hit: hit),
            onSwitchSource: (anchor) => _openAlternatives(g, anchor),
          ),
        if (weak.isNotEmpty) ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
            child: Row(
              children: <Widget>[
                Expanded(child: Divider(color: c.line, height: 1)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    '以下结果与「$_query」关系较弱',
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                ),
                Expanded(child: Divider(color: c.line, height: 1)),
              ],
            ),
          ),
          for (final g in weakSorted)
            _OnlineRow(
              group: g,
              headers: _headers,
              added: _isAdded(g),
              onAdd: (hit) => _addToShelf(g, hit: hit),
              onSwitchSource: (anchor) => _openAlternatives(g, anchor),
            ),
        ],
        if (_finished && _failures.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _failureBox(c),
          ),
      ],
    );
  }

  /// 按命中源数降序；数量相同就保持到达顺序（用下标做次级键，
  /// 因为 Dart 的 sort 不稳定，光比较数量会让同分组的结果来回跳）。
  List<OnlineGroup> _byHitCount(List<OnlineGroup> groups) {
    final indexed = groups.asMap().entries.toList(growable: false)
      ..sort((a, b) {
        final byHits = b.value.sources.length.compareTo(a.value.sources.length);
        return byHits != 0 ? byHits : a.key.compareTo(b.key);
      });
    return indexed.map((e) => e.value).toList(growable: false);
  }

  /// 标题或作者里出现了关键词（忽略空格和大小写）
  bool _mentions(OnlineGroup g, String keyword) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final needle = norm(keyword);
    if (needle.isEmpty) return true;
    final title = norm(g.title);
    final author = norm(g.author);
    if (title.contains(needle) || author.contains(needle)) return true;
    // 用户搜的是完整书名（比单卷标题长）时，反向包含也算命中
    return title.length >= 2 && needle.contains(title);
  }

  Widget _progressRow(AppColors c) {
    final total = _sourceCount;
    final done = _answered.length;
    final ratio = total == 0 ? null : (done / total).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _searching
                    ? '正在搜索 $total 个源… 已答 $done'
                    : '找到 ${_groups.length} 本 · 问到 $done/$total 个源',
                style: TextStyle(fontSize: 12, color: c.sub),
              ),
            ),
            if (_searching)
              GestureDetector(
                onTap: cancel,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    '取消',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.accentDeep,
                    ),
                  ),
                ),
              )
            else
              GestureDetector(
                onTap: () => search(_query),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    '重新搜索',
                    style: TextStyle(fontSize: 12, color: c.accentDeep),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            minHeight: 3,
            value: _searching ? ratio : 1,
            backgroundColor: c.fill,
            color: _searching ? c.accent : c.accentLight,
          ),
        ),
      ],
    );
  }

  Widget _silentPane(AppColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(Icons.cloud_off_rounded, size: 26, color: c.muted),
        const SizedBox(height: 10),
        Text(
          '没有源找到「$_query」',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '$_failures.length 个源没答上来。换个更短的关键词，或者用书名里连续的两三个字再试。',
          style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.6),
        ),
      ],
    );
  }

  Widget _failureBox(AppColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        children: <Widget>[
          InkWell(
            onTap: () => setState(() => _showFailures = !_showFailures),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
              child: Row(
                children: <Widget>[
                  Icon(Icons.info_outline_rounded, size: 15, color: c.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${_failures.length} 个源没答上来',
                      style: TextStyle(fontSize: 12.5, color: c.sub),
                    ),
                  ),
                  Icon(
                    _showFailures ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_showFailures)
            ..._failures.map(
              (f) => Padding(
                padding: const EdgeInsets.fromLTRB(13, 0, 13, 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 108,
                      child: Text(
                        f.source,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.text2),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        f.message.isEmpty ? '没有结果' : f.message,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.muted,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 加入书架 / 换源

  bool _isAdded(OnlineGroup g) =>
      _added.contains(g.sources.first.virtualId) || g.inLibrary;

  Future<void> _addToShelf(OnlineGroup g, {OnlineHit? hit}) async {
    if (g.sources.isEmpty) return;
    final target = hit ?? g.sources.first;
    if (_added.contains(target.virtualId)) return;
    final api = SessionScope.of(context).api;
    setState(() => _added.add(target.virtualId));
    try {
      final warning = await api.setOnlineLibrary(
        target.virtualId,
        inLibrary: true,
        book: target.book,
      );
      if (!mounted) return;
      setState(() => _libCount = _libCount + 1);
      _toast(
        warning.isEmpty
            ? '已加入在线书架：${g.title}（来自 ${target.instanceName}）'
            : '已加入书架，但目录没抓全：$warning',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _added.remove(target.virtualId));
      _toast('加入失败：${_plain(e)}');
    }
  }

  Future<void> _openAlternatives(OnlineGroup g, GlobalKey anchor) async {
    if (g.sources.isEmpty) return;
    final picked = await showAnchorPopover<OnlineHit>(
      context,
      anchor: anchor,
      width: 304,
      builder: (view, close, maxHeight) => _AlternativePanel(
        group: g,
        headers: _headers,
        maxHeight: maxHeight,
        addedIds: _added,
        onPick: (hit) => close(hit),
      ),
    );
    if (picked == null || !mounted) return;
    // 没做在线阅读器之前，「换源」的实际动作就是「以这个源加入书架」，
    // 后端会把该源的简介和目录缓存下来，书架点开就走这个源。
    await _addToShelf(g, hit: picked);
  }

  Widget _errorPane(AppColors c, Object error) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 40, 16, 24),
      children: <Widget>[
        Icon(Icons.cloud_off_rounded, size: 30, color: c.muted),
        const SizedBox(height: 12),
        Text(
          '读取书源失败',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _plain(error),
          style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.6),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(onPressed: _boot, child: const Text('重试')),
        ),
      ],
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }
}

String _plain(Object e) {
  if (e is ApiException) return e.message;
  return e.toString().replaceFirst('Exception: ', '');
}

class _SourceFailure {
  const _SourceFailure(this.source, this.message);
  final String source;
  final String message;
}

/// 一条在线结果：封面 + 标题 + 作者/来源/命中源数 + 简介 + 两个动作。
class _OnlineRow extends StatelessWidget {
  const _OnlineRow({
    required this.group,
    required this.headers,
    required this.added,
    required this.onAdd,
    required this.onSwitchSource,
  });

  final OnlineGroup group;
  final Map<String, String> headers;
  final bool added;
  final ValueChanged<OnlineHit?> onAdd;
  final ValueChanged<GlobalKey> onSwitchSource;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final first = group.sources.isEmpty ? null : group.sources.first;
    final api = SessionScope.of(context).api;
    final raw = group.cover;
    final coverUrl = raw.isEmpty
        ? ''
        : (raw.startsWith('http')
              ? api.onlineCoverUrl(first!.instanceId, raw)
              : api.absolute(raw));

    final meta = <String>[
      if (group.author.isNotEmpty) group.author,
      if (first != null) '来源：${first.instanceName}',
      '命中 ${group.sources.length} 个源',
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 13),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line, width: 0.8)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 62,
              height: 84,
              child: coverUrl.isEmpty
                  ? _coverFallback(c, group.title)
                  : CachedNetworkImage(
                      imageUrl: coverUrl,
                      httpHeaders: headers,
                      fit: BoxFit.cover,
                      fadeInDuration: const Duration(milliseconds: 160),
                      placeholder: (_, _) => _coverFallback(c, group.title),
                      errorWidget: (_, _, _) => _coverFallback(c, group.title),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  group.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
                if (group.description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 5),
                  Text(
                    group.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.sub, height: 1.5),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    _action(
                      c,
                      label: added ? '已在书架' : '加入书架',
                      filled: !added,
                      onTap: added ? null : () => onAdd(null),
                    ),
                    if (group.sources.length > 1) ...<Widget>[
                      const SizedBox(width: 8),
                      _SourceKey(
                        count: group.sources.length,
                        onTap: onSwitchSource,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverFallback(AppColors c, String title) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: c.dark
              ? const <Color>[Color(0xFF3A4051), Color(0xFF2A2F3A)]
              : const <Color>[Color(0xFFB7BDE0), Color(0xFF6E76AB)],
        ),
      ),
      child: Center(
        child: Text(
          title.isEmpty ? '书' : title.characters.first,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: Color(0xCCFFFFFF),
          ),
        ),
      ),
    );
  }

  Widget _action(
    AppColors c, {
    required String label,
    required bool filled,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: filled ? c.accentWash : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: filled ? c.accent.withValues(alpha: 0.3) : c.line,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: filled ? FontWeight.w600 : FontWeight.w400,
            color: filled ? c.accentDeep : c.muted,
          ),
        ),
      ),
    );
  }
}

/// 「换源 N」按钮：自己拿着一个 GlobalKey 当浮层锚点。
class _SourceKey extends StatefulWidget {
  const _SourceKey({required this.count, required this.onTap});

  final int count;
  final ValueChanged<GlobalKey> onTap;

  @override
  State<_SourceKey> createState() => _SourceKeyState();
}

class _SourceKeyState extends State<_SourceKey> {
  final GlobalKey _key = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      key: _key,
      onTap: () => widget.onTap(_key),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '换源 ${widget.count}',
              style: TextStyle(fontSize: 11.5, color: c.text2),
            ),
            const SizedBox(width: 3),
            Icon(Icons.swap_horiz_rounded, size: 13, color: c.muted),
          ],
        ),
      ),
    );
  }
}

/// 换源浮层：列出这本书在其它源的命中，按响应速度排好（后端已经排过）。
class _AlternativePanel extends StatefulWidget {
  const _AlternativePanel({
    required this.group,
    required this.headers,
    required this.maxHeight,
    required this.addedIds,
    required this.onPick,
  });

  final OnlineGroup group;
  final Map<String, String> headers;
  final double maxHeight;
  final Set<String> addedIds;
  final ValueChanged<OnlineHit> onPick;

  @override
  State<_AlternativePanel> createState() => _AlternativePanelState();
}

class _AlternativePanelState extends State<_AlternativePanel> {
  late Future<List<OnlineHit>> _future;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _future = _load();
  }

  Future<List<OnlineHit>> _load() async {
    final api = SessionScope.of(context).api;
    final list = await api.onlineAlternatives(
      widget.group.sources.first.virtualId,
    );
    // 换源列表至少要有「当前这本」可选，后端把当前源排除了
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            children: <Widget>[
              Text(
                '换源 · ${widget.group.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.sub,
                ),
              ),
              const Spacer(),
              Text('按速度排', style: TextStyle(fontSize: 11, color: c.muted)),
            ],
          ),
        ),
        FutureBuilder<List<OnlineHit>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '正在找其它源…',
                      style: TextStyle(fontSize: 12.5, color: c.sub),
                    ),
                  ],
                ),
              );
            }
            final hits = snap.data ?? const <OnlineHit>[];
            if (hits.isEmpty) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                child: Text(
                  '这本书暂时没有别的源。等下次再搜，或者先把当前这个源加入书架。',
                  style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.6),
                ),
              );
            }
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: widget.maxHeight - 60),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 6),
                children: <Widget>[
                  for (final hit in hits)
                    PopoverRow(
                      label: hit.instanceName,
                      sub: _subOf(hit),
                      selected: false,
                      showCheck: false,
                      leading: Icon(
                        Icons.cloud_outlined,
                        size: 15,
                        color: c.muted,
                      ),
                      onTap: () => widget.onPick(hit),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  String _subOf(OnlineHit hit) {
    final parts = <String>[];
    if (hit.chapterCount > 0) parts.add('${hit.chapterCount} 章');
    if (hit.latestChapter.isNotEmpty) parts.add('最新：${hit.latestChapter}');
    if (hit.latencyMs > 0) parts.add('${hit.latencyMs}ms');
    if (hit.inLibrary) parts.add('已在书架');
    return parts.join(' · ');
  }
}
