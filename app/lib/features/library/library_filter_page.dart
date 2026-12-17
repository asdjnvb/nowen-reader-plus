import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 筛选页。
///
/// 信息层级按「一张卡片一组条件」重排：卡片头部是图标 + 组名 + 该组「清除」，
/// 组内选项统一成同一种轻量 chip（选中用主色浅底 + 主色描边，不再整块实心
/// 主色，避免多选时一片紫）。标签数据有几千条，单独给卡片内搜索 + 折叠展开，
/// 已选标签固定排在最前，其余按数量截断。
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

  final TextEditingController _pubCtrl = TextEditingController();
  String _pubQuery = '';

  static const int _catLimit = 12;
  static const int _pubLimit = 12;
  static const int _tagPageSize = 10;
  int _tagLimit = _tagPageSize;
  bool _catExpanded = false;
  bool _pubExpanded = false;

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
    _pubCtrl.dispose();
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
    return n;
  }

  String _facetName(List<FacetItem> facets, String? key, String fallback) {
    if (key == null) return fallback;
    for (final f in facets) {
      if (f.key == key) return f.name;
    }
    return (_filter.scopeName != null && _filter.scopeName!.isNotEmpty)
        ? _filter.scopeName!
        : fallback;
  }

  void _clearCategory() {
    final keep = _filter.publisher;
    _update(
      _filter.withScope(
        category: null,
        name: keep == null ? null : _facetName(_pubs, keep, keep),
      ),
    );
  }

  void _clearPublisher() {
    final keep = _filter.category;
    _update(
      _filter.withScope(
        publisher: null,
        name: keep == null ? null : _facetName(_cats, keep, keep),
      ),
    );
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
            style: TextButton.styleFrom(
              foregroundColor: c.accent,
              disabledForegroundColor: c.muted,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '重置',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 4),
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
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
              children: <Widget>[
                if (_selectedCount > 0) _selectedCard(c),
                if (_libs.isNotEmpty)
                  _sectionCard(
                    c,
                    icon: Icons.local_library_outlined,
                    title: '书库',
                    hint: '可多选',
                    selected: _filter.libraryIds.length,
                    onClear: () => _update(
                      _filter.copyWith(libraryIds: const <String>[]),
                    ),
                    children: <Widget>[
                      _FilterChip(
                        label: '全部',
                        active: _filter.libraryIds.isEmpty,
                        onTap: () => _update(
                          _filter.copyWith(libraryIds: const <String>[]),
                        ),
                        colors: c,
                      ),
                      for (final lib in _libs)
                        _FilterChip(
                          label: lib.name,
                          count: _libCounts[lib.id] ?? lib.comicCount,
                          active: _filter.libraryIds.contains(lib.id),
                          onTap: () {
                            final next = <String>[..._filter.libraryIds];
                            if (!next.remove(lib.id)) next.add(lib.id);
                            _update(_filter.copyWith(libraryIds: next));
                          },
                          colors: c,
                        ),
                    ],
                  ),
                _sectionCard(
                  c,
                  icon: Icons.category_outlined,
                  title: '分类',
                  selected: _filter.category != null ? 1 : 0,
                  onClear: _clearCategory,
                  children: _facetChips(
                    c,
                    facets: _cats,
                    expanded: _catExpanded,
                    selected: _filter.category,
                    onPick: (f) => _update(
                      _filter.withScope(
                        category: _filter.category == f.key ? null : f.key,
                        name: f.name,
                      ),
                    ),
                  ),
                  footer: _cats.length > _catLimit || _catExpanded
                      ? _MoreToggle(
                          label: _catExpanded
                              ? '收起'
                              : '展开其余 ${_cats.length - _catLimit} 个',
                          expanded: _catExpanded,
                          onTap: () => setState(
                            () => _catExpanded = !_catExpanded,
                          ),
                          colors: c,
                        )
                      : null,
                ),
                _publisherCard(c),
                _tagCard(c),
                _sectionCard(
                  c,
                  icon: Icons.bookmark_border_rounded,
                  title: '阅读状态',
                  selected:
                      (_filter.favoritesOnly ? 1 : 0) +
                      (_filter.status != null ? 1 : 0),
                  onClear: () => _update(
                    _filter.copyWith(favoritesOnly: false, status: null),
                  ),
                  children: <Widget>[
                    _FilterChip(
                      label: '收藏',
                      icon: Icons.favorite,
                      active: _filter.favoritesOnly,
                      onTap: () => _update(
                        _filter.copyWith(
                          favoritesOnly: !_filter.favoritesOnly,
                        ),
                      ),
                      colors: c,
                    ),
                    for (final s in ReadingStatus.values)
                      _FilterChip(
                        label: s.label,
                        active: _filter.status == s,
                        onTap: () => _update(
                          _filter.copyWith(
                            status: _filter.status == s ? null : s,
                          ),
                        ),
                        colors: c,
                      ),
                  ],
                ),
                _sectionCard(
                  c,
                  icon: Icons.auto_stories_outlined,
                  title: '类型',
                  selected: _filter.kind != ComicKind.all ? 1 : 0,
                  onClear: () => _update(_filter.copyWith(kind: ComicKind.all)),
                  children: <Widget>[
                    for (final kind in ComicKind.values)
                      _FilterChip(
                        label: kind.label,
                        active: _filter.kind == kind,
                        onTap: () =>
                            _update(_filter.copyWith(kind: kind)),
                        colors: c,
                      ),
                  ],
                ),
              ],
            ),
      bottomNavigationBar: _bottomBar(c),
    );
  }

  /// 已选条件汇总：只列真正生效的条件，点 ✕ 就地取消
  Widget _selectedCard(AppColors c) {
    final chips = <Widget>[];

    void add(String label, ComicFilter next) {
      chips.add(
        _RemovableChip(
          label: label,
          onTap: () => _update(next),
          colors: c,
        ),
      );
    }

    for (final id in _filter.libraryIds) {
      var name = id;
      for (final l in _libs) {
        if (l.id == id) {
          name = l.name;
          break;
        }
      }
      add(
        '书库 · $name',
        _filter.copyWith(
          libraryIds: _filter.libraryIds
              .where((e) => e != id)
              .toList(growable: false),
        ),
      );
    }
    if (_filter.kind != ComicKind.all) {
      add(
        '类型 · ${_filter.kind.label}',
        _filter.copyWith(kind: ComicKind.all),
      );
    }
    if (_filter.favoritesOnly) {
      add('收藏', _filter.copyWith(favoritesOnly: false));
    }
    if (_filter.status != null) {
      add(
        '状态 · ${_filter.status!.label}',
        _filter.copyWith(status: null),
      );
    }
    if (_filter.category != null) {
      add(
        '分类 · ${_facetName(_cats, _filter.category, _filter.category!)}',
        _filter.withScope(
          category: null,
          name: _filter.publisher == null
              ? null
              : _facetName(_pubs, _filter.publisher, _filter.publisher!),
        ),
      );
    }
    if (_filter.publisher != null) {
      add(
        '原作 · ${_facetName(_pubs, _filter.publisher, _filter.publisher!)}',
        _filter.withScope(
          publisher: null,
          name: _filter.category == null
              ? null
              : _facetName(_cats, _filter.category, _filter.category!),
        ),
      );
    }
    if (_filter.author != null) {
      add(
        '作者 · ${_filter.scopeName ?? _filter.author}',
        _filter.withScope(author: null),
      );
    }
    for (final tag in _filter.tags) {
      add(
        '标签 · $tag',
        _filter.withTags(<String>[..._filter.tags]..remove(tag)),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.accent.withValues(alpha: 0.28)),
        boxShadow: c.dark ? null : c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.filter_alt_rounded, size: 15, color: c.accent),
              const SizedBox(width: 6),
              Text(
                '已选 $_selectedCount 项',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const Spacer(),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _update(const ComicFilter()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 2,
                  ),
                  child: Text(
                    '全部清除',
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
          const SizedBox(height: 9),
          Wrap(spacing: 7, runSpacing: 7, children: chips),
        ],
      ),
    );
  }

  Widget _searchField(
    AppColors c, {
    required TextEditingController controller,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    return UiSearchCard(
      height: 38,
      radius: 10,
      fill: c.fill,
      border: c.line,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      iconColor: c.muted,
      controller: controller,
      hint: hint,
      textStyle: TextStyle(fontSize: 13.5, color: c.ink),
      hintStyle: TextStyle(fontSize: 13.5, color: c.muted),
      onChanged: onChanged,
    );
  }

  /// 原作卡片：真实项目里原作会有成百上千个，和标签一样带搜索 + 已选置顶 + 折叠
  Widget _publisherCard(AppColors c) {
    final keyword = _pubQuery.trim().toLowerCase();
    final matched = keyword.isEmpty
        ? _pubs
        : _pubs
              .where((p) => p.name.toLowerCase().contains(keyword))
              .toList(growable: false);
    final selectedKey = _filter.publisher;
    String? selectedName;
    if (selectedKey != null) {
      selectedName = _facetName(_pubs, selectedKey, selectedKey);
    }
    final rest = matched
        .where((p) => p.key != selectedKey)
        .toList(growable: false);
    final shown = _pubExpanded
        ? rest
        : rest.take(_pubLimit).toList(growable: false);
    final remaining = rest.length - shown.length;

    return _sectionCard(
      c,
      icon: Icons.edit_outlined,
      title: '原作',
      selected: selectedKey != null ? 1 : 0,
      onClear: _clearPublisher,
      children: <Widget>[
        _searchField(
          c,
          controller: _pubCtrl,
          hint: '搜索原作',
          onChanged: (v) => setState(() {
            _pubQuery = v;
            _pubExpanded = false;
          }),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: <Widget>[
            if (selectedKey != null)
              _FilterChip(
                label: selectedName ?? selectedKey,
                active: true,
                onTap: _clearPublisher,
                colors: c,
              ),
            for (final p in shown)
              _FilterChip(
                label: p.name,
                count: p.count,
                active: _filter.publisher == p.key,
                onTap: () => _update(
                  _filter.withScope(
                    publisher: _filter.publisher == p.key ? null : p.key,
                    name: _filter.publisher == p.key ? null : p.name,
                  ),
                ),
                colors: c,
              ),
            if (keyword.isNotEmpty && selectedKey == null && shown.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '没有匹配「$_pubQuery」的原作',
                  style: TextStyle(fontSize: 12.5, color: c.sub),
                ),
              ),
          ],
        ),
      ],
      footer: remaining > 0 || (_pubExpanded && rest.length > _pubLimit)
          ? _MoreToggle(
              label: _pubExpanded ? '收起' : '展开其余 $remaining 个',
              expanded: _pubExpanded,
              onTap: () => setState(() => _pubExpanded = !_pubExpanded),
              colors: c,
            )
          : null,
    );
  }

  /// 标签卡片：搜索 + 已选固定置顶 + 折叠展开
  Widget _tagCard(AppColors c) {
    final keyword = _tagQuery.trim().toLowerCase();
    final matched = keyword.isEmpty
        ? _tags
        : _tags
              .where((t) => t.name.toLowerCase().contains(keyword))
              .toList(growable: false);
    final selected = _filter.tags;
    final rest = matched
        .where((t) => !selected.contains(t.key))
        .toList(growable: false);
    final shown = rest.take(_tagLimit).toList(growable: false);
    final remaining = rest.length - shown.length;
    final expanded = _tagLimit > _tagPageSize;

    return _sectionCard(
      c,
      icon: Icons.sell_outlined,
      title: '标签',
      hint: '可多选',
      selected: selected.length,
      onClear: selected.isEmpty
          ? null
          : () => _update(_filter.withTags(const <String>[])),
      children: <Widget>[
        _searchField(
          c,
          controller: _tagCtrl,
          hint: '搜索标签',
          onChanged: (v) => setState(() {
            _tagQuery = v;
            _tagLimit = _tagPageSize;
          }),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: <Widget>[
            for (final tag in selected)
              _FilterChip(
                label: tag,
                active: true,
                onTap: () => _update(
                  _filter.withTags(<String>[..._filter.tags]..remove(tag)),
                ),
                colors: c,
              ),
            for (final tag in shown)
              _FilterChip(
                label: tag.name,
                count: tag.count,
                active: _filter.tags.contains(tag.key),
                onTap: () => _update(_filter.toggleTag(tag.key)),
                colors: c,
              ),
            if (keyword.isNotEmpty && selected.isEmpty && shown.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '没有匹配「$_tagQuery」的标签',
                  style: TextStyle(fontSize: 12.5, color: c.sub),
                ),
              ),
          ],
        ),
      ],
      footer: remaining > 0 || expanded
          ? _MoreToggle(
              label: expanded ? '收起' : '展开其余 $remaining 个',
              expanded: expanded,
              onTap: () => setState(() {
                _tagLimit = expanded ? _tagPageSize : _tags.length;
              }),
              colors: c,
            )
          : null,
    );
  }

  /// 分类共用：超过上限先截断，展开/收起由外层 footer 控制
  List<Widget> _facetChips(
    AppColors c, {
    required List<FacetItem> facets,
    required bool expanded,
    required String? selected,
    required ValueChanged<FacetItem> onPick,
  }) {
    final shown = expanded
        ? facets
        : facets.take(_catLimit).toList(growable: false);
    return <Widget>[
      for (final f in shown)
        _FilterChip(
          label: f.name,
          count: f.count,
          active: selected == f.key,
          onTap: () => onPick(f),
          colors: c,
        ),
    ];
  }

  Widget _sectionCard(
    AppColors c, {
    required IconData icon,
    required String title,
    String? hint,
    int selected = 0,
    VoidCallback? onClear,
    required List<Widget> children,
    Widget? footer,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line),
        boxShadow: c.dark ? null : c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: selected > 0 ? c.accentWash : c.fill,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(
                  icon,
                  size: 14,
                  color: selected > 0 ? c.accent : c.sub,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              if (hint != null) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  hint,
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
              if (selected > 0) ...<Widget>[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: c.accentWash,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$selected',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: c.accent,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (selected > 0 && onClear != null)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 2,
                    ),
                    child: Text(
                      '清除',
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
          const SizedBox(height: 10),
          Wrap(spacing: 7, runSpacing: 7, children: children),
          if (footer != null) ...<Widget>[
            const SizedBox(height: 4),
            footer,
          ],
        ],
      ),
    );
  }

  Widget _bottomBar(AppColors c) {
    final label = _counting
        ? '统计中…'
        : (_total == null ? '查看书本' : '查看 $_total 本');
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border(top: BorderSide(color: c.line, width: 0.8)),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: c.dark ? 0.25 : 0.04),
            offset: const Offset(0, -2),
            blurRadius: 10,
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _selectedCount == 0 ? '未设条件' : '已选 $_selectedCount 项',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: _selectedCount == 0 ? c.sub : c.ink,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 150,
                height: 42,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(_filter),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    foregroundColor: const Color(0xFFFFFFFF),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (_counting) ...<Widget>[
                        const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Color(0xFFFFFFFF),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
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
    );
  }
}

/// 卡片底部的「展开其余 N 个 / 收起」文字按钮
class _MoreToggle extends StatelessWidget {
  const _MoreToggle({
    required this.label,
    required this.expanded,
    required this.onTap,
    required this.colors,
  });

  final String label;
  final bool expanded;
  final VoidCallback onTap;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final fg = c.dark ? c.accentLight : c.accent;
    return Align(
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 17,
                color: fg,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 筛选选项：未选是浅底细边（不是一大片描边胶囊），选中是主色浅底 + 描边 + ✓
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.active,
    required this.onTap,
    required this.colors,
    this.count,
    this.icon,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final AppColors colors;
  final int? count;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final fg = active
        ? (c.dark ? c.accentLight : c.accent)
        : c.text2;
    final showCount = count != null && count! > 0;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 130),
        height: 32,
        padding: EdgeInsets.fromLTRB(active ? 8 : 11, 0, 11, 0),
        decoration: BoxDecoration(
          color: active ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: active
                ? c.accent.withValues(alpha: c.dark ? 0.55 : 0.45)
                : c.line,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (active) ...<Widget>[
              Icon(Icons.check_rounded, size: 13, color: fg),
              const SizedBox(width: 3),
            ] else if (icon != null) ...<Widget>[
              Icon(icon, size: 13, color: c.sub),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: fg,
                height: 1.1,
              ),
            ),
            if (showCount) ...<Widget>[
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: active ? fg.withValues(alpha: 0.72) : c.muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 已选汇总里的可移除小标签：主色浅底 + 尾部 ✕
class _RemovableChip extends StatelessWidget {
  const _RemovableChip({
    required this.label,
    required this.onTap,
    required this.colors,
  });

  final String label;
  final VoidCallback onTap;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.fromLTRB(9, 0, 6, 0),
        decoration: BoxDecoration(
          color: c.accentWash,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.accent.withValues(alpha: 0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: c.dark ? c.accentLight : c.accent,
              ),
            ),
            const SizedBox(width: 3),
            Icon(
              Icons.close_rounded,
              size: 13,
              color: c.dark ? c.accentLight : c.accent,
            ),
          ],
        ),
      ),
    );
  }
}
