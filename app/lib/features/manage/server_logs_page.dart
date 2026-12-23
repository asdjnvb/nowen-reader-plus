import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'manage_ui.dart';

/// 错误日志（管理工具）：对应后端 `/api/logs` 系列接口。
class ServerLogsPage extends StatefulWidget {
  const ServerLogsPage({super.key});

  @override
  State<ServerLogsPage> createState() => _ServerLogsPageState();
}

class _ServerLogsPageState extends State<ServerLogsPage> {
  static const int _pageSize = 50;

  bool _started = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _logs = const <Map<String, dynamic>>[];
  int _total = 0;
  int _page = 1;
  bool _hasMore = false;
  int? _status;
  String _method = '';

  ApiClient? get _api => SessionScope.of(context).apiOrNull;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reload();
  }

  Future<void> _reload() async {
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
      _page = 1;
    });
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        api.serverLogs(
          page: 1,
          pageSize: _pageSize,
          status: _status,
          method: _method.isEmpty ? null : _method,
        ),
        api.serverLogStats(),
      ]);
      if (!mounted) return;
      final data = asMap(results[0]);
      final logs = asMapList(data['logs']);
      setState(() {
        _logs = logs;
        _total = asIntOf(data['total']);
        _hasMore = logs.length >= _pageSize;
        _stats = asMap(results[1]);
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

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final api = _api;
    if (api == null) return;
    setState(() => _loadingMore = true);
    try {
      final next = _page + 1;
      final data = await api.serverLogs(
        page: next,
        pageSize: _pageSize,
        status: _status,
        method: _method.isEmpty ? null : _method,
      );
      if (!mounted) return;
      final more = asMapList(data['logs']);
      setState(() {
        _logs = <Map<String, dynamic>>[..._logs, ...more];
        _page = next;
        _total = asIntOf(data['total']);
        _hasMore = more.length >= _pageSize;
        _loadingMore = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      showManageToast(context, e.message);
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空错误日志'),
        content: const Text('会清空服务端缓存的全部接口异常记录，不可恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = _api;
    if (api == null) return;
    try {
      await api.clearServerLogs();
      if (!mounted) return;
      await _reload();
      if (!mounted) return;
      showManageToast(context, '错误日志已清空');
    } on ApiException catch (e) {
      if (!mounted) return;
      showManageToast(context, e.message);
    }
  }

  Future<void> _export() async {
    final format = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.copy_rounded, size: 20),
              title: const Text('导出 JSON 到剪贴板'),
              onTap: () => Navigator.of(ctx).pop('json'),
            ),
            ListTile(
              leading: const Icon(Icons.table_chart_outlined, size: 20),
              title: const Text('导出 CSV 到剪贴板'),
              onTap: () => Navigator.of(ctx).pop('csv'),
            ),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    final api = _api;
    if (api == null) return;
    try {
      final text = await api.exportServerLogs(
        status: _status,
        method: _method.isEmpty ? null : _method,
        format: format,
      );
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      showManageToast(context, '已复制 ${format.toUpperCase()} 到剪贴板');
    } on ApiException catch (e) {
      if (!mounted) return;
      showManageToast(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '错误日志',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '导出日志',
            onPressed: _logs.isEmpty ? null : _export,
            icon: Icon(Icons.ios_share_rounded, size: 19, color: c.sub),
          ),
          IconButton(
            tooltip: '清空日志',
            onPressed: _logs.isEmpty ? null : _clearAll,
            icon: Icon(Icons.delete_sweep_outlined, size: 21, color: c.sub),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _reload,
            icon: Icon(Icons.refresh_rounded, size: 20, color: c.sub),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: <Widget>[
          _filterBar(c),
          Expanded(child: _body(c)),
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

  Widget _filterBar(AppColors c) {
    const statuses = <int?>[null, 400, 401, 403, 404, 500];
    const methods = <String>['', 'GET', 'POST', 'PUT', 'DELETE'];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                for (final s in statuses)
                  _chip(c, s == null ? '全部状态' : '$s', _status == s, () {
                    if (_status == s) return;
                    _status = s;
                    _reload();
                  }),
              ],
            ),
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                for (final m in methods)
                  _chip(c, m.isEmpty ? '全部方法' : m, _method == m, () {
                    if (_method == m) return;
                    _method = m;
                    _reload();
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(AppColors c) {
    if (_loading && _logs.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _logs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.inbox_outlined, size: 40, color: c.muted),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: c.sub),
              ),
              const SizedBox(height: 14),
              FilledButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final statusCounts = asMap(_stats?['statusCounts']);
    final methodCounts = asMap(_stats?['methodCounts']);
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        children: <Widget>[
          ManageCard(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      '当前筛选：$_total 条',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const Spacer(),
                    if (_stats != null)
                      Text(
                        '共 ${asIntOf(_stats?['total'])} 条记录',
                        style: TextStyle(fontSize: 11, color: c.muted),
                      ),
                  ],
                ),
                if (statusCounts.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final e in statusCounts.entries)
                        _badge(c, '${e.key} × ${e.value}'),
                      for (final e in methodCounts.entries.take(4))
                        _badge(c, '${e.key} × ${e.value}'),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_logs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 46),
              child: Column(
                children: <Widget>[
                  Icon(Icons.check_circle_outline_rounded,
                      size: 38, color: c.muted),
                  const SizedBox(height: 10),
                  Text(
                    _status == null && _method.isEmpty
                        ? '当前没有错误日志'
                        : '没有匹配的日志',
                    style: TextStyle(fontSize: 13, color: c.muted),
                  ),
                ],
              ),
            )
          else ...<Widget>[
            for (final log in _logs) ...<Widget>[
              _logCard(c, log),
              const SizedBox(height: 8),
            ],
            if (_hasMore)
              Center(
                child: TextButton(
                  onPressed: _loadingMore ? null : _loadMore,
                  child: Text(
                    _loadingMore ? '加载中…' : '加载更多',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _badge(AppColors c, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 10.5,
            color: c.sub,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      );

  Widget _logCard(AppColors c, Map<String, dynamic> log) {
    final status = asIntOf(log['status']);
    final color = status >= 500
        ? const Color(0xFFE5484D)
        : status >= 400
            ? const Color(0xFFD97706)
            : (c.dark ? c.accentLight : c.accent);
    final error = '${log['error'] ?? ''}';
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
                  '$status',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${log['method'] ?? ''}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${log['path'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${log['time'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ),
              Text(
                '${log['clientIP'] ?? ''} · ${log['latency'] ?? ''}',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          if (error.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              error,
              style: TextStyle(fontSize: 11, color: c.sub, height: 1.45),
            ),
          ],
        ],
      ),
    );
  }
}
