import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 发现页（原型 P4「书源分组 · 榜单」）。
///
/// 书源规则里带 `ruleExplore` 的可以按分类浏览榜单。后端接口：
/// `/api/sources/instances/:id/explore` → categories，
/// `/explore/:index?page=N` → books。不支持的源会返回 error，直接过滤掉。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  bool _started = false;
  bool _loadingSources = true;
  bool _loadingBooks = false;
  String? _error;
  String _toast = '';

  List<SourceInstance> _sources = const <SourceInstance>[];
  SourceInstance? _picked;
  List<ExploreCategory> _categories = const <ExploreCategory>[];
  int _catIndex = 0;
  List<OnlineBook> _books = const <OnlineBook>[];
  int _page = 1;
  bool _hasMore = true;
  Map<String, String> _headers = const <String, String>{};
  final Set<String> _added = <String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _boot();
    }
  }

  ApiClient get _api => SessionScope.of(context).api;

  Future<void> _boot() async {
    setState(() => _loadingSources = true);
    try {
      // 只列启用且支持 explore 的源；并发探测哪些真有分类（ruleExplore 字段不一定准）
      final all = await _api.sourceInstances();
      // 默认不展示成人源的榜单；用户要成人内容请走搜索
      final candidates = all
          .where((s) => s.enabled && !s.adult)
          .toList(growable: false);
      final probes = await Future.wait(
        candidates.map((s) => _api.exploreCategories(s.id)),
      );
      final usable = <SourceInstance>[];
      final catsBySource = <String, List<ExploreCategory>>{};
      for (var i = 0; i < candidates.length; i++) {
        if (probes[i].isNotEmpty) {
          usable.add(candidates[i]);
          catsBySource[candidates[i].id] = probes[i];
        }
      }
      final headers = await _api.cookieHeaders();
      if (!mounted) return;
      setState(() {
        _sources = usable;
        _headers = headers;
        _loadingSources = false;
        if (usable.isNotEmpty) {
          _picked = usable.first;
          _categories =
              catsBySource[usable.first.id] ?? const <ExploreCategory>[];
        }
      });
      if (usable.isNotEmpty) await _loadBooks();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loadingSources = false;
      });
    }
  }

  Future<void> _pickSource(SourceInstance s) async {
    setState(() {
      _picked = s;
      _catIndex = 0;
      _page = 1;
      _books = const <OnlineBook>[];
      _loadingBooks = true;
    });
    _categories = await _api.exploreCategories(s.id);
    if (!mounted) return;
    setState(() => _categories = _categories);
    await _loadBooks();
  }

  Future<void> _loadBooks({bool reset = true}) async {
    final src = _picked;
    if (src == null || _categories.isEmpty) {
      if (mounted) setState(() => _loadingBooks = false);
      return;
    }
    if (reset) {
      setState(() {
        _page = 1;
        _hasMore = true;
        _loadingBooks = true;
        _error = null;
      });
    }
    try {
      final books = await _api.exploreBooks(src.id, _catIndex, page: _page);
      if (!mounted) return;
      setState(() {
        _books = reset ? books : <OnlineBook>[..._books, ...books];
        _hasMore = books.length >= 20;
        _loadingBooks = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loadingBooks = false;
      });
    }
  }

  void _flash(String msg) {
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = '');
    });
  }

  Future<void> _addToShelf(OnlineBook book) async {
    final src = _picked;
    if (src == null) return;
    final vid = onlineVirtualId(src.id, book.id);
    if (_added.contains(vid)) {
      _flash('这本书已在书架');
      return;
    }
    setState(() => _added.add(vid));
    try {
      final warning = await _api.setOnlineLibrary(
        vid,
        inLibrary: true,
        book: book,
      );
      _flash(warning.isEmpty ? '已加入书架：${book.title}' : '已加入，但目录没抓全：$warning');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _added.remove(vid));
      _flash('加入失败：${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      body: Stack(
        children: <Widget>[
          CustomScrollView(
            slivers: <Widget>[
              SliverAppBar(
                pinned: true,
                backgroundColor: c.bg,
                surfaceTintColor: Colors.transparent,
                leading: IconButton(
                  icon: Icon(Icons.arrow_back_ios_new, size: 19, color: c.ink),
                  onPressed: () => context.pop(),
                ),
                title: Text(
                  '发现',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
              if (_loadingSources)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (_sources.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Text(
                        '没有支持榜单浏览的书源。\n这些书源只支持搜索，请用搜索找书。',
                        style: TextStyle(
                          fontSize: 13,
                          color: c.sub,
                          height: 1.7,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                )
              else ...<Widget>[
                // 源选择
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.line),
                        boxShadow: c.cardShadow,
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<SourceInstance>(
                          value: _picked,
                          isExpanded: true,
                          icon: Icon(Icons.expand_more, size: 18, color: c.sub),
                          style: TextStyle(fontSize: 13, color: c.ink),
                          items: <DropdownMenuItem<SourceInstance>>[
                            for (final s in _sources)
                              DropdownMenuItem<SourceInstance>(
                                value: s,
                                child: Text(
                                  s.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (s) {
                            if (s != null && s.id != _picked?.id)
                              _pickSource(s);
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                // 分类 chips
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 50,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                      itemCount: _categories.length,
                      itemBuilder: (context, i) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: GestureDetector(
                          onTap: () {
                            if (i == _catIndex) return;
                            setState(() => _catIndex = i);
                            _loadBooks();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: i == _catIndex ? c.accent : c.card,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: i == _catIndex ? c.accent : c.line,
                              ),
                            ),
                            child: Text(
                              _categories[i].title,
                              style: TextStyle(
                                fontSize: 12,
                                color: i == _catIndex ? Colors.white : c.text2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (_error != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                      child: ErrorBanner(_error!),
                    ),
                  ),
                if (_loadingBooks && _books.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (_books.isEmpty && !_loadingBooks)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        '这个分类暂时没有书',
                        style: TextStyle(fontSize: 13, color: c.muted),
                      ),
                    ),
                  )
                else
                  SliverGrid(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 130,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 14,
                          childAspectRatio: 0.62,
                        ),
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _BookTile(
                        book: _books[i],
                        c: c,
                        headers: _headers,
                        instanceId: _picked?.id ?? '',
                        added: _added.contains(
                          onlineVirtualId(_picked?.id ?? '', _books[i].id),
                        ),
                        onAdd: () => _addToShelf(_books[i]),
                      ),
                      childCount: _books.length,
                    ),
                  ),
                if (_hasMore && _books.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: _loadingBooks
                          ? Center(
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : OutlinedButton(
                              onPressed: () {
                                setState(() => _page++);
                                _loadBooks(reset: false);
                              },
                              child: const Text('加载更多'),
                            ),
                    ),
                  ),
              ],
            ],
          ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 40,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.ink.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Text(
                    _toast,
                    style: TextStyle(fontSize: 13, color: c.bg),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.book,
    required this.c,
    required this.headers,
    required this.instanceId,
    required this.added,
    required this.onAdd,
  });

  final OnlineBook book;
  final AppColors c;
  final Map<String, String> headers;
  final String instanceId;
  final bool added;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final cover = book.coverUrl.isEmpty
        ? ''
        : '${SessionScope.of(context).api.baseUrl}/api/sources/instances/${Uri.encodeComponent(instanceId)}/image?url=${Uri.encodeQueryComponent(book.coverUrl)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: c.fill,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: cover.isEmpty
                    ? Icon(Icons.auto_stories, size: 30, color: c.muted)
                    : CachedNetworkImage(
                        imageUrl: cover,
                        httpHeaders: headers,
                        fit: BoxFit.cover,
                        errorWidget: (_, _, _) => Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: c.muted,
                        ),
                      ),
              ),
              Positioned(
                right: 5,
                bottom: 5,
                child: GestureDetector(
                  onTap: onAdd,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: added ? const Color(0xFF10B981) : c.accent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      added ? '已加' : '+ 书架',
                      style: const TextStyle(
                        fontSize: 10,
                        color: Colors.white,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 5),
        Text(
          book.title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: c.ink,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        Text(
          book.author.isEmpty ? '未知作者' : book.author,
          style: TextStyle(fontSize: 10, color: c.sub),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}
