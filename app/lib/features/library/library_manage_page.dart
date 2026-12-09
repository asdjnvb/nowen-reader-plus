import 'package:flutter/material.dart';

import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 书库管理页（P11c，admin）。
///
/// 三件事：排序（↑↓ + 保存）、显隐（enabled 开关）、新建 / 删除书库。
/// 排序通过 `PUT /api/admin/library-order {ids:[...]}` 一次保存，
/// 显隐用 `PUT /api/admin/libraries/:id {enabled}` 即时生效。
class LibraryManagePage extends StatefulWidget {
  const LibraryManagePage({super.key});

  @override
  State<LibraryManagePage> createState() => _LibraryManagePageState();
}

class _LibraryManagePageState extends State<LibraryManagePage> {
  bool _started = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _toast = '';

  /// 工作副本：↑↓ 排序只改这里，点「保存排序」才写后端。
  List<LibraryInfo> _libs = const <LibraryInfo>[];
  List<String> _savedOrder = const <String>[];
  bool get _dirty {
    if (_savedOrder.length != _libs.length) return true;
    for (var i = 0; i < _libs.length; i++) {
      if (_savedOrder[i] != _libs[i].id) return true;
    }
    return false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  ApiClient get _api => SessionScope.of(context).api;

  void _flash(String msg) {
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = '');
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final libs = await _api.adminLibraries();
      if (!mounted) return;
      // 按后端 sortOrder 排（admin 接口已带 sortOrder 字段）
      final sorted = <LibraryInfo>[...libs]
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      setState(() {
        _libs = sorted;
        _savedOrder = sorted.map((l) => l.id).toList(growable: false);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.statusCode == 403
            ? '书库管理需要管理员权限，当前账号不是管理员'
            : e.message;
        _loading = false;
      });
    }
  }

  void _move(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _libs.length) return;
    setState(() {
      final list = <LibraryInfo>[..._libs];
      final item = list.removeAt(index);
      list.insert(target, item);
      _libs = list;
    });
  }

  Future<void> _saveOrder() async {
    if (_saving || !_dirty) return;
    setState(() => _saving = true);
    try {
      await _api.reorderLibraries(_libs.map((l) => l.id).toList());
      if (!mounted) return;
      setState(() {
        _savedOrder = _libs.map((l) => l.id).toList(growable: false);
        _saving = false;
      });
      _flash('书库顺序已保存，首页与筛选页同步更新');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _flash('保存失败：${e.message}');
    }
  }

  void _resetOrder() {
    if (!_dirty) return;
    setState(() {
      final byId = <String, LibraryInfo>{
        for (final l in _libs) l.id: l,
      };
      _libs = _savedOrder.map((id) => byId[id]!).toList(growable: false);
    });
    _flash('已撤销未保存的顺序调整');
  }

  Future<void> _toggleEnabled(LibraryInfo lib) async {
    final next = !lib.enabled;
    setState(() {
      _libs = _libs
          .map((l) => l.id == lib.id
              ? LibraryInfo(
                  id: l.id,
                  name: l.name,
                  type: l.type,
                  comicCount: l.comicCount,
                  shelfCount: l.shelfCount,
                  locked: l.locked,
                  canManage: l.canManage,
                  enabled: next,
                  sortOrder: l.sortOrder,
                  rootPath: l.rootPath,
                  layout: l.layout,
                  scanEnabled: l.scanEnabled,
                )
              : l)
          .toList(growable: false);
    });
    try {
      await _api.updateLibrary(lib.id, <String, dynamic>{'enabled': next});
      _flash(next ? '「${lib.name}」已显示' : '「${lib.name}」已隐藏');
    } on ApiException catch (e) {
      if (!mounted) return;
      // 回滚
      setState(() {
        _libs = _libs
            .map((l) => l.id == lib.id ? _withEnabled(l, lib.enabled) : l)
            .toList(growable: false);
      });
      _flash('操作失败：${e.message}');
    }
  }

  LibraryInfo _withEnabled(LibraryInfo l, bool enabled) => LibraryInfo(
        id: l.id,
        name: l.name,
        type: l.type,
        comicCount: l.comicCount,
        shelfCount: l.shelfCount,
        locked: l.locked,
        canManage: l.canManage,
        enabled: enabled,
        sortOrder: l.sortOrder,
        rootPath: l.rootPath,
        layout: l.layout,
        scanEnabled: l.scanEnabled,
      );

  Future<void> _confirmDelete(LibraryInfo lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书库'),
        content: Text(
          '确定删除「${lib.name}」吗？\n\n'
          '这会从数据库移除该书库及其全部 ${lib.comicCount ?? 0} 本漫画的记录，'
          '磁盘上的源文件不会被删除。此操作不可撤销。',
          style: const TextStyle(height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFD9455F)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _saving = true);
    try {
      await _api.deleteLibrary(lib.id);
      if (!mounted) return;
      _flash('已删除「${lib.name}」');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _flash('删除失败：${e.message}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openCreate() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => _CreateLibraryDialog(api: _api),
    );
    if (created == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: const Text('书库管理'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openCreate,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新建'),
          ),
        ],
      ),
      body: Stack(
        children: <Widget>[
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ErrorBanner(_error!),
              ),
            )
          else
            RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
                children: <Widget>[
                  _buildTipCard(c),
                  const SizedBox(height: 18),
                  SectionTitle('书库顺序', action: '${_libs.length} 项'),
                  _buildOrderCard(c),
                  const SizedBox(height: 10),
                  Text(
                    '当前顺序：${_libs.map((l) => l.name).join(' → ')}',
                    style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  SectionTitle('显隐'),
                  _buildVisibilityCard(c),
                ],
              ),
            ),
          // 底部保存条
          if (!_loading && _error == null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildBottomBar(c),
            ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 84,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  decoration: BoxDecoration(
                    color: c.ink.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _toast,
                    style: TextStyle(fontSize: 12, color: c.card),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTipCard(AppColors c) => Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: c.accentWash.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.accent.withValues(alpha: 0.18)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: c.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(9),
              ),
              alignment: Alignment.center,
              child: Icon(Icons.swap_vert, size: 17, color: c.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '点 ↑ ↓ 调整顺序，保存后首页、书库浮层与筛选页都按同一顺序显示。'
                '显隐开关即时生效。',
                style: TextStyle(fontSize: 12, color: c.text2, height: 1.6),
              ),
            ),
          ],
        ),
      );

  Widget _buildOrderCard(AppColors c) => Container(
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.outer),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: <Widget>[
            for (var i = 0; i < _libs.length; i++)
              _buildOrderRow(c, _libs[i], i),
          ],
        ),
      );

  Widget _buildOrderRow(AppColors c, LibraryInfo lib, int i) => Container(
        decoration: BoxDecoration(
          border: Border(
            bottom: i == _libs.length - 1
                ? BorderSide.none
                : BorderSide(color: c.line),
          ),
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 30,
              child: Text(
                '${i + 1}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            lib.name,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: lib.enabled ? c.ink : c.muted,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: c.fill,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            lib.typeLabel.isEmpty ? '书库' : lib.typeLabel,
                            style: TextStyle(fontSize: 10, color: c.sub),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${lib.comicCount ?? 0} 本${lib.rootPath.isEmpty ? '' : ' · ${lib.rootPath}'}',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: 34,
              child: IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: Icon(
                  Icons.arrow_drop_up,
                  size: 22,
                  color: i == 0 ? c.muted.withValues(alpha: 0.3) : c.sub,
                ),
                onPressed: i == 0 ? null : () => _move(i, -1),
              ),
            ),
            SizedBox(
              width: 34,
              child: IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: Icon(
                  Icons.arrow_drop_down,
                  size: 22,
                  color: i == _libs.length - 1
                      ? c.muted.withValues(alpha: 0.3)
                      : c.sub,
                ),
                onPressed: i == _libs.length - 1 ? null : () => _move(i, 1),
              ),
            ),
          ],
        ),
      );

  Widget _buildVisibilityCard(AppColors c) => Container(
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.outer),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: <Widget>[
            for (var i = 0; i < _libs.length; i++)
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: i == _libs.length - 1
                        ? BorderSide.none
                        : BorderSide(color: c.line),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    const SizedBox(width: 14),
                    Icon(
                      libIcon(_libs[i]),
                      size: 17,
                      color: _libs[i].enabled ? c.accent : c.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '显示「${_libs[i].name}」',
                              style: TextStyle(
                                fontSize: 13,
                                color: _libs[i].enabled ? c.ink : c.sub,
                              ),
                            ),
                            Text(
                              '关闭后书架条和筛选页不再出现该书库',
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Switch(
                      value: _libs[i].enabled,
                      activeThumbColor: c.accent,
                      onChanged: (_) => _toggleEnabled(_libs[i]),
                    ),
                    IconButton(
                      icon: Icon(Icons.delete_outline, size: 18, color: c.muted),
                      onPressed: () => _confirmDelete(_libs[i]),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
          ],
        ),
      );

  IconData libIcon(LibraryInfo lib) {
    if (lib.isNovel) return Icons.menu_book_outlined;
    if (lib.type == 'mixed') return Icons.auto_stories_outlined;
    return Icons.collections_bookmark_outlined;
  }

  Widget _buildBottomBar(AppColors c) => Container(
        decoration: BoxDecoration(
          color: c.card,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: c.ink.withValues(alpha: 0.08),
              blurRadius: 12,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton(
                onPressed: _dirty ? _resetOrder : null,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  side: BorderSide(color: c.line),
                ),
                child: Text('重置', style: TextStyle(fontSize: 14, color: c.sub)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: PrimaryButton(
                label: '保存排序',
                busy: _saving,
                onPressed: _dirty ? _saveOrder : null,
              ),
            ),
          ],
        ),
      );
}

/// 新建书库弹窗：名字 + 类型 + 目录浏览。
class _CreateLibraryDialog extends StatefulWidget {
  const _CreateLibraryDialog({required this.api});

  final ApiClient api;

  @override
  State<_CreateLibraryDialog> createState() => _CreateLibraryDialogState();
}

class _CreateLibraryDialogState extends State<_CreateLibraryDialog> {
  final _nameCtrl = TextEditingController();
  String _type = 'comic';
  String _path = '';
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDir() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => _DirBrowserDialog(api: widget.api, initial: _path),
    );
    if (picked != null) setState(() => _path = picked);
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请填写书库名称');
      return;
    }
    if (_path.isEmpty) {
      setState(() => _error = '请选择服务器目录');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.createLibrary(
        name: name,
        type: _type,
        rootPath: _path,
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      title: const Text('新建书库'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                controller: _nameCtrl,
                decoration: appInputDecoration(context, hint: '例如：轻小说'),
              ),
              const SizedBox(height: 14),
              Text('书库类型', style: TextStyle(fontSize: 12, color: c.sub)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment(value: 'comic', label: Text('漫画')),
                  ButtonSegment(value: 'novel', label: Text('小说')),
                  ButtonSegment(value: 'mixed', label: Text('混合')),
                ],
                selected: <String>{_type},
                onSelectionChanged: (s) => setState(() => _type = s.first),
              ),
              const SizedBox(height: 14),
              Text('服务器目录', style: TextStyle(fontSize: 12, color: c.sub)),
              const SizedBox(height: 6),
              InkWell(
                onTap: _pickDir,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  decoration: BoxDecoration(
                    color: c.fill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.line),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(Icons.folder_open_outlined, size: 18, color: c.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _path.isEmpty ? '点击选择目录…' : _path,
                          style: TextStyle(
                            fontSize: 13,
                            color: _path.isEmpty ? c.sub : c.ink,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Icon(Icons.chevron_right, size: 18, color: c.muted),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '新建后需在网页端或书库详情页触发一次扫描入库。',
                style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                ErrorBanner(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('创建'),
        ),
      ],
    );
  }
}

/// 服务器目录浏览器：逐级浏览，选中当前目录。
class _DirBrowserDialog extends StatefulWidget {
  const _DirBrowserDialog({required this.api, required this.initial});

  final ApiClient api;
  final String initial;

  @override
  State<_DirBrowserDialog> createState() => _DirBrowserDialogState();
}

class _DirBrowserDialogState extends State<_DirBrowserDialog> {
  late String _current = widget.initial;
  List<Map<String, dynamic>> _dirs = const <Map<String, dynamic>>[];
  String? _parent;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _browse();
  }

  Future<void> _browse({String? path}) async {
    if (path != null) _current = path;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.browseDirs(_current);
      final raw = data['dirs'];
      final dirs = raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map((m) => <String, dynamic>{
                    'name': '${m['name'] ?? ''}',
                    'path': '${m['path'] ?? ''}',
                  })
              .toList(growable: false)
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _dirs = dirs;
        _parent = data['parent'] as String?;
        _current = '${data['current'] ?? _current}';
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      title: const Text('选择服务器目录'),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _current.isEmpty ? '（根目录）' : _current,
                style: TextStyle(fontSize: 12, color: c.sub),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 10),
            if (_error != null) ErrorBanner(_error!),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : ListView.builder(
                      itemCount: _dirs.length,
                      itemBuilder: (ctx, i) {
                        final d = _dirs[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(Icons.folder_outlined, size: 18, color: c.accent),
                          title: Text(
                            '${d['name']}',
                            style: TextStyle(fontSize: 13, color: c.ink),
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 16),
                          onTap: () => _browse(path: '${d['path']}'),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _parent == null
              ? null
              : () => _browse(path: _parent),
          child: const Text('上级'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _current),
          child: const Text('选择当前目录'),
        ),
      ],
    );
  }
}
