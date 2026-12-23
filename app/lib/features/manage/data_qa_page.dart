import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'manage_ui.dart';

/// 数据巡检（管理工具）：对应后端 `/api/admin/data-qa/*`。
///
/// 检查页数异常、孤立标签/分类、异常阅读会话等；支持干跑预览、执行修复
/// 与重新统计页数。
class DataQaPage extends StatefulWidget {
  const DataQaPage({super.key});

  @override
  State<DataQaPage> createState() => _DataQaPageState();
}

class _DataQaPageState extends State<DataQaPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _summary;
  List<Map<String, dynamic>> _issues = const <Map<String, dynamic>>[];
  String _search = '';
  String _severity = '';
  String _type = '';
  String? _onlyAuto;

  static const Map<String, String> _typeNames = <String, String>{
    'PAGE_COUNT_ZERO': '页数为 0',
    'PAGE_COUNT_NEGATIVE': '页数为负',
    'SESSION_ORPHAN': '孤立阅读会话',
    'SESSION_ZERO_DURATION': '零时长会话',
    'TOTAL_TIME_ZERO': '总时长为 0',
    'UCS_TOTAL_TIME_ZERO': '累计时长为 0',
    'ORPHAN_TAG': '孤立标签',
    'ORPHAN_CATEGORY': '孤立分类',
  };

  ApiClient? get _api => SessionScope.of(context).apiOrNull;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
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
        api.dataQaSummary(),
        api.dataQaIssues(),
      ]);
      if (!mounted) return;
      setState(() {
        _summary = asMap(results[0]);
        _issues = (results[1] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false);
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

  List<String> get _issueTypes {
    final set = <String>{for (final i in _issues) '${i['issueType'] ?? ''}'};
    set.remove('');
    final list = set.toList()..sort();
    return list;
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _search.trim().toLowerCase();
    return _issues.where((i) {
      if (_severity.isNotEmpty && '${i['severity']}' != _severity) return false;
      if (_type.isNotEmpty && '${i['issueType']}' != _type) return false;
      if (_onlyAuto == 'yes' && i['autoFixable'] != true) return false;
      if (_onlyAuto == 'no' && i['autoFixable'] == true) return false;
      if (q.isEmpty) return true;
      final hay =
          '${i['issueType']} ${i['entityType']} ${i['entityId']} ${i['title'] ?? ''} ${i['message'] ?? ''}'
              .toLowerCase();
      return hay.contains(q);
    }).toList(growable: false);
  }

  Map<String, dynamic> _fixBody({required bool confirm}) {
    final body = <String, dynamic>{
      'issueTypes': _type.isEmpty ? <String>[] : <String>[_type],
      'issueIds': <String>[],
      'fixAll': _type.isEmpty,
    };
    if (confirm) body['confirm'] = true;
    return body;
  }

  Future<void> _preview() async {
    if (_busy) return;
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      final r = await api.dataQaFixPreview(_fixBody(confirm: false));
      if (!mounted) return;
      final plans = asMapList(r['plans']);
      final skipped = asMapList(r['skipped']);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('修复预览（未执行）'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '计划修复 ${asIntOf(r['totalPlanned'])} 项，跳过 ${skipped.length} 项',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 8),
                  for (final p in plans.take(40))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '· [${p['issueType']}] ${p['entityType']}:${p['entityId']} → ${p['action']}  ${p['message'] ?? ''}',
                        style: const TextStyle(fontSize: 11.5, height: 1.4),
                      ),
                    ),
                  if (plans.length > 40)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '… 其余 ${plans.length - 40} 项未列出',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  for (final s in skipped.take(10))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '跳过 ${s['issueId']}: ${s['reason']}',
                        style: const TextStyle(fontSize: 11, color: Color(0xFFD97706)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } on ApiException catch (e) {
      if (mounted) showManageToast(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _executeFix() async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('执行修复'),
        content: Text(
          _type.isEmpty
              ? '将按规则自动修复全部可修复问题，会修改数据库记录。确定继续？'
              : '将修复「${_typeNames[_type] ?? _type}」相关的可修复问题。确定继续？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('执行'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      final r = await api.dataQaFix(_fixBody(confirm: true));
      if (!mounted) return;
      final errors = asMapList(r['errors']);
      final skipped = asMapList(r['skipped']);
      showManageToast(
        context,
        '修复完成：成功 ${asIntOf(r['totalExecuted'])} 项，跳过 ${skipped.length} 项，失败 ${errors.length} 项',
      );
      await _load();
    } on ApiException catch (e) {
      if (mounted) showManageToast(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rescan() async {
    if (_busy) return;
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      final r = await api.dataQaPageCountRescan(<String, dynamic>{
        'confirm': true,
        'limit': 100,
        'includeNegative': true,
      });
      if (!mounted) return;
      showManageToast(
        context,
        '${r['message'] ?? '已提交重算'}（排队 ${asIntOf(r['queued'])} 本）',
      );
      await _load();
    } on ApiException catch (e) {
      if (mounted) showManageToast(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '数据巡检',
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
    if (_loading && _summary == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _summary == null) {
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
    final s = _summary ?? <String, dynamic>{};
    final list = _filtered;
    final red = const Color(0xFFE5484D);
    final amber = const Color(0xFFD97706);
    final blue = const Color(0xFF0EA5E9);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: ManageStatTile(
                  label: '问题总数',
                  value: '${asIntOf(s['totalIssues'])}',
                  tone: asIntOf(s['totalIssues']) > 0 ? null : const Color(0xFF10B981),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ManageStatTile(
                  label: 'P1',
                  value: '${asIntOf(s['p1'])}',
                  tone: asIntOf(s['p1']) > 0 ? red : c.muted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ManageStatTile(
                  label: 'P2',
                  value: '${asIntOf(s['p2'])}',
                  tone: asIntOf(s['p2']) > 0 ? amber : c.muted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ManageStatTile(
                  label: 'P3',
                  value: '${asIntOf(s['p3'])}',
                  tone: asIntOf(s['p3']) > 0 ? blue : c.muted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ManageStatTile(
                  label: '可自动修复',
                  value: '${asIntOf(s['autoFixable'])}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: _busy ? null : _preview,
                icon: const Icon(Icons.visibility_outlined, size: 16),
                label: const Text('修复预览', style: TextStyle(fontSize: 12)),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _executeFix,
                icon: const Icon(Icons.build_circle_outlined, size: 16),
                label: const Text('执行修复', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _rescan,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重新统计页数', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            onChanged: (v) => setState(() => _search = v),
            style: TextStyle(fontSize: 13, color: c.ink),
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索问题类型 / 实体 ID / 说明',
              hintStyle: TextStyle(fontSize: 13, color: c.muted),
              prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.muted),
              filled: true,
              fillColor: c.fill,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                _chip(c, '全部级别', _severity.isEmpty,
                    () => setState(() => _severity = '')),
                _chip(c, 'P1', _severity == 'p1',
                    () => setState(() => _severity = 'p1')),
                _chip(c, 'P2', _severity == 'p2',
                    () => setState(() => _severity = 'p2')),
                _chip(c, 'P3', _severity == 'p3',
                    () => setState(() => _severity = 'p3')),
                _chip(c, '仅可自动修复', _onlyAuto == 'yes',
                    () => setState(() => _onlyAuto = _onlyAuto == 'yes' ? null : 'yes')),
              ],
            ),
          ),
          if (_issueTypes.length > 1) ...<Widget>[
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  _chip(c, '全部类型', _type.isEmpty,
                      () => setState(() => _type = '')),
                  for (final t in _issueTypes)
                    _chip(c, _typeNames[t] ?? t, _type == t,
                        () => setState(() => _type = _type == t ? '' : t)),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (list.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 46),
              child: Column(
                children: <Widget>[
                  Icon(Icons.verified_outlined, size: 38, color: c.muted),
                  const SizedBox(height: 10),
                  Text(
                    _issues.isEmpty ? '没有发现问题，数据状态良好' : '没有匹配的问题',
                    style: TextStyle(fontSize: 13, color: c.muted),
                  ),
                ],
              ),
            )
          else
            for (final issue in list) ...<Widget>[
              _issueCard(c, issue),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }

  Widget _chip(AppColors c, String label, bool on, VoidCallback onTap) {
    final accent = c.dark ? c.accentLight : c.accent;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: on ? accent : c.fill,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: on ? Colors.white : c.sub,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _issueCard(AppColors c, Map<String, dynamic> issue) {
    final sev = '${issue['severity'] ?? ''}';
    final color = sev == 'p1'
        ? const Color(0xFFE5484D)
        : sev == 'p2'
            ? const Color(0xFFD97706)
            : const Color(0xFF0EA5E9);
    final type = '${issue['issueType'] ?? ''}';
    final auto = issue['autoFixable'] == true;
    final cur = '${issue['currentVal'] ?? ''}';
    final exp = '${issue['expectedVal'] ?? ''}';
    return ManageCard(
      padding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  sev.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _typeNames[type] ?? type,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
              if (auto)
                Text(
                  '可自动修复',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            '${issue['message'] ?? ''}',
            style: TextStyle(fontSize: 12, color: c.text2, height: 1.45),
          ),
          if (cur.isNotEmpty || exp.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              '当前：$cur    期望：$exp',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            '${issue['entityType'] ?? ''} · ${issue['entityId'] ?? ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ],
      ),
    );
  }
}
