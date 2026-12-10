import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/theme.dart';

/// 分类选择器的返回值：已有的按 slug 加，新建的只有名字（要先去后端建）。
class CategoryPickResult {
  const CategoryPickResult({required this.slugs, required this.created});

  final List<String> slugs;
  final List<String> created;

  bool get isEmpty => slugs.isEmpty && created.isEmpty;
}

/// 分类选择器。
///
/// 交互按「先挑已有的，实在没有才新建」来：
/// - 打开就把全站分类列出来，输入即时过滤；
/// - 本书已有的分类置灰，避免重复挂；
/// - 输入的内容在已有分类里找不到同名项时，列表顶部才出现「新建分类」。
class CategoryPicker extends StatefulWidget {
  const CategoryPicker._({required this.api, required this.current});

  final ApiClient api;

  /// 本书已有的分类名（置灰用）
  final List<String> current;

  static Future<CategoryPickResult?> show(
    BuildContext context, {
    required ApiClient api,
    required List<String> current,
  }) {
    return showModalBottomSheet<CategoryPickResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CategoryPicker._(api: api, current: current),
    );
  }

  @override
  State<CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<CategoryPicker> {
  final TextEditingController _input = TextEditingController();

  List<FacetItem> _all = const <FacetItem>[];
  bool _loading = true;
  String? _error;

  /// 选中的已有分类 slug
  final Set<String> _picked = <String>{};

  /// 待新建的分类名
  final List<String> _created = <String>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await widget.api.categories();
      if (!mounted) return;
      setState(() {
        _all = list;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  String get _q => _input.text.trim();

  List<FacetItem> get _filtered {
    final q = _q.toLowerCase();
    if (q.isEmpty) return _all;
    final hit = _all
        .where((c) => c.name.toLowerCase().contains(q))
        .toList(growable: false);
    // 前缀命中排前面，其次按书数
    hit.sort((a, b) {
      final ap = a.name.toLowerCase().startsWith(q) ? 0 : 1;
      final bp = b.name.toLowerCase().startsWith(q) ? 0 : 1;
      if (ap != bp) return ap - bp;
      return b.count.compareTo(a.count);
    });
    return hit;
  }

  /// 输入的内容在已有分类里没有同名项时，才允许新建
  bool get _canCreate {
    final q = _q;
    if (q.isEmpty) return false;
    if (_created.contains(q)) return false;
    return !_all.any((c) => c.name.toLowerCase() == q.toLowerCase());
  }

  int get _count => _picked.length + _created.length;

  void _submit() {
    if (_count == 0) return;
    Navigator.pop(
      context,
      CategoryPickResult(
        slugs: _picked.toList(growable: false),
        created: List<String>.from(_created),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final maxH = MediaQuery.of(context).size.height * 0.8;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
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
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
                child: Row(
                  children: <Widget>[
                    Text(
                      '添加分类',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '先选已有，没有才新建',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _input,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  style: TextStyle(fontSize: 14, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜索已有分类，或输入新分类名',
                    hintStyle: TextStyle(fontSize: 13, color: c.muted),
                    prefixIcon: Icon(Icons.search, size: 18, color: c.sub),
                    filled: true,
                    fillColor: c.fill,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.outer),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.outer),
                    ),
                  ),
                ),
              ),
              if (_created.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final name in _created)
                        _chip(
                          c,
                          label: '新建 · $name',
                          onRemove: () => setState(() => _created.remove(name)),
                          dashed: true,
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Flexible(child: _body(c)),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    onPressed: _count == 0 ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: c.accent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      _count == 0 ? '选一个分类' : '加入 $_count 个分类',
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
      ),
    );
  }

  Widget _body(AppColors c) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
        child: Text(
          _error!,
          style: TextStyle(fontSize: 12.5, height: 1.6, color: c.text2),
        ),
      );
    }
    final items = _filtered;
    if (items.isEmpty && !_canCreate) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 30),
        child: Center(
          child: Text(
            '没有匹配的分类',
            style: TextStyle(fontSize: 12.5, color: c.muted),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      children: <Widget>[
        if (_canCreate)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                setState(() {
                  _created.add(_q);
                  _input.clear();
                });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.accent.withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.add_rounded, size: 16, color: c.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '新建分类「$_q」',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.accent,
                        ),
                      ),
                    ),
                    Text(
                      '没有同名的才建议新建',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        for (final item in items) _row(c, item),
      ],
    );
  }

  Widget _row(AppColors c, FacetItem item) {
    final has = widget.current.any(
      (n) => n.toLowerCase() == item.name.toLowerCase(),
    );
    final on = _picked.contains(item.key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: has
            ? null
            : () => setState(() {
                if (on) {
                  _picked.remove(item.key);
                } else {
                  _picked.add(item.key);
                }
              }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: on ? c.accent.withValues(alpha: 0.06) : c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: on ? c.accent.withValues(alpha: 0.4) : c.line,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                has
                    ? Icons.check_circle_outline
                    : (on ? Icons.check_circle : Icons.radio_button_unchecked),
                size: 17,
                color: has ? c.muted : (on ? c.accent : c.muted),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: has ? c.muted : c.ink,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (has)
                Text('已在本书', style: TextStyle(fontSize: 10.5, color: c.muted))
              else if (item.count > 0)
                Text(
                  '${item.count} 本',
                  style: TextStyle(fontSize: 10.5, color: c.sub),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(
    AppColors c, {
    required String label,
    required VoidCallback onRemove,
    bool dashed = false,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(9, 5, 5, 5),
      decoration: BoxDecoration(
        color: c.accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.accent.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 11.5, color: c.accent)),
          const SizedBox(width: 2),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onRemove,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(Icons.close, size: 13, color: c.accent),
            ),
          ),
        ],
      ),
    );
  }
}

/// 标签选择器。
///
/// 后端标签动辄几千条，一次拉全量在本地做匹配，比每敲一个字就打接口快得多：
/// - 输入为空时按书数给热门标签；
/// - 输入时按「完全相同 → 前缀 → 包含」的顺序给相近的已有标签；
/// - 点候选即加入，也可以直接把输入框里的新词加进去。
class TagPicker extends StatefulWidget {
  const TagPicker._({required this.api, required this.current});

  final ApiClient api;

  /// 本书已有的标签名
  final List<String> current;

  static Future<List<String>?> show(
    BuildContext context, {
    required ApiClient api,
    required List<String> current,
  }) {
    return showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TagPicker._(api: api, current: current),
    );
  }

  @override
  State<TagPicker> createState() => _TagPickerState();
}

class _TagPickerState extends State<TagPicker> {
  final TextEditingController _input = TextEditingController();

  List<FacetItem> _all = const <FacetItem>[];
  bool _loading = true;
  String? _error;

  final List<String> _picked = <String>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await widget.api.tags();
      if (!mounted) return;
      final sorted = List<FacetItem>.from(list)
        ..sort((a, b) => b.count.compareTo(a.count));
      setState(() {
        _all = sorted;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  String get _q => _input.text.trim();

  bool _isCurrent(String name) =>
      widget.current.any((n) => n.toLowerCase() == name.toLowerCase());

  /// 相近标签：完全相同 → 前缀 → 包含，同级按书数降序
  List<FacetItem> get _suggestions {
    final q = _q.toLowerCase();
    if (q.isEmpty) {
      return _all
          .where((t) => !_isCurrent(t.name))
          .take(40)
          .toList(growable: false);
    }
    final hit = _all
        .where(
          (t) =>
              t.name.toLowerCase().contains(q) ||
              (t.name.length >= 2 && q.contains(t.name.toLowerCase())),
        )
        .toList(growable: false);
    int rank(FacetItem t) {
      final n = t.name.toLowerCase();
      if (n == q) return 0;
      if (n.startsWith(q)) return 1;
      if (n.contains(q)) return 2;
      return 3;
    }

    final list = List<FacetItem>.from(hit)
      ..sort((a, b) {
        final ra = rank(a);
        final rb = rank(b);
        if (ra != rb) return ra - rb;
        return b.count.compareTo(a.count);
      });
    return list.take(40).toList(growable: false);
  }

  bool get _canAddNew {
    final q = _q;
    if (q.isEmpty) return false;
    if (_picked.any((n) => n.toLowerCase() == q.toLowerCase())) return false;
    if (_all.any((t) => t.name.toLowerCase() == q.toLowerCase())) return false;
    return true;
  }

  void _pick(String name) {
    if (_picked.any((n) => n.toLowerCase() == name.toLowerCase())) return;
    setState(() {
      _picked.add(name);
      _input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final maxH = MediaQuery.of(context).size.height * 0.8;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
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
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
                child: Row(
                  children: <Widget>[
                    Text(
                      '添加标签',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '输入时会给出相近的已有标签',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _input,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (v) {
                    final text = v.trim();
                    if (text.isEmpty) return;
                    // 回车优先落到「同名已有标签」，避免手滑造出重复词条
                    final exact = _all.where(
                      (t) => t.name.toLowerCase() == text.toLowerCase(),
                    );
                    _pick(exact.isNotEmpty ? exact.first.name : text);
                  },
                  style: TextStyle(fontSize: 14, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '输入标签名，回车可新建',
                    hintStyle: TextStyle(fontSize: 13, color: c.muted),
                    prefixIcon: Icon(Icons.search, size: 18, color: c.sub),
                    filled: true,
                    fillColor: c.fill,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.outer),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.outer),
                    ),
                  ),
                ),
              ),
              if (_picked.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final name in _picked)
                        Container(
                          padding: const EdgeInsets.fromLTRB(9, 5, 5, 5),
                          decoration: BoxDecoration(
                            color: c.accent.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: c.accent.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                name,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.accent,
                                ),
                              ),
                              const SizedBox(width: 2),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () =>
                                    setState(() => _picked.remove(name)),
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Icon(
                                    Icons.close,
                                    size: 13,
                                    color: c.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Flexible(child: _body(c)),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    onPressed: _picked.isEmpty
                        ? null
                        : () => Navigator.pop(
                            context,
                            List<String>.from(_picked),
                          ),
                    style: FilledButton.styleFrom(
                      backgroundColor: c.accent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      _picked.isEmpty ? '还没选标签' : '添加 ${_picked.length} 个标签',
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
      ),
    );
  }

  Widget _body(AppColors c) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: <Widget>[
            const CircularProgressIndicator(strokeWidth: 2),
            const SizedBox(height: 12),
            Text('正在读取已有标签…', style: TextStyle(fontSize: 12, color: c.muted)),
          ],
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
        child: Text(
          _error!,
          style: TextStyle(fontSize: 12.5, height: 1.6, color: c.text2),
        ),
      );
    }

    final list = _suggestions;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              _q.isEmpty ? '常用标签' : '相近的已有标签',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: c.sub,
              ),
            ),
            const SizedBox(width: 6),
            if (_q.isNotEmpty)
              Text(
                '${list.length} 个匹配',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_canAddNew)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _pick(_q),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.accent.withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.add_rounded, size: 16, color: c.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '新建标签「$_q」',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (list.isEmpty && !_canAddNew)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                '没有相近的标签，直接输入新名字即可',
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
            ),
          )
        else
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: <Widget>[
              for (final t in list)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _pick(t.name),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _isCurrent(t.name) ? c.line : c.outer,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          t.name,
                          style: TextStyle(
                            fontSize: 12,
                            color: _isCurrent(t.name) ? c.muted : c.text2,
                          ),
                        ),
                        if (t.count > 0) ...<Widget>[
                          const SizedBox(width: 4),
                          Text(
                            '${t.count}',
                            style: TextStyle(fontSize: 9.5, color: c.muted),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
