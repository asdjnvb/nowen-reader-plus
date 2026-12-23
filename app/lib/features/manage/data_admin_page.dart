import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'manage_ui.dart';

/// 数据管理（管理工具）：存储概览、缓存清理、数据库维护与缩略图维护。
///
/// 对应后端 `/api/admin/storage/*`、`/api/thumbnails/manage`、`/api/cache`。
class DataAdminPage extends StatefulWidget {
  const DataAdminPage({super.key});

  @override
  State<DataAdminPage> createState() => _DataAdminPageState();
}

class _DataAdminPageState extends State<DataAdminPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  bool _busy = false;
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _thumbStats;
  final TextEditingController _cacheMaxCtrl = TextEditingController();
  final TextEditingController _dbMaxCtrl = TextEditingController();
  final TextEditingController _diskFreeCtrl = TextEditingController();

  ApiClient? get _api => SessionScope.of(context).apiOrNull;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  @override
  void dispose() {
    _cacheMaxCtrl.dispose();
    _dbMaxCtrl.dispose();
    _diskFreeCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = _api;
    if (api == null) {
      setState(() {
        _loading = false;
        _error = '未连接到服务器';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        api.storageOverview(fresh: true),
        api.manageThumbnails('stats').catchError(
          (Object _) => <String, dynamic>{},
        ),
      ]);
      if (!mounted) return;
      final data = asMap(results[0]);
      final th = asMap(results[1]);
      final threshold = asMap(data['threshold']);
      setState(() {
        _data = data;
        _thumbStats = th;
        _cacheMaxCtrl.text = '${asIntOf(threshold['cacheMaxMB'])}';
        _dbMaxCtrl.text = '${asIntOf(threshold['dbMaxMB'])}';
        _diskFreeCtrl.text = '${asIntOf(threshold['diskFreeMinMB'])}';
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '加载失败：$e';
      });
    }
  }

  Future<void> _run(String label, Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } on ApiException catch (e) {
      if (mounted) showManageToast(context, e.message);
    } catch (e) {
      if (mounted) showManageToast(context, '操作失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearBucket(String target, String label, int bytes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('清理「$label」'),
        content: Text('将删除约 ${fmtBytesCount(bytes)} 的缓存文件，删除后首次访问会重新生成。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清理', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      final r = await api.clearStorageCache(target: target);
      if (!mounted) return;
      showManageToast(
        context,
        '已删除 ${asIntOf(r['deleted'])} 个文件，释放 ${fmtBytesCount(asIntOf(r['freedBytes']))}',
      );
      await _load();
    });
  }

  Future<void> _clearAllCache() async {
    final cache = asMap(_data?['cache']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理全部缓存'),
        content: Text(
          '将清理缩略图、阅读页与转换缓存，约释放 ${fmtBytesCount(asIntOf(cache['totalBytes']))}。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清理', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      final r = await api.clearStorageCache(target: 'all');
      if (!mounted) return;
      showManageToast(
        context,
        '已删除 ${asIntOf(r['deleted'])} 个文件，释放 ${fmtBytesCount(asIntOf(r['freedBytes']))}',
      );
      await _load();
    });
  }

  Future<void> _advancedClear() async {
    final daysCtrl = TextEditingController();
    final sizeCtrl = TextEditingController();
    bool orphan = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('高级清理'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: daysCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '清理 N 天前的缓存（0 = 不限）',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: sizeCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '清理大于 N MB 的缓存（0 = 不限）',
                  isDense: true,
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: orphan,
                title: const Text('只清理孤立缓存', style: TextStyle(fontSize: 13)),
                onChanged: (v) => setLocal(() => orphan = v ?? false),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('执行', style: TextStyle(color: Color(0xFFE5484D))),
            ),
          ],
        ),
      ),
    );
    final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
    final size = int.tryParse(sizeCtrl.text.trim()) ?? 0;
    daysCtrl.dispose();
    sizeCtrl.dispose();
    if (ok != true || !mounted) return;
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      final r = await api.clearStorageCache(
        target: 'all',
        olderThanDays: days > 0 ? days : null,
        largerThanMB: size > 0 ? size : null,
        orphanOnly: orphan ? true : null,
      );
      if (!mounted) return;
      showManageToast(
        context,
        '已删除 ${asIntOf(r['deleted'])} 个文件，释放 ${fmtBytesCount(asIntOf(r['freedBytes']))}',
      );
      await _load();
    });
  }

  Future<void> _thumbAction(String action, String label) async {
    if (action == 'regenerate-all') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('重新生成全部缩略图'),
          content: const Text('现有缩略图会被清空并逐本重新生成，书架很多时耗时较长。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开始'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      final r = await api.manageThumbnails(action);
      if (!mounted) return;
      showManageToast(
        context,
        action == 'stats'
            ? '已刷新'
            : '$label完成：生成 ${asIntOf(r['generated'])} 个'
                  '${asIntOf(r['failed']) > 0 ? '，失败 ${asIntOf(r['failed'])}' : ''}',
      );
      await _load();
    });
  }

  Future<void> _dbAction(String action, String label) async {
    if (action == 'vacuum') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('执行 VACUUM'),
          content: const Text('会重建数据库回收空间，期间禁止写入，耗时取决于数据库大小。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('继续'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      final r = await api.storageDbAction(action);
      if (!mounted) return;
      String msg;
      if (action == 'integrity') {
        final ok = r['ok'] == true;
        final msgs = asMapList(r['messages']);
        msg = ok
            ? '完整性检查通过（${asIntOf(r['durationMs'])} ms）'
            : '检查到问题：${msgs.map((m) => '${m['message'] ?? m}').join('；')}';
      } else if (action == 'vacuum') {
        final freed = asIntOf(r['freedBytes']);
        msg = 'VACUUM 完成，释放 ${fmtBytesCount(freed)}';
      } else {
        msg = '$label 完成（${asIntOf(r['durationMs'])} ms）';
      }
      showManageToast(context, msg);
      await _load();
    });
  }

  Future<void> _saveThreshold() async {
    final cache = int.tryParse(_cacheMaxCtrl.text.trim()) ?? 0;
    final db = int.tryParse(_dbMaxCtrl.text.trim()) ?? 0;
    final disk = int.tryParse(_diskFreeCtrl.text.trim()) ?? 0;
    await _run('', () async {
      final api = _api;
      if (api == null) return;
      await api.updateStorageThreshold(
        cacheMaxMB: cache,
        dbMaxMB: db,
        diskFreeMinMB: disk,
      );
      if (!mounted) return;
      showManageToast(context, '预警阈值已保存');
      await _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '数据管理',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading || _busy ? null : _load,
            icon: Icon(Icons.refresh_rounded, size: 20, color: c.sub),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _body(c),
    );
  }

  Widget _body(AppColors c) {
    if (_loading && _data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _data == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.cloud_off_outlined, size: 40, color: c.muted),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: c.sub),
              ),
              const SizedBox(height: 14),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final d = _data ?? <String, dynamic>{};
    final cache = asMap(d['cache']);
    final db = asMap(d['database']);
    final disk = asMap(d['disk']);
    final warnings = (d['warnings'] is List)
        ? (d['warnings'] as List).map((e) => '$e').toList()
        : const <String>[];
    final buckets = asMapList(cache['buckets']);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          if (warnings.isNotEmpty) ...<Widget>[
            ManageCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 17,
                        color: Color(0xFFD97706),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '存储用量预警',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final w in warnings)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '· $w',
                        style: TextStyle(fontSize: 12, color: c.sub),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: <Widget>[
              Expanded(
                child: ManageStatTile(
                  label: '缓存占用',
                  value: fmtBytesCount(asIntOf(cache['totalBytes'])),
                  sub: '${asIntOf(cache['fileCount'])} 个文件',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ManageStatTile(
                  label: '数据库',
                  value: fmtBytesCount(asIntOf(db['totalBytes'])),
                  sub:
                      '主库 ${fmtBytesCount(asIntOf(db['mainBytes']))} · WAL ${fmtBytesCount(asIntOf(db['walBytes']))}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: ManageStatTile(
                  label: '磁盘剩余',
                  value: disk['available'] == true
                      ? fmtBytesCount(asIntOf(disk['freeBytes']))
                      : '未知',
                  sub: disk['available'] == true
                      ? '共 ${fmtBytesCount(asIntOf(disk['totalBytes']))}，已用 ${asIntOf(disk['usedPercent'])}%'
                      : '当前平台暂不支持',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ManageStatTile(
                  label: '更新于',
                  value: fmtUnix(asIntOf(d['generatedAt'])),
                  sub: '${buckets.length} 个缓存桶',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ManageCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ManageSectionTitle(
                  '缓存管理',
                  trailing: Text(
                    '${d['dataDir'] ?? ''}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ),
                const SizedBox(height: 4),
                for (final b in buckets)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '${b['label'] ?? b['key'] ?? ''}',
                                style: TextStyle(fontSize: 12.5, color: c.ink),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${fmtBytesCount(asIntOf(b['sizeBytes']))} · ${asIntOf(b['fileCount'])} 文件'
                                '${asIntOf(b['dirCount']) > 0 ? ' · ${asIntOf(b['dirCount'])} 目录' : ''}',
                                style: TextStyle(fontSize: 10.5, color: c.muted),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: _busy ||
                                  b['exists'] != true ||
                                  asIntOf(b['fileCount']) == 0
                              ? null
                              : () => _clearBucket(
                                    '${b['key'] ?? ''}',
                                    '${b['label'] ?? ''}',
                                    asIntOf(b['sizeBytes']),
                                  ),
                          child: const Text('清理', style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    OutlinedButton(
                      onPressed: _busy ? null : _clearAllCache,
                      child: const Text('清理全部缓存', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : _advancedClear,
                      child: const Text('高级清理', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ManageCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const ManageSectionTitle('缩略图与搜索缓存'),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    _miniStat(c, '作品总数', '${asIntOf(_thumbStats?['total'])}'),
                    _miniStat(c, '已缓存', '${asIntOf(_thumbStats?['existing'])}'),
                    _miniStat(c, '缺失', '${asIntOf(_thumbStats?['missing'])}'),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _thumbAction('generate-missing', '生成缺失缩略图'),
                      child: const Text('生成缺失缩略图', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _thumbAction('regenerate-all', '重新生成全部'),
                      child: const Text('重新生成全部', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ManageCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const ManageSectionTitle('数据库维护'),
                const SizedBox(height: 6),
                _kv(c, '文件', '${db['path'] ?? '—'}'),
                _kv(c, 'WAL', fmtBytesCount(asIntOf(db['walBytes']))),
                _kv(c, '可回收空间', '${db['reclaimableMB'] ?? 0} MB'),
                _kv(
                  c,
                  '完整性',
                  db['integrityOK'] == false ? '异常' : '正常 · ${db['journalMode'] ?? ''}',
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    OutlinedButton(
                      onPressed: _busy ? null : () => _dbAction('checkpoint', 'WAL Checkpoint'),
                      child: const Text('WAL Checkpoint', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _dbAction('analyze', 'ANALYZE'),
                      child: const Text('ANALYZE', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _dbAction('vacuum', 'VACUUM'),
                      child: const Text('VACUUM', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _dbAction('integrity', '完整性检查'),
                      child: const Text('完整性检查', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ManageCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const ManageSectionTitle('存储预警阈值（MB，0 = 关闭）'),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _numField(_cacheMaxCtrl, '缓存上限'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _numField(_dbMaxCtrl, '数据库上限'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _numField(_diskFreeCtrl, '磁盘剩余下限'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _busy ? null : _saveThreshold,
                    child: const Text('保存阈值', style: TextStyle(fontSize: 12.5)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(AppColors c, String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: TextStyle(fontSize: 11, color: c.muted)),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: c.ink,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );

  Widget _kv(AppColors c, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 76,
              child: Text(k, style: TextStyle(fontSize: 11.5, color: c.muted)),
            ),
            Expanded(
              child: Text(
                v,
                style: TextStyle(fontSize: 11.5, color: c.sub, height: 1.4),
              ),
            ),
          ],
        ),
      );

  Widget _numField(TextEditingController ctrl, String label) => TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          labelStyle: const TextStyle(fontSize: 11.5),
          border: const OutlineInputBorder(),
        ),
      );
}
