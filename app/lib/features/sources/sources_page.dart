import 'package:flutter/material.dart';

import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 在线书源管理页（admin）。
///
/// 后端接口齐全：`/api/sources/instances` 增删改启停分组、`/import` 粘贴导入、
/// `/verify` 校验、`/health` 健康、`/cache/stats` 缓存统计。
/// 普通用户在设置页看不到入口，但即便直接进也会被后端 403 挡住。
class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String _toast = '';

  List<SourceInstance> _all = const <SourceInstance>[];
  List<SourceGroupInfo> _groups = const <SourceGroupInfo>[];
  Map<String, dynamic> _cacheStats = const <String, dynamic>{};

  /// 分组筛选：'' = 全部；特殊值 '__enabled' / '__disabled' / '__failed'
  String _filter = '';
  String _query = '';
  bool _showAdult = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  ApiClient get _api => SessionScope.of(context).api;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait(<Future<dynamic>>[
        _api.allSourceInstances(),
        _api.sourceGroups(),
        _api.sourceCacheStats(),
      ]);
      if (!mounted) return;
      setState(() {
        _all = results[0] as List<SourceInstance>;
        _groups = results[1] as List<SourceGroupInfo>;
        _cacheStats = results[2] as Map<String, dynamic>;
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

  void _flash(String msg) {
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = '');
    });
  }

  Future<void> _toggle(SourceInstance s) async {
    setState(() => _busy = true);
    try {
      await _api.setSourceEnabled(s.id, !s.enabled);
      _flash('${s.name} 已${s.enabled ? '停用' : '启用'}');
      await _load();
    } on ApiException catch (e) {
      _flash('操作失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify(SourceInstance s) async {
    setState(() => _busy = true);
    try {
      final r = await _api.verifySource(s.id);
      final ok = r['ok'] == true || r['success'] == true;
      _flash(ok ? '${s.name} 校验通过' : '${s.name} 校验未通过：${r['error'] ?? '未知原因'}');
      await _load();
    } on ApiException catch (e) {
      _flash('校验失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(SourceInstance s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书源'),
        content: Text('确定删除「${s.name}」？此操作不可撤销。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.deleteSource(s.id);
      _flash('已删除 ${s.name}');
      await _load();
    } on ApiException catch (e) {
      _flash('删除失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final text = await Navigator.push<String>(
      context,
      MaterialPageRoute<String>(builder: (_) => const _ImportPage()),
    );
    if (text == null || text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final r = await _api.importSourcesText(text);
      _flash('导入完成：${r['imported'] ?? r['count'] ?? r['added'] ?? 0} 个书源');
      await _load();
    } on ApiException catch (e) {
      _flash('导入失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空在线缓存'),
        content: const Text('清除已缓存的在线章节、目录和图片，下次阅读会重新从书源抓取。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.clearSourceCache();
      _flash('缓存已清空');
      await _load();
    } on ApiException catch (e) {
      _flash('清空失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<SourceInstance> get _visible {
    var list = _all;
    if (!_showAdult) list = list.where((s) => !s.adult).toList(growable: false);
    switch (_filter) {
      case '__enabled':
        list = list.where((s) => s.enabled).toList(growable: false);
        break;
      case '__disabled':
        list = list.where((s) => !s.enabled).toList(growable: false);
        break;
      case '__failed':
        list = list.where((s) => s.failures >= 3).toList(growable: false);
        break;
      case '':
        break;
      default:
        list = list.where((s) => s.group == _filter).toList(growable: false);
    }
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list
          .where(
            (s) =>
                s.name.toLowerCase().contains(q) ||
                s.baseUrl.toLowerCase().contains(q) ||
                s.group.toLowerCase().contains(q),
          )
          .toList(growable: false);
    }
    return list;
  }

  int get _enabledCount => _all.where((s) => s.enabled).length;

  String _bytesLabel(Object? v) {
    if (v is! num) return '0';
    final b = v.toInt();
    if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '$b B';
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
                expandedHeight: 132,
                backgroundColor: c.bg,
                surfaceTintColor: Colors.transparent,
                leading: IconButton(
                  icon: Icon(Icons.arrow_back_ios_new, size: 19, color: c.ink),
                  onPressed: () => context.pop(),
                ),
                title: Text(
                  '在线书源',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                actions: <Widget>[
                  IconButton(
                    icon: Icon(Icons.add, color: c.accent),
                    tooltip: '导入书源',
                    onPressed: _busy ? null : _import,
                  ),
                ],
                flexibleSpace: FlexibleSpaceBar(
                  background: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 78, 20, 0),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: _StatTile(
                            label: '书源总数',
                            value: '${_all.length}',
                            color: c.accent,
                            c: c,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _StatTile(
                            label: '启用中',
                            value: '$_enabledCount',
                            color: const Color(0xFF10B981),
                            c: c,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _StatTile(
                            label: '分组',
                            value: '${_groups.length}',
                            color: const Color(0xFFF59E0B),
                            c: c,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_loading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (_error != null)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        ErrorBanner(_error!),
                        const SizedBox(height: 16),
                        PrimaryButton(label: '重试', onPressed: _load),
                      ],
                    ),
                  ),
                )
              else ...<Widget>[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: TextField(
                      onChanged: (v) => setState(() => _query = v),
                      decoration: InputDecoration(
                        hintText: '搜索书源名称 / 网址 / 分组',
                        hintStyle: TextStyle(fontSize: 13, color: c.muted),
                        prefixIcon: Icon(
                          Icons.search,
                          size: 18,
                          color: c.muted,
                        ),
                        filled: true,
                        fillColor: c.card,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: c.line),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: c.line),
                        ),
                      ),
                      style: TextStyle(fontSize: 13, color: c.ink),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 46,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                      children: <Widget>[
                        _FilterChip(
                          label: '全部 ${_all.length}',
                          active: _filter == '',
                          c: c,
                          onTap: () => setState(() => _filter = ''),
                        ),
                        _FilterChip(
                          label: '启用 $_enabledCount',
                          active: _filter == '__enabled',
                          c: c,
                          onTap: () => setState(() => _filter = '__enabled'),
                        ),
                        _FilterChip(
                          label: '停用 ${_all.length - _enabledCount}',
                          active: _filter == '__disabled',
                          c: c,
                          onTap: () => setState(() => _filter = '__disabled'),
                        ),
                        _FilterChip(
                          label: '异常',
                          active: _filter == '__failed',
                          c: c,
                          onTap: () => setState(() => _filter = '__failed'),
                        ),
                        for (final g in _groups)
                          _FilterChip(
                            label: '${g.name} ${g.count}',
                            active: _filter == g.name,
                            c: c,
                            onTap: () => setState(() => _filter = g.name),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                    child: Row(
                      children: <Widget>[
                        Text(
                          '显示 ${_visible.length} 个书源',
                          style: TextStyle(fontSize: 12, color: c.sub),
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () => setState(() => _showAdult = !_showAdult),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                _showAdult
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                size: 14,
                                color: c.sub,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _showAdult ? '含成人源' : '隐藏成人源',
                                style: TextStyle(fontSize: 12, color: c.sub),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_visible.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        '没有符合条件的书源',
                        style: TextStyle(fontSize: 13, color: c.muted),
                      ),
                    ),
                  )
                else
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _SourceRow(
                        source: _visible[i],
                        c: c,
                        busy: _busy,
                        onToggle: () => _toggle(_visible[i]),
                        onVerify: () => _verify(_visible[i]),
                        onDelete: () => _delete(_visible[i]),
                        onGroup: () async {
                          final g = await Navigator.push<String>(
                            context,
                            MaterialPageRoute<String>(
                              builder: (_) => _GroupEditPage(
                                current: _visible[i].group,
                                groups: _groups.map((x) => x.name).toList(),
                              ),
                            ),
                          );
                          if (g == null) return;
                          setState(() => _busy = true);
                          try {
                            await _api.setSourceGroup(_visible[i].id, g);
                            _flash('分组已更新');
                            await _load();
                          } on ApiException catch (e) {
                            _flash('更新失败：${e.message}');
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                      ),
                      childCount: _visible.length,
                    ),
                  ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
                    child: _CacheCard(
                      stats: _cacheStats,
                      c: c,
                      busy: _busy,
                      onClear: _clearCache,
                      bytesLabel: _bytesLabel,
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

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.color,
    required this.c,
  });

  final String label;
  final String value;
  final Color color;
  final AppColors c;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 12),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Column(
      children: <Widget>[
        Text(
          value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 11, color: c.sub)),
      ],
    ),
  );
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.active,
    required this.c,
    required this.onTap,
  });

  final String label;
  final bool active;
  final AppColors c;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
        decoration: BoxDecoration(
          color: active ? c.accent : c.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? c.accent : c.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: active ? Colors.white : c.text2,
          ),
        ),
      ),
    ),
  );
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.source,
    required this.c,
    required this.busy,
    required this.onToggle,
    required this.onVerify,
    required this.onDelete,
    required this.onGroup,
  });

  final SourceInstance source;
  final AppColors c;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onVerify;
  final VoidCallback onDelete;
  final VoidCallback onGroup;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
    decoration: BoxDecoration(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
      boxShadow: c.cardShadow,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: source.enabled ? c.accentWash : c.fill,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.auto_stories_outlined,
                size: 16,
                color: source.enabled ? c.accent : c.muted,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    source.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${source.baseUrl} · ${source.group.isEmpty ? '未分组' : source.group}',
                    style: TextStyle(fontSize: 11, color: c.sub),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (source.adult)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFF43F5E).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '成人',
                  style: TextStyle(
                    fontSize: 10,
                    color: const Color(0xFFF43F5E),
                  ),
                ),
              ),
            const SizedBox(width: 6),
            IgnorePointer(
              ignoring: busy,
              child: UiSwitch(
                value: source.enabled,
                onChanged: (_) => onToggle(),
              ),
            ),
          ],
        ),
        if (source.failures >= 3)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '连续失败 ${source.failures} 次 · ${source.lastError}',
              style: TextStyle(fontSize: 11, color: const Color(0xFFF43F5E)),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            TextButton.icon(
              onPressed: busy ? null : onGroup,
              icon: Icon(Icons.label_outline, size: 14),
              label: const Text('分组'),
              style: TextButton.styleFrom(
                foregroundColor: c.sub,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
            TextButton.icon(
              onPressed: busy ? null : onVerify,
              icon: Icon(Icons.fact_check_outlined, size: 14),
              label: const Text('校验'),
              style: TextButton.styleFrom(
                foregroundColor: c.sub,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
            TextButton.icon(
              onPressed: busy ? null : onDelete,
              icon: Icon(Icons.delete_outline, size: 14),
              label: const Text('删除'),
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFFF43F5E),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _CacheCard extends StatelessWidget {
  const _CacheCard({
    required this.stats,
    required this.c,
    required this.busy,
    required this.onClear,
    required this.bytesLabel,
  });

  final Map<String, dynamic> stats;
  final AppColors c;
  final bool busy;
  final VoidCallback onClear;
  final String Function(Object?) bytesLabel;

  @override
  Widget build(BuildContext context) {
    int totalBytes = 0;
    int totalEntries = 0;
    for (final key in <String>['contents', 'details', 'images', 'manifests']) {
      final m = stats[key];
      if (m is Map) {
        totalBytes += (m['bytes'] is num) ? (m['bytes'] as num).toInt() : 0;
        totalEntries += (m['entries'] is num)
            ? (m['entries'] as num).toInt()
            : 0;
      }
    }
    return Container(
      padding: const EdgeInsets.all(16),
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
              Icon(Icons.storage_outlined, size: 18, color: c.accent),
              const SizedBox(width: 8),
              Text(
                '在线缓存',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: _CacheStat(
                  label: '正文',
                  value: bytesLabel((stats['contents'] as Map?)?['bytes']),
                  c: c,
                ),
              ),
              Expanded(
                child: _CacheStat(
                  label: '目录',
                  value: bytesLabel((stats['manifests'] as Map?)?['bytes']),
                  c: c,
                ),
              ),
              Expanded(
                child: _CacheStat(
                  label: '图片',
                  value: bytesLabel((stats['images'] as Map?)?['bytes']),
                  c: c,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '共 $totalEntries 条 · ${bytesLabel(totalBytes)}',
            style: TextStyle(fontSize: 12, color: c.sub),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: busy ? null : onClear,
              icon: Icon(Icons.delete_sweep_outlined, size: 16),
              label: const Text('清空缓存'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFF43F5E),
                side: BorderSide(
                  color: const Color(0xFFF43F5E).withValues(alpha: 0.4),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CacheStat extends StatelessWidget {
  const _CacheStat({required this.label, required this.value, required this.c});

  final String label;
  final String value;
  final AppColors c;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Text(
        value,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: c.ink,
        ),
      ),
      Text(label, style: TextStyle(fontSize: 11, color: c.sub)),
    ],
  );
}

/// 粘贴书源 JSON 的页面。
class _ImportPage extends StatefulWidget {
  const _ImportPage();

  @override
  State<_ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<_ImportPage> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        title: const Text('导入书源'),
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, _ctrl.text),
            child: Text(
              '导入',
              style: TextStyle(color: c.accent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '粘贴开源阅读（legado）书源 JSON，支持单个对象或数组。导入后自动分组、不覆盖同名书源。',
              style: TextStyle(fontSize: 13, color: c.sub, height: 1.6),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: TextField(
                controller: _ctrl,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: c.ink,
                ),
                decoration: InputDecoration(
                  hintText: '[{ "bookSourceName": "...", "bookSourceUrl": "...", ... }]',
                  hintStyle: TextStyle(fontSize: 12, color: c.muted),
                  filled: true,
                  fillColor: c.card,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: c.line),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 编辑分组。
class _GroupEditPage extends StatefulWidget {
  const _GroupEditPage({required this.current, required this.groups});

  final String current;
  final List<String> groups;

  @override
  State<_GroupEditPage> createState() => _GroupEditPageState();
}

class _GroupEditPageState extends State<_GroupEditPage> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.current,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final suggestions = widget.groups
        .where((g) => g.isNotEmpty && g != widget.current)
        .toList();
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        title: const Text('编辑分组'),
        backgroundColor: c.bg,
        surfaceTintColor: Colors.transparent,
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
            child: Text(
              '保存',
              style: TextStyle(color: c.accent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _ctrl,
              decoration: InputDecoration(
                hintText: '输入分组名',
                filled: true,
                fillColor: c.card,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: c.line),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text('已有分组', style: TextStyle(fontSize: 13, color: c.sub)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final g in suggestions)
                  GestureDetector(
                    onTap: () => setState(() => _ctrl.text = g),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: c.fill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        g,
                        style: TextStyle(fontSize: 12, color: c.text2),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
