import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 书库管理页（P11c，admin）。
///
/// 从「只能排序 + 开关」扩成完整的书库后台：
/// - 总览：书库数 / 藏书 / 作品 / 停用数 + 上次扫描，附「全部扫描」「全部显示」
/// - 顺序：↑↓ 调序，一次性 `PUT /api/admin/library-order` 保存
/// - 详情卡：每库一张，直接看路径、扫描结果，就地切「显示 / 参与扫描」
/// - 编辑弹层：改名、改类型、标准/Calibre、作品深度、同作品合并范围、
///   默认可见性、只读锁、多目录增删（全部走 `PUT /api/admin/libraries/:id`）
/// - 单库扫描：`POST /api/libraries/:id/scan`，回写 added / removed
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

  /// 正在扫描 / 正在改开关的书库 id，用来禁用重复点击
  final Set<String> _scanning = <String>{};
  final Set<String> _patching = <String>{};


  bool get _dirty {
    if (_savedOrder.length != _libs.length) return true;
    for (var i = 0; i < _libs.length; i++) {
      if (_savedOrder[i] != _libs[i].id) return true;
    }
    return false;
  }

  int get _totalComics =>
      _libs.fold<int>(0, (sum, l) => sum + (l.comicCount ?? 0));

  int get _totalWorks => _libs.fold<int>(0, (sum, l) => sum + l.shelfCount);

  int get _disabledCount => _libs.where((l) => !l.enabled).length;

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
        _error = e.statusCode == 403 ? '书库管理需要管理员权限，当前账号不是管理员' : e.message;
        _loading = false;
      });
    }
  }

  // ── 排序 ────────────────────────────────────────────────────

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
      final byId = <String, LibraryInfo>{for (final l in _libs) l.id: l};
      _libs = _savedOrder.map((id) => byId[id]!).toList(growable: false);
    });
    _flash('已撤销未保存的顺序调整');
  }

  // ── 单库开关 ────────────────────────────────────────────────

  Future<void> _patch(LibraryInfo lib, Map<String, dynamic> fields) async {
    if (_patching.contains(lib.id)) return;
    setState(() => _patching.add(lib.id));
    try {
      await _api.updateLibrary(lib.id, fields);
      if (!mounted) return;
      // 就地更新，不整页重拉（避免顺序调整被冲掉）
      setState(() {
        _libs = _libs
            .map(
              (l) => l.id == lib.id
                  ? l.copyWith(
                      enabled: fields['enabled'] as bool?,
                      scanEnabled: fields['scanEnabled'] as bool?,
                      name: fields['name'] as String?,
                      type: fields['type'] as String?,
                      layout: fields['layout'] as String?,
                      seriesDepth: fields['seriesDepth'] as int?,
                      editionMergeScope: fields['editionMergeScope'] as String?,
                      defaultAccess: fields['defaultAccess'] as String?,
                      locked: fields['locked'] as bool?,
                      skipScrape: fields['skipScrape'] as bool?,
                      namingRule: fields['namingRule'] is Map
                          ? LibraryNamingRule.fromJson(
                              fields['namingRule'] as Map<String, dynamic>,
                            )
                          : null,
                      rootPath: fields['rootPath'] as String?,
                      rootPaths: (fields['rootPaths'] as List?)
                          ?.map((e) => '$e')
                          .toList(growable: false),
                    )
                  : l,
            )
            .toList(growable: false);
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      _flash('操作失败：${e.message}');
      rethrow;
    } finally {
      if (mounted) setState(() => _patching.remove(lib.id));
    }
  }

  Future<void> _toggleEnabled(LibraryInfo lib) async {
    final next = !lib.enabled;
    final before = _libs;
    setState(() {
      _libs = _libs
          .map((l) => l.id == lib.id ? l.copyWith(enabled: next) : l)
          .toList(growable: false);
    });
    try {
      await _patch(lib, <String, dynamic>{'enabled': next});
      _flash(next ? '「${lib.name}」已显示' : '「${lib.name}」已隐藏');
    } on ApiException {
      if (!mounted) return;
      setState(() => _libs = before);
    }
  }

  Future<void> _toggleScan(LibraryInfo lib) async {
    final next = !lib.scanEnabled;
    final before = _libs;
    setState(() {
      _libs = _libs
          .map((l) => l.id == lib.id ? l.copyWith(scanEnabled: next) : l)
          .toList(growable: false);
    });
    try {
      await _patch(lib, <String, dynamic>{'scanEnabled': next});
      _flash(
        next
            ? '「${lib.name}」已加入自动扫描'
            : '「${lib.name}」已退出自动扫描，库里已有的书不受影响',
      );
    } on ApiException {
      if (!mounted) return;
      setState(() => _libs = before);
    }
  }

  // ── 扫描 ────────────────────────────────────────────────────

  Future<void> _scan(LibraryInfo lib) async {
    if (_scanning.contains(lib.id)) return;
    setState(() => _scanning.add(lib.id));
    try {
      final r = await _api.scanLibrary(lib.id);
      if (!mounted) return;
      final added = r is Map ? (r['added'] as num?)?.toInt() ?? 0 : 0;
      final removed = r is Map ? (r['removed'] as num?)?.toInt() ?? 0 : 0;
      _flash(
        added == 0 && removed == 0
            ? '「${lib.name}」没有变化'
            : '「${lib.name}」新增 $added 本、移除 $removed 本',
      );
      // 扫描后 lastScanAt / comicCount 会变，重拉一次
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _flash('扫描失败：${e.message}');
    } finally {
      if (mounted) setState(() => _scanning.remove(lib.id));
    }
  }

  Future<void> _scanAll() async {
    if (_libs.isEmpty) return;
    final ids = _libs
        .where((l) => l.scanEnabled && !_scanning.contains(l.id))
        .map((l) => l.id)
        .toList(growable: false);
    if (ids.isEmpty) {
      _flash('没有可扫描的书库（都关了自动扫描）');
      return;
    }
    setState(() => _scanning.addAll(ids));
    var added = 0;
    var failed = 0;
    for (final id in ids) {
      try {
        final r = await _api.scanLibrary(id);
        if (r is Map) added += (r['added'] as num?)?.toInt() ?? 0;
      } on ApiException {
        failed++;
      }
    }
    if (!mounted) return;
    setState(() => _scanning.clear());
    _flash(
      failed > 0
          ? '扫描完成：新增 $added 本，$failed 个书库失败'
          : '扫描完成：新增 $added 本',
    );
    await _load();
  }

  Future<void> _enableAll() async {
    final targets = _libs.where((l) => !l.enabled).toList(growable: false);
    if (targets.isEmpty) return;
    setState(() => _libs = _libs
        .map((l) => l.copyWith(enabled: true))
        .toList(growable: false));
    var failed = 0;
    for (final lib in targets) {
      try {
        await _api.updateLibrary(lib.id, <String, dynamic>{'enabled': true});
      } on ApiException {
        failed++;
      }
    }
    if (!mounted) return;
    _flash(failed == 0 ? '${targets.length} 个书库已全部显示' : '$failed 个书库设置失败');
    if (failed > 0) await _load();
  }

  // ── 编辑 / 删除 / 新建 ───────────────────────────────────────

  Future<void> _openEdit(LibraryInfo lib) async {
    final fields = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _LibraryEditSheet(api: _api, lib: lib),
    );
    if (fields == null || fields.isEmpty) return;
    try {
      await _patch(lib, fields);
      if (!mounted) return;
      _flash('「${fields['name'] ?? lib.name}」已保存');
      // 结构类字段可能影响后端归一（如 Calibre 强制深度 1），重拉一次对齐
      if (fields.containsKey('layout') ||
          fields.containsKey('type') ||
          fields.containsKey('rootPaths')) {
        await _load();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      _flash('保存失败：${e.message}');
      await _load();
    }
  }

  Future<void> _confirmDelete(LibraryInfo lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书库'),
        content: Text(
          '确定删除「${lib.name}」吗？\n\n'
          '这会从数据库移除该书库及其全部 ${lib.comicCount ?? 0} 本书的记录，'
          '磁盘上的源文件不会被删除。此操作不可撤销。',
          style: const TextStyle(height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD9455F),
            ),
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

  // ── UI ─────────────────────────────────────────────────────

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
          IconButton(
            tooltip: '全部扫描',
            onPressed: _loading || _scanning.isNotEmpty ? null : _scanAll,
            icon: _scanning.length > 1
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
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
                  _buildOverview(c),
                  const SizedBox(height: 18),
                  SectionTitle('书库顺序', action: '${_libs.length} 项'),
                  _buildOrderCard(c),
                  const SizedBox(height: 10),
                  Text(
                    '当前顺序：${_libs.map((l) => l.name).join(' → ')}',
                    style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  SectionTitle('书库详情', action: '点卡片编辑'),
                  for (final lib in _libs) ...<Widget>[
                    _buildLibraryCard(c, lib),
                    const SizedBox(height: 10),
                  ],
                  if (_libs.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.outer),
                        boxShadow: c.cardShadow,
                      ),
                      child: Text(
                        '还没有书库。点右上角「新建」选一个服务器目录开始。',
                        style: TextStyle(fontSize: 12.5, color: c.sub),
                      ),
                    ),
                ],
              ),
            ),
          if (!_loading && _error == null)
            Positioned(left: 0, right: 0, bottom: 0, child: _buildBottomBar(c)),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 84,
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
                    style: TextStyle(fontSize: 12, color: c.card),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildOverview(AppColors c) => Container(
    padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: c.outer),
      boxShadow: c.cardShadow,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.shelves, size: 17, color: c.accent),
            const SizedBox(width: 7),
            Text(
              '书库总览',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            const Spacer(),
            if (_disabledCount > 0)
              GestureDetector(
                onTap: _enableAll,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: c.accentWash,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Text(
                    '$_disabledCount 个已停用 · 全部显示',
                    style: TextStyle(fontSize: 10.5, color: c.accentDeep),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 13),
        Row(
          children: <Widget>[
            _statCol(c, '${_libs.length}', '书库'),
            _statCol(c, '$_totalComics', '藏书'),
            _statCol(c, '$_totalWorks', '作品'),
            _statCol(c, '${_libs.where((l) => l.scanEnabled).length}', '自动扫描'),
          ],
        ),
        const SizedBox(height: 12),
        Container(height: 1, color: c.line),
        const SizedBox(height: 11),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _scanSummary(),
                style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
              ),
            ),
            const SizedBox(width: 8),
            _miniAction(
              c,
              icon: Icons.sync,
              label: _scanning.isEmpty ? '全部扫描' : '扫描中',
              onTap: _scanning.isEmpty ? _scanAll : null,
            ),
          ],
        ),
      ],
    ),
  );

  /// 最近一次扫描是哪一次（取所有书库里最新的 lastScanAt）
  String _scanSummary() {
    DateTime? latest;
    for (final l in _libs) {
      final t = l.lastScanAt;
      if (t != null && (latest == null || t.isAfter(latest))) latest = t;
    }
    if (latest == null) return '还没有扫描记录，点「全部扫描」把目录索引进书架';
    return '上次扫描 ${_fmtTime(latest)} · 新增合计 '
        '${_libs.fold<int>(0, (s, l) => s + l.lastScanAdded)} 本';
  }

  Widget _statCol(AppColors c, String value, String label) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          value,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: c.ink,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
      ],
    ),
  );

  Widget _miniAction(
    AppColors c, {
    required IconData icon,
    required String label,
    VoidCallback? onTap,
  }) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: onTap == null ? c.fill : c.accentWash,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: onTap == null ? c.muted : c.accentDeep),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: onTap == null ? c.muted : c.accentDeep,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _buildOrderCard(AppColors c) => Container(
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.outer),
      boxShadow: c.cardShadow,
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: <Widget>[
        for (var i = 0; i < _libs.length; i++) _buildOrderRow(c, _libs[i], i),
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(6),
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

  /// 单库详情卡：状态徽章 + 统计 + 路径 + 扫描结果 + 就地开关 + 操作
  Widget _buildLibraryCard(AppColors c, LibraryInfo lib) {
    final scanning = _scanning.contains(lib.id);
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: lib.enabled ? c.outer : c.line),
        boxShadow: c.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () => _openEdit(lib),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 13, 12, 10),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: lib.enabled
                          ? c.accentWash
                          : c.fill,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      _libIcon(lib),
                      size: 18,
                      color: lib.enabled ? c.accentDeep : c.muted,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                lib.name,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            _badge(c, lib.typeLabel.isEmpty ? '书库' : lib.typeLabel),
                            if (lib.isCalibre) ...<Widget>[
                              const SizedBox(width: 4),
                              _badge(c, 'Calibre', tone: _BadgeTone.blue),
                            ],
                            if (lib.locked) ...<Widget>[
                              const SizedBox(width: 4),
                              _badge(c, '只读', tone: _BadgeTone.amber),
                            ],
                            if (lib.skipScrape) ...<Widget>[
                              const SizedBox(width: 4),
                              _badge(c, '跳过刮削', tone: _BadgeTone.grey),
                            ],
                            if (lib.namingRule?.enabled == true) ...<Widget>[
                              const SizedBox(width: 4),
                              _badge(c, '命名规则', tone: _BadgeTone.blue),
                            ],
                            if (!lib.enabled) ...<Widget>[
                              const SizedBox(width: 4),
                              _badge(c, '已停用', tone: _BadgeTone.grey),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${lib.comicCount ?? 0} 本 · ${lib.shelfCount} 部作品 · '
                          '${lib.layoutLabel}',
                          style: TextStyle(fontSize: 11, color: c.sub),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 18, color: c.muted),
                ],
              ),
            ),
          ),
          // 目录（多目录时逐条列，长按复制）
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final p in lib.allPaths)
                  GestureDetector(
                    onLongPress: () async {
                      await Clipboard.setData(ClipboardData(text: p));
                      if (!context.mounted) return;
                      _flash('路径已复制');
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.folder_outlined,
                            size: 12,
                            color: c.muted,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              p,
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  lib.lastScanAt == null
                      ? '从未扫描'
                      : '上次扫描 ${_fmtTime(lib.lastScanAt!)} · '
                            '新增 ${lib.lastScanAdded} / 共 ${lib.lastScanTotal}',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: c.line),
          // 就地开关
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 8, 2),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: _inlineSwitch(
                    c,
                    label: '显示',
                    value: lib.enabled,
                    onChanged: _patching.contains(lib.id)
                        ? null
                        : () => _toggleEnabled(lib),
                  ),
                ),
                Expanded(
                  child: _inlineSwitch(
                    c,
                    label: '自动扫描',
                    value: lib.scanEnabled,
                    onChanged: _patching.contains(lib.id)
                        ? null
                        : () => _toggleScan(lib),
                  ),
                ),
              ],
            ),
          ),
          Container(height: 1, color: c.line),
          // 操作
          Row(
            children: <Widget>[
              _cardAction(
                c,
                icon: Icons.edit_outlined,
                label: '编辑',
                onTap: () => _openEdit(lib),
              ),
              _cardAction(
                c,
                icon: scanning ? null : Icons.sync,
                label: scanning ? '扫描中' : '扫描',
                busy: scanning,
                onTap: scanning ? null : () => _scan(lib),
              ),
              _cardAction(
                c,
                icon: Icons.delete_outline,
                label: '删除',
                danger: true,
                onTap: () => _confirmDelete(lib),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _badge(AppColors c, String text, {_BadgeTone tone = _BadgeTone.grey}) {
    final (bg, fg) = switch (tone) {
      _BadgeTone.blue => (
        const Color(0xFF3D7DE0).withValues(alpha: 0.12),
        const Color(0xFF2F63B5),
      ),
      _BadgeTone.amber => (
        const Color(0xFFD99A2B).withValues(alpha: 0.14),
        const Color(0xFF9C6C10),
      ),
      _BadgeTone.grey => (c.fill, c.sub),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text, style: TextStyle(fontSize: 9.5, color: fg)),
    );
  }

  Widget _inlineSwitch(
    AppColors c, {
    required String label,
    required bool value,
    VoidCallback? onChanged,
  }) => Row(
    children: <Widget>[
      Text(label, style: TextStyle(fontSize: 12, color: c.sub)),
      const Spacer(),
      Transform.scale(
        scale: 0.78,
        child: UiSwitch(
          value: value,
          onChanged: onChanged == null ? null : (_) => onChanged(),
        ),
      ),
    ],
  );

  Widget _cardAction(
    AppColors c, {
    IconData? icon,
    required String label,
    VoidCallback? onTap,
    bool busy = false,
    bool danger = false,
  }) => Expanded(
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (busy)
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: c.accent,
                ),
              )
            else
              Icon(
                icon ?? Icons.circle,
                size: 14,
                color: onTap == null
                    ? c.muted
                    : (danger ? const Color(0xFFD9455F) : c.accent),
              ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: onTap == null
                    ? c.muted
                    : (danger ? const Color(0xFFD9455F) : c.sub),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  IconData _libIcon(LibraryInfo lib) {
    if (lib.isNovel) return Icons.menu_book_outlined;
    if (lib.type == 'mixed') return Icons.auto_stories_outlined;
    return Icons.collections_bookmark_outlined;
  }

  Widget _buildBottomBar(AppColors c) => Container(
    decoration: BoxDecoration(
      color: c.card,
      border: Border(top: BorderSide(color: c.line)),
      boxShadow: <BoxShadow>[
        BoxShadow(
          color: const Color(0xFF111827).withValues(alpha: 0.06),
          offset: const Offset(0, -2),
          blurRadius: 12,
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

enum _BadgeTone { grey, blue, amber }

String _fmtTime(DateTime t) {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return '今天 $hm';
  }
  final diff = now.difference(t);
  if (diff.inDays == 1) return '昨天 $hm';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

// ── 编辑弹层 ────────────────────────────────────────────────────

/// 书库编辑：所有字段都是本地状态，点保存才 diff 出改动提交。
///
/// 后端对组合有约束，这里提前在 UI 上做掉：
/// - `novel` 只允许 seriesDepth = 1
/// - `calibre` 强制 seriesDepth = 1，且默认锁定只读
class _LibraryEditSheet extends StatefulWidget {
  const _LibraryEditSheet({required this.api, required this.lib});

  final ApiClient api;
  final LibraryInfo lib;

  @override
  State<_LibraryEditSheet> createState() => _LibraryEditSheetState();
}

class _LibraryEditSheetState extends State<_LibraryEditSheet> {
  late final TextEditingController _nameCtrl = TextEditingController(
    text: widget.lib.name,
  );
  late String _type = widget.lib.type.isEmpty ? 'comic' : widget.lib.type;
  late String _layout = widget.lib.isCalibre ? 'calibre' : 'standard';
  late int _depth = widget.lib.seriesDepth.clamp(1, 8);
  late String _scope = widget.lib.editionMergeScope;
  late String _access = widget.lib.defaultAccess;
  late bool _locked = widget.lib.locked;
  late bool _skipScrape = widget.lib.skipScrape;
  late bool _naming =
      widget.lib.namingRule?.enabled == true;
  late bool _scan = widget.lib.scanEnabled;
  late bool _enabled = widget.lib.enabled;
  late List<String> _paths = <String>[...widget.lib.allPaths];

  String? _error;

  bool get _depthLocked => _type == 'novel' || _layout == 'calibre';

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _addDir() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => _DirBrowserDialog(
        api: widget.api,
        initial: _paths.isEmpty ? '' : _paths.first,
      ),
    );
    if (picked == null || picked.isEmpty) return;
    if (_paths.contains(picked)) {
      setState(() => _error = '这个目录已经在列表里了');
      return;
    }
    setState(() {
      _paths = <String>[..._paths, picked];
      _error = null;
    });
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '书库名称不能为空');
      return;
    }
    if (_paths.isEmpty) {
      setState(() => _error = '至少要保留一个目录');
      return;
    }
    final lib = widget.lib;
    final body = <String, dynamic>{};
    if (name != lib.name) body['name'] = name;
    if (_type != lib.type) body['type'] = _type;
    if (_layout != (lib.isCalibre ? 'calibre' : 'standard')) {
      body['layout'] = _layout;
    }
    if (_depth != lib.seriesDepth) body['seriesDepth'] = _depth;
    if (_scope != lib.editionMergeScope) body['editionMergeScope'] = _scope;
    if (_access != lib.defaultAccess) body['defaultAccess'] = _access;
    if (_locked != lib.locked) body['locked'] = _locked;
    if (_skipScrape != lib.skipScrape) body['skipScrape'] = _skipScrape;
    if (_naming != (lib.namingRule?.enabled == true)) {
      body['namingRule'] = <String, dynamic>{
        'enabled': _naming,
        'stripPrefixRegex': lib.namingRule?.stripPrefixRegex ?? '',
        'stripSuffixRegex': lib.namingRule?.stripSuffixRegex ?? '',
        'translateTitle': lib.namingRule?.translateTitle ?? false,
      };
    }
    if (_scan != lib.scanEnabled) body['scanEnabled'] = _scan;
    if (_enabled != lib.enabled) body['enabled'] = _enabled;
    final before = lib.allPaths;
    final pathsChanged =
        before.length != _paths.length ||
        <int>[for (var i = 0; i < _paths.length; i++) i].any(
          (i) => before[i] != _paths[i],
        );
    if (pathsChanged) {
      body['rootPaths'] = _paths;
      body['rootPath'] = _paths.first;
    }
    if (body.isEmpty) {
      Navigator.pop(context, <String, dynamic>{});
      return;
    }
    Navigator.pop(context, body);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
        decoration: BoxDecoration(
          color: c.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 8),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: c.line,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '编辑书库',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                children: <Widget>[
                  _label(c, '名称'),
                  TextField(
                    controller: _nameCtrl,
                    decoration: appInputDecoration(context, hint: '书库名称'),
                  ),
                  const SizedBox(height: 16),
                  _label(c, '类型'),
                  _seg<String>(
                    c,
                    values: const <String>['comic', 'novel', 'mixed'],
                    labels: const <String>['漫画', '小说', '混合'],
                    selected: _type,
                    onChanged: (v) => setState(() {
                      _type = v;
                      if (_type == 'novel') _depth = 1;
                    }),
                  ),
                  const SizedBox(height: 16),
                  _label(c, '目录结构'),
                  _seg<String>(
                    c,
                    values: const <String>['standard', 'calibre'],
                    labels: const <String>['标准目录', 'Calibre 库'],
                    selected: _layout,
                    onChanged: (v) => setState(() {
                      _layout = v;
                      if (_layout == 'calibre') {
                        _depth = 1;
                        _locked = true;
                      }
                    }),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _layout == 'calibre'
                        ? 'Calibre 库里每个书目录都是独立作品，作品深度不生效，默认只读不改原文件。'
                        : '标准目录按下面的「作品深度」把子目录归到同一部作品。',
                    style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      _label(c, '作品深度'),
                      const SizedBox(width: 8),
                      if (_depthLocked)
                        Text(
                          _type == 'novel' ? '小说库固定 1 层' : 'Calibre 固定 1 层',
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (var d = 1; d <= 8; d++)
                        _chip(
                          c,
                          label: '$d 层',
                          selected: _depth == d,
                          enabled: !_depthLocked,
                          onTap: () => setState(() => _depth = d),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '往下数几层算一部作品。1 层 = 每个子目录一部作品；'
                    '2 层起会把「作品/卷」结构合并成一部。',
                    style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                  _label(c, '同作品合并范围'),
                  _seg<String>(
                    c,
                    values: const <String>['directory', 'library', 'global'],
                    labels: const <String>['按目录', '库内', '全站'],
                    selected: _segScopeValue,
                    onChanged: (v) => setState(() => _scope = v),
                  ),
                  const SizedBox(height: 16),
                  _label(c, '默认可见性'),
                  _seg<String>(
                    c,
                    values: const <String>['private', 'public'],
                    labels: const <String>['仅授权可见', '所有人可见'],
                    selected: _access,
                    onChanged: (v) => setState(() => _access = v),
                  ),
                  const SizedBox(height: 8),
                  _switchRow(
                    c,
                    title: '只读锁',
                    hint: '禁止写回元数据、移动或删除原文件',
                    value: _locked,
                    onChanged: (v) => setState(() => _locked = v),
                  ),
                  _switchRow(
                    c,
                    title: '跳过元数据刮削',
                    hint: '批量/自动刮削时跳过这个库，手动单本刮削不受影响',
                    value: _skipScrape,
                    onChanged: (v) => setState(() => _skipScrape = v),
                  ),
                  _switchRow(
                    c,
                    title: '本子名字命名规则',
                    hint: '入库后按服务端配置的规则清洗书名；规则在服务端「自动化扫描规则」里配置',
                    value: _naming,
                    onChanged: (v) => setState(() => _naming = v),
                  ),
                  _switchRow(
                    c,
                    title: '参与自动扫描',
                    hint: '关掉后定时扫描跳过这个库，已有内容不受影响',
                    value: _scan,
                    onChanged: (v) => setState(() => _scan = v),
                  ),
                  _switchRow(
                    c,
                    title: '在书架显示',
                    hint: '关掉后书架条与筛选页不再出现该书库',
                    value: _enabled,
                    onChanged: (v) => setState(() => _enabled = v),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      _label(c, '扫描目录'),
                      const Spacer(),
                      Text(
                        '${_paths.length} 个',
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (var i = 0; i < _paths.length; i++)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.fromLTRB(11, 9, 4, 9),
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.line),
                        boxShadow: c.cardShadow,
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            i == 0
                                ? Icons.home_outlined
                                : Icons.folder_outlined,
                            size: 15,
                            color: c.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  _paths[i],
                                  style: TextStyle(fontSize: 12, color: c.ink),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (i == 0)
                                  Text(
                                    '主目录',
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      color: c.muted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.remove_circle_outline,
                              size: 17,
                              color: _paths.length <= 1 ? c.muted : c.sub,
                            ),
                            onPressed: _paths.length <= 1
                                ? null
                                : () => setState(() => _paths.removeAt(i)),
                          ),
                        ],
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _addDir,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('添加目录'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      side: BorderSide(color: c.line),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 12),
                    ErrorBanner(_error!),
                  ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
              decoration: BoxDecoration(
                color: c.card,
                border: Border(top: BorderSide(color: c.line)),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        side: BorderSide(color: c.line),
                      ),
                      child: Text(
                        '取消',
                        style: TextStyle(fontSize: 14, color: c.sub),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        backgroundColor: c.accent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('保存', style: TextStyle(fontSize: 14)),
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

  /// 后端 editionMergeScope 认 directory / library / global，
  /// 但库里存的可能是空串，这里给个兜底值，避免 SegmentedButton 无选中项报错。
  String get _segScopeValue => switch (_scope) {
    'library' => 'library',
    'global' => 'global',
    _ => 'directory',
  };

  Widget _label(AppColors c, String text) => Text(
    text,
    style: TextStyle(fontSize: 12, color: c.sub, fontWeight: FontWeight.w500),
  );

  Widget _seg<T>(AppColors c, {
    required List<T> values,
    required List<String> labels,
    required T selected,
    required ValueChanged<T> onChanged,
  }) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: SegmentedButton<T>(
      segments: <ButtonSegment<T>>[
        for (var i = 0; i < values.length; i++)
          ButtonSegment<T>(value: values[i], label: Text(labels[i])),
      ],
      selected: <T>{selected},
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        textStyle: WidgetStateProperty.all(
          const TextStyle(fontSize: 12.5),
        ),
      ),
      onSelectionChanged: (s) => onChanged(s.first),
    ),
  );

  Widget _chip(
    AppColors c, {
    required String label,
    required bool selected,
    required bool enabled,
    required VoidCallback onTap,
  }) => GestureDetector(
    onTap: enabled ? onTap : null,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: selected ? c.accentWash : c.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: selected ? c.accent : c.line),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: !enabled
              ? c.muted
              : (selected ? c.accentDeep : c.sub),
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    ),
  );

  Widget _switchRow(
    AppColors c, {
    required String title,
    required String hint,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: TextStyle(fontSize: 13, color: c.ink)),
              Text(
                hint,
                style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
              ),
            ],
          ),
        ),
        Transform.scale(
          scale: 0.85,
          child: UiSwitch(
            value: value,
            onChanged: onChanged,
          ),
        ),
      ],
    ),
  );
}

// ── 新建书库 ────────────────────────────────────────────────────

/// 新建书库弹窗：名字 + 类型 + 目录浏览。其余字段建完在编辑弹层里调。
class _CreateLibraryDialog extends StatefulWidget {
  const _CreateLibraryDialog({required this.api});

  final ApiClient api;

  @override
  State<_CreateLibraryDialog> createState() => _CreateLibraryDialogState();
}

class _CreateLibraryDialogState extends State<_CreateLibraryDialog> {
  final _nameCtrl = TextEditingController();
  String _type = 'comic';
  String _layout = 'standard';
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
        layout: _layout,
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
              Text('目录结构', style: TextStyle(fontSize: 12, color: c.sub)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment(value: 'standard', label: Text('标准目录')),
                  ButtonSegment(value: 'calibre', label: Text('Calibre 库')),
                ],
                selected: <String>{_layout},
                onSelectionChanged: (s) => setState(() => _layout = s.first),
              ),
              const SizedBox(height: 14),
              Text('服务器目录', style: TextStyle(fontSize: 12, color: c.sub)),
              const SizedBox(height: 6),
              InkWell(
                onTap: _pickDir,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: c.fill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.line),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.folder_open_outlined,
                        size: 18,
                        color: c.accent,
                      ),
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
                '创建后可在「书库详情」里继续调作品深度、合并范围、多目录，'
                '并直接点「扫描」入库。',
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
                .map(
                  (m) => <String, dynamic>{
                    'name': '${m['name'] ?? ''}',
                    'path': '${m['path'] ?? ''}',
                  },
                )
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
                borderRadius: BorderRadius.circular(8),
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
                          leading: Icon(
                            Icons.folder_outlined,
                            size: 18,
                            color: c.accent,
                          ),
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
          onPressed: _parent == null ? null : () => _browse(path: _parent),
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
