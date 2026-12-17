import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 自动化扫描规则（admin）。
///
/// 把后端这组相关能力收在一页里：
///  - 本子名字命名规则（前缀/后缀正则、书名翻译开关、作用方式）
///  - 书名 / 标签繁简（与站点设置共用同一份配置）
///  - 元数据批量翻译（SSE 进度 + 翻译记录）
///  - 规则运行记录 / 手动触发
///
/// 注意 PUT /api/scan-rules 是**整体替换**，保存时必须在 GET 结果上改。
class ScanAutomationPage extends StatefulWidget {
  const ScanAutomationPage({super.key});

  @override
  State<ScanAutomationPage> createState() => _ScanAutomationPageState();
}

class _ScanAutomationPageState extends State<ScanAutomationPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String _toast = '';

  /// GET /api/scan-rules 的完整返回，PUT 时整体回传
  Map<String, dynamic> _rules = <String, dynamic>{};
  Map<String, dynamic> _naming = <String, dynamic>{};
  final TextEditingController _prefixCtrl = TextEditingController();
  final TextEditingController _suffixCtrl = TextEditingController();

  // 繁简
  String _titleScript = 'off';
  String _tagScript = 'off';

  // 书库列表（批量翻译的书库过滤）
  List<LibraryInfo> _libs = const <LibraryInfo>[];
  final Set<String> _selectedLibs = <String>{};

  // 批量翻译
  static const _fields = <(String, String)>[
    ('title', '标题'),
    ('description', '简介'),
    ('genre', '类型'),
    ('series', '系列名'),
    ('collection', '合集名'),
  ];
  final Set<String> _fieldsSel = <String>{'title'};
  String _targetLang = 'zh-CN';
  String? _engine;
  bool _translating = false;
  int _progressDone = 0;
  int _progressTotal = 0;
  String _progressTitle = '';
  Map<String, dynamic>? _translateDone;
  StreamSubscription<List<int>>? _sseSub;
  bool _cancelled = false;

  // 翻译记录
  List<dynamic> _logs = const <dynamic>[];
  Map<String, dynamic> _logStats = <String, dynamic>{};
  int _logTotal = 0;
  String _logStatus = '';
  String _logBatch = '';
  bool _failedOnly = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _sseSub?.cancel();
    _prefixCtrl.dispose();
    _suffixCtrl.dispose();
    super.dispose();
  }

  ApiClient? get _api => SessionScope.of(context).apiOrNull;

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
      final results = await Future.wait([
        api.scanRules(),
        api.siteSettings(),
        api.libraries(),
      ]);
      final rules = results[0] as Map<String, dynamic>;
      final settings = results[1] as Map<String, dynamic>;
      final libs = (results[2] as List<dynamic>).cast<LibraryInfo>();
      final naming = (rules['rules'] is Map)
          ? Map<String, dynamic>.from(rules['rules']['naming'] as Map)
          : <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _rules = rules;
        _naming = naming;
        _prefixCtrl.text = '${naming['stripPrefixRegex'] ?? ''}';
        _suffixCtrl.text = '${naming['stripSuffixRegex'] ?? ''}';
        _titleScript = '${settings['titleScript'] ?? 'off'}';
        _tagScript = '${settings['tagScript'] ?? 'off'}';
        _libs = libs;
        _loading = false;
      });
      await _loadLogs();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadLogs() async {
    final api = _api;
    if (api == null) return;
    try {
      final data = await api.translateLogs(
        batchId: _logBatch,
        status: _logStatus,
        failedOnly: _failedOnly,
        limit: 50,
      );
      if (!mounted) return;
      setState(() {
        _logs = (data['logs'] as List?) ?? const <dynamic>[];
        _logTotal = data['total'] is int ? data['total'] as int : 0;
        _logStats = data['stats'] is Map
            ? Map<String, dynamic>.from(data['stats'] as Map)
            : <String, dynamic>{};
      });
    } catch (_) {}
  }

  void _flash(String msg) {
    if (!mounted) return;
    setState(() => _toast = msg);
    unawaited(Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = '');
    }));
  }

  /// 保存命名规则：在 GET 结果上改 naming 字段，整体 PUT。
  Future<void> _saveNaming() async {
    final api = _api;
    if (api == null) return;
    final prefix = _prefixCtrl.text.trim();
    final suffix = _suffixCtrl.text.trim();
    // 前端先用 RegExp 粗筛，避免保存 400 后用户不知道哪里错
    for (final item in <(String, String)>[
      ('前缀正则', prefix),
      ('后缀正则', suffix),
    ]) {
      if (item.$2.isEmpty) continue;
      try {
        RegExp(item.$2);
      } catch (e) {
        _flash('${item.$1}无效：$e');
        return;
      }
    }
    setState(() => _busy = true);
    try {
      final rules = Map<String, dynamic>.from(_rules['rules'] is Map
          ? _rules['rules'] as Map
          : <String, dynamic>{});
      final naming = Map<String, dynamic>.from(rules['naming'] is Map
          ? rules['naming'] as Map
          : <String, dynamic>{});
      naming
        ..['enabled'] = naming['enabled'] == true
        ..['stripPrefixRegex'] = prefix
        ..['stripSuffixRegex'] = suffix
        ..['translateTitle'] = naming['translateTitle'] == true
        ..['configured'] = true;
      rules['naming'] = naming;
      final res = await api.updateScanRules(rules);
      if (!mounted) return;
      setState(() {
        _rules = res.isNotEmpty ? res : _rules;
        _naming = naming;
        _busy = false;
      });
      _flash('命名规则已保存');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _flash('保存失败：${e.message}');
    }
  }

  /// 保存繁简（只提交两个字段，后端部分更新，不会覆盖其它站点配置）。
  Future<void> _saveScript() async {
    final api = _api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      await api.updateSiteSettings(<String, dynamic>{
        'titleScript': _titleScript,
        'tagScript': _tagScript,
      });
      _flash('繁简设置已保存');
    } on ApiException catch (e) {
      _flash('保存失败：${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 批量翻译：POST 拿到 SSE 字节流，按 `\n\n` 切事件、`data: ` 取 JSON。
  Future<void> _startTranslate() async {
    final api = _api;
    if (api == null) return;
    if (_fieldsSel.isEmpty) {
      _flash('至少勾选一个要翻译的字段');
      return;
    }
    setState(() {
      _translating = true;
      _cancelled = false;
      _progressDone = 0;
      _progressTotal = 0;
      _progressTitle = '';
      _translateDone = null;
    });
    try {
      final stream = await api.translateBatch(
        targetLang: _targetLang,
        fields: _fieldsSel.toList(),
        libraryIds: _selectedLibs.toList(),
        engine: _engine,
      );
      final buffer = StringBuffer();
      _sseSub = stream.listen(
        (chunk) {
          buffer.write(utf8.decode(chunk, allowMalformed: true));
          var text = buffer.toString();
          final events = text.split('\n\n');
          buffer
            ..clear()
            ..write(events.removeLast());
          for (final event in events) {
            if (!event.startsWith('data: ')) continue;
            try {
              final data = jsonDecode(event.substring(6)) as Map<String, dynamic>;
              if (data['type'] == 'done') {
                if (mounted) setState(() => _translateDone = data);
              } else {
                if (mounted) {
                  setState(() {
                    _progressDone = data['current'] is int ? data['current'] as int : _progressDone;
                    _progressTotal = data['total'] is int ? data['total'] as int : _progressTotal;
                    _progressTitle = '${data['title'] ?? ''}';
                  });
                }
              }
            } catch (_) {}
          }
        },
        onError: (Object e) {
          if (!mounted) return;
          setState(() {
            _translating = false;
            _error = '翻译失败：$e';
          });
        },
        onDone: () {
          if (!mounted) return;
          setState(() => _translating = false);
          unawaited(_loadLogs());
        },
        cancelOnError: false,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _error = '翻译失败：${e.message}';
      });
    }
  }

  Future<void> _cancelTranslate() async {
    await _sseSub?.cancel();
    _sseSub = null;
    if (!mounted) return;
    setState(() {
      _translating = false;
      _cancelled = true;
    });
    unawaited(_loadLogs());
  }

  Future<void> _clearLogs(String? batchId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(batchId == null ? '清空全部记录？' : '清空该批次？'),
        content: const Text('记录清空后不可恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final api = _api;
    if (api == null) return;
    try {
      await api.clearTranslateLogs(batchId: batchId);
      _flash('已清空');
      await _loadLogs();
    } on ApiException catch (e) {
      _flash('清空失败：${e.message}');
    }
  }

  Future<void> _applyRules() async {
    final api = _api;
    if (api == null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('立即运行规则？'),
        content: const Text('会按当前规则处理已入库的内容并写回数据库。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await api.applyScanRules();
      _flash('规则已开始运行');
    } on ApiException catch (e) {
      _flash('运行失败：${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.bg,
        elevation: 0,
        title: Text(
          '扫描自动化',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: c.ink),
        ),
        iconTheme: IconThemeData(color: c.ink),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _load,
            icon: Icon(Icons.refresh_rounded, color: c.sub),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.cloud_off_rounded, size: 40, color: c.muted),
                    const SizedBox(height: 12),
                    Text(
                      '加载失败：$_error',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: c.sub),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _load,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          else
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: <Widget>[
                _section(c, '本子名字命名规则', <Widget>[
                  _switchRow(
                    c,
                    title: '启用命名规则',
                    hint: '只对书库管理里勾选了「本子名字命名规则」的书库生效',
                    value: _naming['enabled'] == true,
                    onChanged: (v) => setState(() => _naming['enabled'] = v),
                  ),
                  const SizedBox(height: 14),
                  _field(c, '删除前缀正则', _prefixCtrl, r'例如 ^\[[^\]]*\]\s*'),
                  const SizedBox(height: 12),
                  _field(c, '删除后缀正则', _suffixCtrl, r'例如 \s*\[[^\]]+\].*$'),
                  const SizedBox(height: 12),
                  _switchRow(
                    c,
                    title: '书名翻译成中文',
                    hint: '清洗后再调用翻译引擎，已是中文或失败时保留原名',
                    value: _naming['translateTitle'] == true,
                    onChanged: (v) =>
                        setState(() => _naming['translateTitle'] = v),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '两个正则留空 = 不清洗。正则无效时后端会拒绝保存，避免写坏整库书名。',
                    style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _saveNaming,
                        icon: const Icon(Icons.save_rounded, size: 16),
                        label: Text(_busy ? '保存中…' : '保存规则'),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _applyRules,
                        icon: const Icon(Icons.play_arrow_rounded, size: 16),
                        label: const Text('立即运行'),
                      ),
                    ],
                  ),
                ]),
                _section(c, '书名 / 标签繁简', <Widget>[
                  _scriptGroup(c, '书名繁简', _titleScript, (v) {
                    setState(() => _titleScript = v);
                  }),
                  const SizedBox(height: 12),
                  _scriptGroup(c, '标签繁简', _tagScript, (v) {
                    setState(() => _tagScript = v);
                  }),
                  const SizedBox(height: 10),
                  Text(
                    '只影响新入库内容，已有数据需另行转换。与元数据页共用同一份配置。',
                    style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _saveScript,
                      icon: const Icon(Icons.save_rounded, size: 16),
                      label: Text(_busy ? '保存中…' : '保存繁简'),
                    ),
                  ),
                ]),
                _section(c, '元数据批量翻译', <Widget>[
                  Text(
                    '翻译字段',
                    style: TextStyle(fontSize: 12.5, color: c.ink),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: <Widget>[
                      for (final (key, label) in _fields)
                        FilterChip(
                          label: Text(label),
                          selected: _fieldsSel.contains(key),
                          onSelected: _translating
                              ? null
                              : (on) => setState(() {
                                  if (on) {
                                    _fieldsSel.add(key);
                                  } else {
                                    _fieldsSel.remove(key);
                                  }
                                }),
                          selectedColor: c.accent,
                          backgroundColor: c.fill,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            color: _fieldsSel.contains(key) ? Colors.white : c.sub,
                          ),
                          side: BorderSide(
                            color: _fieldsSel.contains(key) ? c.accent : c.line,
                          ),
                          showCheckmark: false,
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _targetLang,
                          decoration: _inputDec(c, '目标语言'),
                          items: const <String>['zh-CN', 'zh-TW', 'en', 'ja', 'ko']
                              .map(
                                (v) => DropdownMenuItem(value: v, child: Text(v)),
                              )
                              .toList(),
                          onChanged: _translating
                              ? null
                              : (v) => setState(() => _targetLang = v ?? 'zh-CN'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_libs.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '限定书库（不选 = 全部）',
                          style: TextStyle(fontSize: 12.5, color: c.ink),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: <Widget>[
                            for (final lib in _libs)
                              FilterChip(
                                label: Text(lib.name),
                                selected: _selectedLibs.contains(lib.id),
                                onSelected: _translating
                                    ? null
                                    : (on) => setState(() {
                                        if (on) {
                                          _selectedLibs.add(lib.id);
                                        } else {
                                          _selectedLibs.remove(lib.id);
                                        }
                                      }),
                                selectedColor: c.accent,
                                backgroundColor: c.fill,
                                labelStyle: TextStyle(
                                  fontSize: 12,
                                  color: _selectedLibs.contains(lib.id)
                                      ? Colors.white
                                      : c.sub,
                                ),
                                side: BorderSide(
                                  color: _selectedLibs.contains(lib.id)
                                      ? c.accent
                                      : c.line,
                                ),
                                showCheckmark: false,
                              ),
                          ],
                        ),
                      ],
                    ),
                  if (_translating) ...<Widget>[
                    const SizedBox(height: 16),
                    LinearProgressIndicator(
                      value: _progressTotal > 0
                          ? (_progressDone / _progressTotal).clamp(0.0, 1.0)
                          : null,
                      color: c.accent,
                      backgroundColor: c.fill,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '$_progressDone / $_progressTotal · $_progressTitle',
                      style: TextStyle(fontSize: 11, color: c.sub),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _cancelTranslate,
                      icon: const Icon(Icons.stop_rounded, size: 16),
                      label: const Text('取消任务'),
                    ),
                  ],
                  if (_cancelled) ...<Widget>[
                    const SizedBox(height: 10),
                    Text(
                      '已取消本次任务，后台停止继续翻译',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFFE8930C),
                      ),
                    ),
                  ],
                  if (_translateDone != null) ...<Widget>[
                    const SizedBox(height: 10),
                    Text(
                      '完成：成功 ${_translateDone!['translated'] ?? 0} · '
                      '跳过 ${_translateDone!['skipped'] ?? 0} · '
                      '失败 ${_translateDone!['failed'] ?? 0}'
                      '${_translateDone!['cancelled'] == true ? '（已取消）' : ''}',
                      style: TextStyle(fontSize: 11.5, color: c.ink),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: _translating ? null : _startTranslate,
                    icon: const Icon(Icons.translate_rounded, size: 16),
                    label: Text(_translating ? '翻译中…' : '开始批量翻译'),
                  ),
                ]),
                _section(c, '翻译记录', <Widget>[
                  Row(
                    children: <Widget>[
                      _statChip(c, '全部', _logStats['total']),
                      const SizedBox(width: 8),
                      _statChip(c, '成功', _logStats['translated']),
                      const SizedBox(width: 8),
                      _statChip(c, '失败', _logStats['failed']),
                      const SizedBox(width: 8),
                      _statChip(c, '跳过', _logStats['skipped']),
                    ],
                  ),
                  const SizedBox(height: 12),
                  UiSearchCard(
                    height: 40,
                    radius: 8,
                    hint: '搜索批次 ID',
                    controller: TextEditingController(text: _logBatch),
                    onSubmitted: (v) {
                      setState(() => _logBatch = v.trim());
                      unawaited(_loadLogs());
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      FilterChip(
                        label: const Text('只看失败'),
                        selected: _failedOnly,
                        onSelected: (v) {
                          setState(() => _failedOnly = v);
                          unawaited(_loadLogs());
                        },
                        selectedColor: c.accent,
                        backgroundColor: c.fill,
                        labelStyle: TextStyle(
                          fontSize: 12,
                          color: _failedOnly ? Colors.white : c.sub,
                        ),
                        side: BorderSide(
                          color: _failedOnly ? c.accent : c.line,
                        ),
                        showCheckmark: false,
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () => _clearLogs(_logBatch.isEmpty ? null : _logBatch),
                        child: Text(
                          _logBatch.isEmpty ? '清空全部' : '清空该批次',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (_logs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Center(
                        child: Text(
                          '暂无记录，共 $_logTotal 条',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      ),
                    )
                  else
                    for (final log in _logs.take(30))
                      _logRow(c, log as Map<String, dynamic>),
                ]),
                _section(c, '规则运行记录', <Widget>[
                  FutureBuilder<Map<String, dynamic>>(
                    future: _api?.scanRuleLogs(),
                    builder: (context, snap) {
                      final data = snap.data;
                      if (snap.connectionState != ConnectionState.done) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      final logs = data?['logs'] as List? ?? const <dynamic>[];
                      if (logs.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Text(
                            '暂无运行记录',
                            style: TextStyle(fontSize: 12, color: c.muted),
                          ),
                        );
                      }
                      return Column(
                        children: <Widget>[
                          for (final log in logs.take(20))
                            _logRow(c, log as Map<String, dynamic>),
                        ],
                      );
                    },
                  ),
                ]),
              ],
            ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 30,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.ink,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _toast,
                    style: TextStyle(fontSize: 12.5, color: c.bg),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _section(AppColors c, String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(left: 3, bottom: 7),
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 10.5,
                  color: c.sub,
                  letterSpacing: 0.08 * 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.line),
                boxShadow: c.cardShadow,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
          ],
        ),
      );

  Widget _switchRow(
    AppColors c, {
    required String title,
    required String hint,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) =>
      Row(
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
            child: UiSwitch(value: value, onChanged: onChanged),
          ),
        ],
      );

  Widget _field(
    AppColors c,
    String label,
    TextEditingController ctrl,
    String hint,
  ) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 12.5, color: c.ink)),
          const SizedBox(height: 6),
          TextField(
            controller: ctrl,
            style: TextStyle(fontSize: 12, color: c.ink),
            decoration: _inputDec(c, hint),
          ),
        ],
      );

  InputDecoration _inputDec(AppColors c, String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 11, color: c.muted),
        filled: true,
        fillColor: c.fill,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: c.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: c.line),
        ),
      );

  Widget _scriptGroup(
    AppColors c,
    String label,
    String value,
    ValueChanged<String> set,
  ) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 12.5, color: c.ink)),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              for (final mode in const <String>['off', 't2s', 's2t'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(_scriptLabel(mode)),
                    selected: value == mode,
                    onSelected: (_) => set(mode),
                    selectedColor: c.accent,
                    backgroundColor: c.fill,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      color: value == mode ? Colors.white : c.sub,
                    ),
                    side: BorderSide(
                      color: value == mode ? c.accent : c.line,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                    showCheckmark: false,
                  ),
                ),
            ],
          ),
        ],
      );

  String _scriptLabel(String mode) => switch (mode) {
        't2s' => '转简体',
        's2t' => '转繁体',
        _ => '关闭',
      };

  Widget _statChip(AppColors c, String label, Object? value) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: c.fill,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            children: <Widget>[
              Text(
                '${value ?? 0}',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.accent,
                ),
              ),
              const SizedBox(height: 2),
              Text(label, style: TextStyle(fontSize: 10.5, color: c.sub)),
            ],
          ),
        ),
      );

  Widget _logRow(AppColors c, Map<String, dynamic> log) {
    final status = '${log['status'] ?? ''}';
    final tone = switch (status) {
      'translated' || 'success' => c.accent,
      'failed' => const Color(0xFFE5484D),
      _ => c.muted,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 5,
            height: 5,
            margin: const EdgeInsets.only(top: 6, right: 8),
            decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${log['title'] ?? log['message'] ?? log['op'] ?? '-'}',
                  style: TextStyle(fontSize: 12, color: c.ink),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (log['fromValue'] != null || log['toValue'] != null)
                  Text(
                    '${log['fromValue'] ?? ''} → ${log['toValue'] ?? ''}',
                    style: TextStyle(fontSize: 10.5, color: c.sub),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (log['reason'] != null)
                  Text(
                    '${log['reason']}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
