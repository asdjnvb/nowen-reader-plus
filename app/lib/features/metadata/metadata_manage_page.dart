import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// P11d「标签 / 分类 / 原作管理」。
///
/// 后端已经提供 rename / merge / delete / color 等接口，
/// 这里只做编排：三类词条共用一个分段 + 搜索 + 单项操作面板 + 批量工具。
class MetadataManagePage extends StatefulWidget {
  const MetadataManagePage({super.key});

  @override
  State<MetadataManagePage> createState() => _MetadataManagePageState();
}

enum _Kind { category, tag, publisher }

class _MetadataManagePageState extends State<MetadataManagePage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  List<FacetItem> _categories = const <FacetItem>[];
  List<FacetItem> _tags = const <FacetItem>[];
  List<FacetItem> _publishers = const <FacetItem>[];
  _Kind _kind = _Kind.tag;
  String _query = '';
  bool _desc = true;
  final TextEditingController _search = TextEditingController();

  bool get _admin => SessionScope.of(context).user?.isAdmin ?? false;

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      if (mounted) setState(() => _query = _search.text.trim());
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = SessionScope.of(context).api;
    try {
      final results = await Future.wait<List<FacetItem>>(
        <Future<List<FacetItem>>>[
          api.categories(),
          api.tags(),
          api.publishers(),
        ],
      );
      if (!mounted) return;
      setState(() {
        _categories = results[0];
        _tags = results[1];
        _publishers = results[2];
        _loading = false;
      });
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

  List<FacetItem> get _current => switch (_kind) {
    _Kind.category => _categories,
    _Kind.tag => _tags,
    _Kind.publisher => _publishers,
  };

  List<FacetItem> get _visible {
    final q = _query.toLowerCase();
    final items = _current
        .where((f) => q.isEmpty || f.name.toLowerCase().contains(q))
        .toList(growable: false);
    items.sort(
      (a, b) => _desc ? b.count.compareTo(a.count) : a.count.compareTo(b.count),
    );
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: const Text(
          '标签 / 分类 / 原作',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _admin ? () => _create() : null,
            icon: const Icon(Icons.add, size: 17),
            label: const Text('新建', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: c.accent,
        child: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : _error != null
            ? ListView(
                padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
                children: <Widget>[
                  ErrorBanner(_error!),
                  const SizedBox(height: 16),
                  PrimaryButton(label: '重试', onPressed: _load),
                ],
              )
            : _buildBody(c),
      ),
    );
  }

  Widget _buildBody(AppColors c) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: <Widget>[
        _infoCard(c),
        const SizedBox(height: 14),
        Row(
          children: <Widget>[
            for (final k in _Kind.values)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: k.index == 0 ? 0 : 6),
                  child: _kindChip(k, c),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _search,
          decoration: appInputDecoration(context, hint: '搜索词条，回车可新建'),
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _admin ? _create(prefill: _query) : null,
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '${_visible.length} 项',
              style: TextStyle(fontSize: 12, color: c.sub),
            ),
            InkWell(
              onTap: () => setState(() => _desc = !_desc),
              child: Row(
                children: <Widget>[
                  Text(
                    _desc ? '按数量倒序' : '按数量正序',
                    style: TextStyle(fontSize: 12, color: c.accent),
                  ),
                  const Icon(Icons.swap_vert, size: 16),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (!_admin)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '当前账号不是管理员，只能查看词条；新建 / 改名 / 合并 / 删除需要管理员权限。',
              style: TextStyle(fontSize: 12, color: c.sub, height: 1.6),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
          child: _visible.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: Text(
                      _query.isEmpty ? '还没有词条' : '没有匹配的词条，回车可新建',
                      style: TextStyle(fontSize: 12.5, color: c.sub),
                    ),
                  ),
                )
              : Column(
                  children: <Widget>[
                    for (var i = 0; i < _visible.length && i < 300; i++)
                      _FacetRow(
                        item: _visible[i],
                        kind: _kind,
                        last: i == _visible.length - 1 || i == 299,
                        colors: c,
                        onTap: _admin ? () => _openActions(_visible[i]) : null,
                      ),
                  ],
                ),
        ),
        if (_visible.length > 300)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '仅显示前 300 项，用上方搜索框定位',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
          ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '批量工具',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            Text('仅管理员', style: TextStyle(fontSize: 11.5, color: c.muted)),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
          child: Column(
            children: <Widget>[
              _ToolRow(
                icon: Icons.translate_outlined,
                title: '繁简统一',
                hint: '按站点配置批量刷标签名，已存在的目标自动合并',
                colors: c,
                onTap: _admin ? _convertScript : null,
              ),
              _ToolRow(
                icon: Icons.merge_type_outlined,
                title: '合并重复项',
                hint: '把「少年漫画 / 少年漫畫」这类别名并入主项',
                colors: c,
                onTap: _admin ? _mergeDuplicate : null,
              ),
              _ToolRow(
                icon: Icons.cleaning_services_outlined,
                title: '清理未使用项',
                hint:
                    '删除 ${_current.where((f) => f.count == 0).length} 个 0 引用的词条',
                colors: c,
                onTap: _admin ? _cleanUnused : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton(
                onPressed: () => context.go('/library'),
                child: const Text('去筛选页验证', style: TextStyle(fontSize: 13)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: _load,
                child: const Text('刷新统计', style: TextStyle(fontSize: 13)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'GET /api/tags · /api/categories · /api/publishers',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 10.5, color: c.muted),
        ),
      ],
    );
  }

  Widget _infoCard(AppColors c) => Container(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.accent.withValues(alpha: 0.25)),
      boxShadow: c.cardShadow,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          c.accent.withValues(alpha: c.dark ? 0.07 : 0.045),
          c.card,
        ],
        stops: const <double>[0, 0.72],
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: c.accentWash,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.sell_outlined, size: 18, color: c.accent),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            '三类实体都在这里管理：分类（Comic.genre）· 标签（Tag 表）· 原作（Comic.publisher）。改名 / 合并会批量刷新已引用书籍，全部在 App 内完成。',
            style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.65),
          ),
        ),
      ],
    ),
  );

  Widget _kindChip(_Kind k, AppColors c) {
    final active = k == _kind;
    final items = switch (k) {
      _Kind.category => _categories,
      _Kind.tag => _tags,
      _Kind.publisher => _publishers,
    };
    final label = switch (k) {
      _Kind.category => '分类',
      _Kind.tag => '标签',
      _Kind.publisher => '原作',
    };
    return InkWell(
      onTap: () => setState(() => _kind = k),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? c.accent.withValues(alpha: 0.35) : c.line,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? c.accentDeep : c.text2,
              ),
            ),
            Text(
              '${items.length}',
              style: TextStyle(
                fontSize: 9.5,
                color: active ? c.accent : c.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 单项操作

  Future<void> _openActions(FacetItem item) async {
    final c = context.colors;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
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
                item.name,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$_kindLabel · ${item.count} 本引用',
                style: TextStyle(fontSize: 11.5, color: c.sub),
              ),
              const SizedBox(height: 12),
              _SheetAction(
                icon: Icons.edit_outlined,
                label: '重命名',
                hint: _kind == _Kind.category
                    ? '批量同步已引用书籍的分类'
                    : '批量同步已引用书籍的对应字段',
                colors: c,
                onTap: () {
                  Navigator.pop(sheetContext);
                  _rename(item);
                },
              ),
              if (_kind == _Kind.tag)
                _SheetAction(
                  icon: Icons.palette_outlined,
                  label: '修改颜色',
                  hint: '仅标签可用，写入 Tag 表',
                  colors: c,
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _pickColor(item);
                  },
                ),
              if (_kind != _Kind.category)
                _SheetAction(
                  icon: Icons.merge_type_outlined,
                  label: '合并到…',
                  hint: '选一个主项，其余别名引用全部并入',
                  colors: c,
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _mergeOne(item);
                  },
                ),
              _SheetAction(
                icon: Icons.delete_outline,
                label: '删除该词条',
                hint: '删除后不可恢复，引用它的书籍会失去该标记',
                colors: c,
                danger: true,
                onTap: () {
                  Navigator.pop(sheetContext);
                  _deleteOne(item);
                },
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(sheetContext),
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String get _kindLabel => switch (_kind) {
    _Kind.category => '分类',
    _Kind.tag => '标签',
    _Kind.publisher => '原作',
  };

  Future<void> _rename(FacetItem item) async {
    final value = await _askText(
      title: '重命名$_kindLabel',
      hint: '输入新名称',
      initial: item.name,
      action: '重命名',
    );
    if (value == null || value.isEmpty || value == item.name) return;
    await _run(() async {
      final api = SessionScope.of(context).api;
      switch (_kind) {
        case _Kind.category:
          await api.updateCategory(item.key, name: value);
        case _Kind.tag:
          await api.renameTag(item.name, value);
        case _Kind.publisher:
          await api.renamePublisher(item.name, value);
      }
    }, success: '已重命名，${item.count} 本引用已同步');
  }

  Future<void> _pickColor(FacetItem item) async {
    const colors = <String>[
      'default',
      '#4F46E5',
      '#0E9F6E',
      '#F59E0B',
      '#EF4444',
      '#8B5CF6',
    ];
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('标签颜色'),
        children: <Widget>[
          for (final color in colors)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, color),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: color == 'default'
                          ? Colors.grey
                          : _hexColor(color),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(color),
                ],
              ),
            ),
        ],
      ),
    );
    if (value == null) return;
    await _run(
      () => SessionScope.of(context).api.setTagColor(item.name, value),
      success: '颜色已更新',
    );
  }

  Future<void> _deleteOne(FacetItem item) async {
    final ok = await _confirm(
      '删除「${item.name}」？',
      '将影响 ${item.count} 本：这些书会失去该标记。此操作不可恢复。',
      action: '删除',
      danger: true,
    );
    if (!ok) return;
    await _run(() async {
      final api = SessionScope.of(context).api;
      switch (_kind) {
        case _Kind.category:
          await api.deleteCategory(item.key);
        case _Kind.tag:
          await api.deleteTag(item.name);
        case _Kind.publisher:
          await api.deletePublisher(item.name);
      }
    }, success: '已删除');
  }

  Future<void> _mergeOne(FacetItem source) async {
    final target = await _pickTarget(exclude: source.name);
    if (target == null) return;
    final ok = await _confirm(
      '合并到「$target」？',
      '「${source.name}」的 ${source.count} 本引用将并入「$target」，别名会被删除。',
      action: '合并',
    );
    if (!ok) return;
    await _run(() async {
      final api = SessionScope.of(context).api;
      if (_kind == _Kind.tag) {
        await api.mergeTags(<String>[source.name], target);
      } else {
        await api.mergePublishers(<String>[source.name], target);
      }
    }, success: '已合并');
  }

  // ------------------------------------------------------------ 新建

  Future<void> _create({String prefill = ''}) async {
    final name = await _askText(
      title: '新建$_kindLabel',
      hint: '输入名称',
      initial: prefill,
      action: '新建',
    );
    if (name == null || name.isEmpty) return;
    if (_current.any((f) => f.name == name)) {
      _toast('「$name」已存在');
      return;
    }
    if (_kind == _Kind.category) {
      await _run(
        () => SessionScope.of(context).api.createCategory(name),
        success: '分类已创建',
      );
      return;
    }
    final comic = await _pickBook();
    if (comic == null) return;
    await _run(() async {
      final api = SessionScope.of(context).api;
      if (_kind == _Kind.tag) {
        await api.addComicTags(comic.id, <String>[name]);
      } else {
        await api.setComicPublisher(comic.id, name);
      }
    }, success: '已创建并关联到「${comic.title}」');
  }

  Future<ComicBrief?> _pickBook() async {
    final controller = TextEditingController();
    ComicBrief? picked;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = context.colors;
        return StatefulBuilder(
          builder: (context, setState) {
            List<ComicBrief> results = const <ComicBrief>[];
            Future<void> search() async {
              try {
                final page = await SessionScope.of(context).api.comics(
                  page: 1,
                  pageSize: 30,
                  search: controller.text.trim(),
                );
                if (context.mounted) setState(() => results = page.items);
              } on ApiException {
                if (context.mounted)
                  setState(() => results = const <ComicBrief>[]);
              }
            }

            return Dialog(
              child: SizedBox(
                height: 480,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        '选择一本书来关联',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: controller,
                        decoration: appInputDecoration(context, hint: '搜书名'),
                        onSubmitted: (_) => search(),
                      ),
                      const SizedBox(height: 6),
                      TextButton(onPressed: search, child: const Text('搜索')),
                      const SizedBox(height: 6),
                      Expanded(
                        child: ListView.builder(
                          itemCount: results.length,
                          itemBuilder: (_, i) => ListTile(
                            dense: true,
                            title: Text(results[i].title, maxLines: 1),
                            onTap: () {
                              picked = results[i];
                              Navigator.pop(dialogContext);
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    return picked;
  }

  // ------------------------------------------------------------ 批量工具

  Future<void> _convertScript() async {
    var mode = 't2s';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('繁简统一'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                '按站点配置批量刷标签名，目标已存在时会自动合并：',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              for (final option in <String, String>{
                't2s': '繁 → 简',
                's2t': '简 → 繁',
              }.entries)
                RadioMenuable<String>(
                  value: option.key,
                  groupValue: mode,
                  label: option.value,
                  onChanged: (v) => setState(() => mode = v),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('开始'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(
      () => SessionScope.of(context).api.convertTagScript(mode),
      success: '繁简统一完成，统计已刷新',
    );
  }

  Future<void> _mergeDuplicate() async {
    final source = await _askText(
      title: '合并重复项',
      hint: '别名，例如「少年漫畫」',
      action: '下一步',
    );
    if (source == null || source.isEmpty) return;
    final target = await _pickTarget(exclude: source);
    if (target == null) return;
    final ok = await _confirm(
      '把「$source」并入「$target」？',
      '后端会批量改写所有引用，别名本身会消失。',
      action: '合并',
    );
    if (!ok) return;
    await _run(() async {
      final api = SessionScope.of(context).api;
      if (_kind == _Kind.tag) {
        await api.mergeTags(<String>[source], target);
      } else if (_kind == _Kind.publisher) {
        await api.mergePublishers(<String>[source], target);
      } else {
        throw ApiException(ApiErrorKind.server, '分类暂无合并接口，请用重命名处理');
      }
    }, success: '已合并');
  }

  Future<void> _cleanUnused() async {
    final unused = _current.where((f) => f.count == 0).toList();
    if (unused.isEmpty) {
      _toast('没有 0 引用的词条');
      return;
    }
    final ok = await _confirm(
      '清理 ${unused.length} 个未使用词条？',
      '这些词条当前没有被任何书引用，删除后不可恢复。',
      action: '清理',
      danger: true,
    );
    if (!ok) return;
    if (!mounted) return;
    // showDialog 会一直等到弹窗关闭，所以先启动弹窗（不 await），
    // 再用 ValueNotifier 驱动进度；取消只置标志，已写成功的单本不回滚。
    final progress = ValueNotifier<int>(0);
    final cancelled = ValueNotifier<bool>(false);
    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: progress,
        builder: (dialogContext, value, _) => AlertDialog(
          title: const Text('正在清理'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              LinearProgressIndicator(
                value: unused.isEmpty ? 1 : value / unused.length,
              ),
              const SizedBox(height: 10),
              Text(
                '$value / ${unused.length}',
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => cancelled.value = true,
              child: const Text('取消（已完成的不会回滚）'),
            ),
          ],
        ),
      ),
    );

    if (!mounted) return;
    final api = SessionScope.of(context).api;
    var failed = 0;
    var done = 0;
    for (final item in unused) {
      if (cancelled.value) break;
      try {
        switch (_kind) {
          case _Kind.category:
            await api.deleteCategory(item.key);
          case _Kind.tag:
            await api.deleteTag(item.name);
          case _Kind.publisher:
            await api.deletePublisher(item.name);
        }
      } on ApiException {
        failed++;
      }
      done++;
      progress.value = done;
    }
    final wasCancelled = cancelled.value;
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    await dialogFuture;
    progress.dispose();
    cancelled.dispose();
    if (mounted) {
      _toast(
        wasCancelled
            ? '已停止，完成 $done 项'
            : '清理完成：${done - failed} 项，失败 $failed 项',
      );
      _load();
    }
  }

  Future<String?> _pickTarget({required String exclude}) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final c = context.colors;
        return StatefulBuilder(
          builder: (context, setState) {
            final candidates = _current
                .where((f) => f.name != exclude)
                .where(
                  (f) => f.name.toLowerCase().contains(
                    controller.text.toLowerCase(),
                  ),
                )
                .take(50)
                .toList();
            return AlertDialog(
              title: const Text('选择主项'),
              content: SizedBox(
                height: 360,
                child: Column(
                  children: <Widget>[
                    TextField(
                      controller: controller,
                      decoration: appInputDecoration(context, hint: '搜索目标词条'),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: candidates.length,
                        itemBuilder: (_, i) => ListTile(
                          dense: true,
                          title: Text(candidates[i].name, maxLines: 1),
                          subtitle: Text(
                            '${candidates[i].count} 本',
                            style: TextStyle(fontSize: 11, color: c.sub),
                          ),
                          onTap: () =>
                              Navigator.pop(dialogContext, candidates[i].name),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('取消'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<String?> _askText({
    required String title,
    required String hint,
    required String action,
    String initial = '',
  }) async {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: appInputDecoration(context, hint: hint),
          onSubmitted: (_) =>
              Navigator.pop(dialogContext, controller.text.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirm(
    String title,
    String body, {
    required String action,
    bool danger = false,
  }) async {
    final c = context.colors;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(title, style: TextStyle(fontSize: 15, color: c.ink)),
            content: Text(
              body,
              style: TextStyle(fontSize: 12.5, color: c.sub, height: 1.6),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: danger ? const Color(0xFFD9455F) : c.accent,
                ),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String success,
  }) async {
    try {
      await action();
      if (!mounted) return;
      _toast(success);
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      _toast(e.message);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 2000),
        ),
      );
  }

  static Color _hexColor(String value) {
    final hex = value.replaceAll('#', '');
    if (hex.length != 6) return Colors.grey;
    return Color(int.parse('FF$hex', radix: 16));
  }
}

class _FacetRow extends StatelessWidget {
  const _FacetRow({
    required this.item,
    required this.kind,
    required this.last,
    required this.colors,
    required this.onTap,
  });

  final FacetItem item;
  final _Kind kind;
  final bool last;
  final AppColors colors;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          border: last
              ? null
              : Border(
                  bottom: BorderSide(color: c.line.withValues(alpha: 0.7)),
                ),
        ),
        child: Row(
          children: <Widget>[
            if (kind == _Kind.tag) ...<Widget>[
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: item.color.isEmpty || item.color == 'default'
                      ? c.accentLight
                      : _MetadataManagePageState._hexColor(item.color),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
            ] else if (kind == _Kind.category &&
                item.icon.isNotEmpty) ...<Widget>[
              Text(item.icon, style: const TextStyle(fontSize: 15)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: c.ink),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${item.count} 本',
              style: TextStyle(fontSize: 11.5, color: c.sub),
            ),
            const SizedBox(width: 4),
            Icon(Icons.more_vert, size: 16, color: c.muted),
          ],
        ),
      ),
    );
  }
}

class _ToolRow extends StatelessWidget {
  const _ToolRow({
    required this.icon,
    required this.title,
    required this.hint,
    required this.colors,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String hint;
  final AppColors colors;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 18, color: onTap == null ? c.muted : c.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      color: onTap == null ? c.muted : c.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(hint, style: TextStyle(fontSize: 11, color: c.sub)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 16),
          ],
        ),
      ),
    );
  }
}

class _SheetAction extends StatelessWidget {
  const _SheetAction({
    required this.icon,
    required this.label,
    required this.hint,
    required this.colors,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final String hint;
  final AppColors colors;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final color = danger ? const Color(0xFFD9455F) : c.text2;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(label, style: TextStyle(fontSize: 13, color: color)),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: danger ? color.withValues(alpha: 0.75) : c.sub,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 16),
          ],
        ),
      ),
    );
  }
}

class RadioMenuable<T> extends StatelessWidget {
  const RadioMenuable({
    super.key,
    required this.value,
    required this.groupValue,
    required this.label,
    required this.onChanged,
  });

  final T value;
  final T groupValue;
  final String label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => onChanged(value),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: value == groupValue ? Colors.indigo : Colors.grey,
                width: 2,
              ),
            ),
            child: value == groupValue
                ? Center(
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Colors.indigo,
                        shape: BoxShape.circle,
                      ),
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(fontSize: 13)),
        ],
      ),
    ),
  );
}
