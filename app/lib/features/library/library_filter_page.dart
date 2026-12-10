import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 筛选页（原型 P3）。
///
/// 分组顺序照原型：书库 → 分类 → 原作 → 标签 → 阅读状态 → 排序。
/// 分类 / 原作 / 标签的数据来自后端的全量分面接口
/// （`/api/categories`、`/api/publishers`、`/api/tags`），按数量降序，
/// 界面上先截断再用「展开」放开 —— 标签有几千条，一次全铺会卡。
class LibraryFilterPage extends StatefulWidget {
  const LibraryFilterPage({super.key, required this.initial});

  final ComicFilter initial;

  @override
  State<LibraryFilterPage> createState() => _LibraryFilterPageState();
}

class _LibraryFilterPageState extends State<LibraryFilterPage> {
  late ComicFilter _filter = widget.initial;

  Timer? _debounce;
  int _seq = 0;
  int? _total;
  bool _counting = false;

  bool _facetsLoading = true;
  List<LibraryInfo> _libs = const <LibraryInfo>[];
  List<FacetItem> _cats = FacetItem.empty;
  List<FacetItem> _tags = FacetItem.empty;
  List<FacetItem> _pubs = FacetItem.empty;

  /// 各书库在「按系列折叠」后的条目数。书架列表是折叠过的，
  /// 这里直接用后端的单本数会和书架上的数字对不上。
  Map<String, int> _libCounts = const <String, int>{};

  final TextEditingController _tagCtrl = TextEditingController();
  String _tagQuery = '';

  int _catLimit = 18;
  int _pubLimit = 18;
  int _tagLimit = 30;

  @override
  void initState() {
    super.initState();
    // SessionScope 是 InheritedWidget，initState 里还取不到，等第一帧之后
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadFacets();
      _count();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _tagCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadFacets() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    try {
      final res = await Future.wait(<Future<Object>>[
        api.categories(),
        api.publishers(),
        api.tags(),
        api.libraries(),
      ]);
      if (!mounted) return;
      setState(() {
        _cats = res[0] as List<FacetItem>;
        _pubs = res[1] as List<FacetItem>;
        _tags = res[2] as List<FacetItem>;
        _libs = res[3] as List<LibraryInfo>;
        _facetsLoading = false;
      });
      _loadLibCounts(api, res[3] as List<LibraryInfo>);
    } on ApiException {
      if (!mounted) return;
      setState(() => _facetsLoading = false);
    }
  }

  /// 逐个书库取折叠后的条目数，失败就退回后端给的单本数
  Future<void> _loadLibCounts(ApiClient api, List<LibraryInfo> list) async {
    final counts = <String, int>{};
    await Future.wait(
      list.map((l) async {
        try {
          final page = await api.comics(
            page: 1,
            pageSize: 1,
            filter: _filter.copyWith(libraryIds: <String>[l.id]),
            seriesView: true,
          );
          counts[l.id] = page.total;
        } on ApiException {
          counts[l.id] = l.comicCount ?? 0;
        }
      }),
    );
    if (!mounted) return;
    setState(() => _libCounts = counts);
  }

  /// 底部按钮上的「查看 N 本」：用后端 total，不是本地条数
  Future<void> _count() async {
    final api = SessionScope.of(context).apiOrNull;
    if (api == null) return;
    final seq = ++_seq;
    setState(() => _counting = true);
    try {
      final page = await api.comics(
        page: 1,
        pageSize: 1,
        filter: _filter,
        seriesView: true,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _total = page.total;
        _counting = false;
      });
    } on ApiException {
      if (!mounted || seq != _seq) return;
      setState(() => _counting = false);
    }
  }

  void _update(ComicFilter next) {
    if (next == _filter) return;
    setState(() => _filter = next);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), _count);
    // 书库芯片的数字也得按新条件重算，否则「全部 3」旁边还挂着「漫画 8」
    final api = SessionScope.of(context).apiOrNull;
    if (api != null && _libs.isNotEmpty) _loadLibCounts(api, _libs);
  }

  int get _selectedCount {
    var n = 0;
    n += _filter.libraryIds.length;
    if (_filter.kind != ComicKind.all) n++;
    if (_filter.favoritesOnly) n++;
    if (_filter.status != null) n++;
    n += _filter.tags.length;
    if (_filter.category != null) n++;
    if (_filter.author != null) n++;
    if (_filter.publisher != null) n++;
    if (_filter.sort != ComicSort.title) n++;
    return n;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: const Text(
          '筛选',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: _selectedCount == 0
                ? null
                : () => _update(const ComicFilter()),
            child: Text(
              '重置',
              style: TextStyle(
                fontSize: 13.5,
                color: _selectedCount == 0 ? c.muted : c.accent,
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: _facetsLoading
          ? Center(
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: c.accent,
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
              children: <Widget>[
                if (_selectedCount > 0) ...<Widget>[
                  _selectedPills(c),
                  const SizedBox(height: 6),
                ],
                if (_libs.isNotEmpty)
                  _section(c, '书库（${_libs.length + 1}）', <Widget>[
                    _pill(
                      c,
                      '全部',
                      active: _filter.libraryIds.isEmpty,
                      onTap: () => _update(
                        _filter.copyWith(libraryIds: const <String>[]),
                      ),
                    ),
                    for (final lib in _libs)
                      _pill(
                        c,
                        lib.name,
                        count: _libCounts[lib.id] ?? lib.comicCount,
                        // 书库可以多选，点了就加/减一个
                        active: _filter.libraryIds.contains(lib.id),
                        onTap: () {
                          final next = <String>[..._filter.libraryIds];
                          if (!next.remove(lib.id)) next.add(lib.id);
                          _update(_filter.copyWith(libraryIds: next));
                        },
                      ),
                  ]),
                _section(
                  c,
                  '分类（${_cats.length}）',
                  _facetPills(
                    c,
                    facets: _cats,
                    limit: _catLimit,
                    selected: _filter.category,
                    onPick: (f) => _update(
                      _filter.withScope(
                        category: _filter.category == f.key ? null : f.key,
                        name: f.name,
                      ),
                    ),
                    onMore: () => setState(() => _catLimit += 24),
                  ),
                ),
                _section(
                  c,
                  '原作（${_pubs.length}）',
                  _facetPills(
                    c,
                    facets: _pubs,
                    limit: _pubLimit,
                    selected: _filter.publisher,
                    onPick: (f) => _update(
                      _filter.withScope(
                        publisher: _filter.publisher == f.key ? null : f.key,
                        name: f.name,
                      ),
                    ),
                    onMore: () => setState(() => _pubLimit += 24),
                  ),
                ),
                _tagSection(c),
                _section(c, '阅读状态', <Widget>[
                  _pill(
                    c,
                    '收藏',
                    icon: Icons.favorite,
                    active: _filter.favoritesOnly,
                    onTap: () => _update(
                      _filter.copyWith(favoritesOnly: !_filter.favoritesOnly),
                    ),
                  ),
                  // 原型 P3 是「未读 / 在读 / 已读」三档，单选
                  for (final s in ReadingStatus.values)
                    _pill(
                      c,
                      s.label,
                      active: _filter.status == s,
                      onTap: () => _update(
                        _filter.copyWith(
                          status: _filter.status == s ? null : s,
                        ),
                      ),
                    ),
                ]),
                _section(c, '类型', <Widget>[
                  for (final kind in ComicKind.values)
                    _pill(
                      c,
                      kind.label,
                      active: _filter.kind == kind,
                      onTap: () => _update(_filter.copyWith(kind: kind)),
                    ),
                ]),
                if (_filter.author != null)
                  _section(c, '作者', <Widget>[
                    _pill(
                      c,
                      _filter.author!,
                      active: true,
                      trailingClose: true,
                      onTap: () => _update(_filter.withScope(author: null)),
                    ),
                  ]),
                _section(c, '排序', <Widget>[
                  for (final sort in ComicSort.values)
                    _pill(
                      c,
                      sort == ComicSort.title ? '${sort.label} ↑' : sort.label,
                      active: _filter.sort == sort,
                      onTap: () => _update(_filter.copyWith(sort: sort)),
                    ),
                ]),
                const SizedBox(height: 6),
              ],
            ),
      bottomNavigationBar: _bottomBar(c),
    );
  }

  /// 标签单独一块：带搜索框，因为后端有几千个标签
  Widget _tagSection(AppColors c) {
    final keyword = _tagQuery.trim().toLowerCase();
    final matched = keyword.isEmpty
        ? _tags
        : _tags
              .where((t) => t.name.toLowerCase().contains(keyword))
              .toList(growable: false);
    final shown = matched.take(_tagLimit).toList(growable: false);

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle('标签（${_tags.length}）', padding: EdgeInsets.zero),
          const SizedBox(height: 10),
          Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
              boxShadow: c.cardShadow,
            ),
            child: Row(
              children: <Widget>[
                Icon(Icons.search, size: 16, color: c.sub),
                const SizedBox(width: 7),
                Expanded(
                  child: TextField(
                    controller: _tagCtrl,
                    onChanged: (v) => setState(() {
                      _tagQuery = v;
                      _tagLimit = 30;
                    }),
                    style: TextStyle(fontSize: 13, color: c.ink),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索标签…',
                      hintStyle: TextStyle(fontSize: 13, color: c.muted),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final tag in shown)
                _pill(
                  c,
                  tag.name,
                  count: tag.count,
                  // 标签可多选，后端按「同时拥有全部所选标签」收窄
                  active: _filter.tags.contains(tag.key),
                  onTap: () => _update(_filter.toggleTag(tag.key)),
                ),
              if (matched.length > shown.length)
                _pill(
                  c,
                  '展开全部（${matched.length}）',
                  active: false,
                  onTap: () => setState(() => _tagLimit += 60),
                ),
              if (keyword.isNotEmpty && matched.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '没有匹配「$_tagQuery」的标签',
                    style: TextStyle(fontSize: 12.5, color: c.sub),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 分类 / 原作共用：截断 + 展开
  List<Widget> _facetPills(
    AppColors c, {
    required List<FacetItem> facets,
    required int limit,
    required String? selected,
    required ValueChanged<FacetItem> onPick,
    required VoidCallback onMore,
  }) {
    final shown = facets.take(limit).toList(growable: false);
    return <Widget>[
      for (final f in shown)
        _pill(
          c,
          f.name,
          count: f.count,
          active: selected == f.key,
          onTap: () => onPick(f),
        ),
      if (facets.length > shown.length)
        _pill(c, '展开全部（${facets.length}）', active: false, onTap: onMore),
    ];
  }

  Widget _selectedPills(AppColors c) {
    final chips = <Widget>[];
    void add(String label, ComicFilter next) {
      chips.add(
        _pill(
          c,
          label,
          active: true,
          trailingClose: true,
          onTap: () => _update(next),
        ),
      );
    }

    for (final id in _filter.libraryIds) {
      final name = _libs
          .where((l) => l.id == id)
          .map((l) => l.name)
          .firstOrNull;
      add(
        '书库 · ${name ?? id}',
        _filter.copyWith(
          libraryIds: _filter.libraryIds
              .where((e) => e != id)
              .toList(growable: false),
        ),
      );
    }
    if (_filter.kind != ComicKind.all)
      add(_filter.kind.label, _filter.copyWith(kind: ComicKind.all));
    if (_filter.favoritesOnly)
      add('收藏', _filter.copyWith(favoritesOnly: false));
    if (_filter.status != null)
      add(_filter.status!.label, _filter.copyWith(status: null));
    if (_filter.category != null)
      add(_filter.scopeLabel!, _filter.withScope(category: null));
    if (_filter.publisher != null)
      add(_filter.scopeLabel!, _filter.withScope(publisher: null));
    for (final tag in _filter.tags) {
      add(
        '标签 · $tag',
        _filter.withTags(<String>[..._filter.tags]..remove(tag)),
      );
    }
    if (_filter.author != null)
      add(_filter.scopeLabel!, _filter.withScope(author: null));
    if (_filter.sort != ComicSort.title) {
      add(
        '排序 · ${_filter.sort.label}',
        _filter.copyWith(sort: ComicSort.title),
      );
    }
    return Wrap(spacing: 7, runSpacing: 7, children: chips);
  }

  Widget _section(AppColors c, String title, List<Widget> children) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(title, padding: EdgeInsets.zero),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: children),
        ],
      ),
    );
  }

  Widget _pill(
    AppColors c,
    String label, {
    required bool active,
    required VoidCallback onTap,
    IconData? icon,
    int? count,
    bool trailingClose = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 130),
        padding: EdgeInsets.fromLTRB(13, 0, trailingClose ? 9 : 13, 0),
        height: 34,
        decoration: BoxDecoration(
          color: active ? c.accent : c.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: active ? c.accent : c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(
                icon,
                size: 13,
                color: active ? const Color(0xFFFFFFFF) : c.sub,
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? const Color(0xFFFFFFFF) : c.sub,
              ),
            ),
            if (count != null && count > 0) ...<Widget>[
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: active ? const Color(0xCCFFFFFF) : c.muted,
                ),
              ),
            ],
            if (trailingClose) ...<Widget>[
              const SizedBox(width: 4),
              const Icon(Icons.close, size: 14, color: Color(0xFFFFFFFF)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.line, width: 0.8)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              _selectedCount == 0 ? '未设条件' : '已选 $_selectedCount 项',
              style: TextStyle(fontSize: 12.5, color: c.sub),
            ),
          ),
          SizedBox(
            width: 168,
            height: 44,
            child: FilledButton(
              onPressed: () => Navigator.of(context).pop(_filter),
              style: FilledButton.styleFrom(
                backgroundColor: c.accent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                _counting || _total == null ? '查看书本' : '查看 $_total 本',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
