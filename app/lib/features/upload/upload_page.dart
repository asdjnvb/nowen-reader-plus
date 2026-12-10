import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api.dart';
import '../../core/notice_center.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// P11b 上传到书库（原型 2765-2837）。
///
/// 全部走真接口，不摆假数据：
/// - 目标书库取 `/api/libraries/accessible` 里 `canManage` 的库；
/// - 选文件走系统文件选择器（Android SAF），按书库类型限制扩展名；
/// - 每个文件一次 `POST /api/upload`（multipart，带真实字节进度 / 可取消）；
/// - 上传完成后按开关调一次 `POST /api/libraries/:id/scan` 索引入库；
/// - 「本次会话」完成记录只记这次真实发生的上传，不伪造后端历史。
class UploadPage extends StatefulWidget {
  const UploadPage({super.key});

  @override
  State<UploadPage> createState() => _UploadPageState();
}

enum _TaskState { queued, uploading, done, failed, canceled }

class _UploadTask {
  _UploadTask({required this.name, required this.path, required this.size});

  final String name;
  final String path;
  final int size;
  _TaskState state = _TaskState.queued;
  double progress = 0; // 0..1
  String message = '';
  CancelToken? cancelToken;

  bool get active =>
      state == _TaskState.queued || state == _TaskState.uploading;
}

class _UploadPageState extends State<UploadPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  List<LibraryInfo> _libs = const <LibraryInfo>[];
  LibraryInfo? _target;

  /// 自动扫描开关：本机偏好，默认开。
  bool _autoScan = true;
  static const _kAutoScan = 'upload.autoScan';

  final List<_UploadTask> _tasks = <_UploadTask>[];
  bool _uploading = false;
  bool _scanning = false;
  String _toast = '';

  ApiClient get _api => SessionScope.of(context).api;

  /// 按目标书库类型给出允许的扩展名（与后端 allowedExtensionsForLibraryType 对齐）
  List<String> get _allowedExt {
    const comic = <String>[
      'cbz',
      'zip',
      'rar',
      '7z',
      'pdf',
      'jpg',
      'jpeg',
      'png',
      'webp',
      'gif',
    ];
    const novel = <String>['epub', 'txt', 'mobi', 'azw3', 'md', 'pdf'];
    final type = _target?.type ?? 'comic';
    if (type == 'novel') return novel;
    if (type == 'mixed') return <String>{...comic, ...novel}.toList();
    return comic;
  }

  String get _categoryHint {
    final type = _target?.type ?? 'comic';
    return type == 'novel' ? 'novel' : 'comic';
  }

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
    for (final t in _tasks) {
      t.cancelToken?.cancel();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final libs = await _api.libraries();
      final manageable = libs.where((l) => l.canManage && l.enabled).toList();
      // 默认选第一个漫画/混合库，跟原型「漫画」默认一致
      _target = manageable.isEmpty
          ? null
          : (manageable.where((l) => !l.isNovel).firstOrNull ??
                manageable.first);
      if (mounted) {
        setState(() {
          _libs = manageable;
          _autoScan = prefs.getBool(_kAutoScan) ?? true;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted)
        setState(() {
          _error = '$e';
          _loading = false;
        });
    }
  }

  void _flash(String msg) {
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2, milliseconds: 400), () {
      if (mounted) setState(() => _toast = '');
    });
  }

  Future<void> _pickFiles() async {
    final target = _target;
    if (target == null) {
      _flash('请先选择目标书库');
      return;
    }
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: _allowedExt,
        dialogTitle: '选择要上传到「${target.name}」的文件',
      );
      if (picked.isEmpty) return;
      final added = <_UploadTask>[];
      for (final f in picked) {
        final path = f.path;
        if (path == null || !File(path).existsSync()) continue;
        added.add(
          _UploadTask(name: f.name, path: path, size: f.lengthSync() ?? 0),
        );
      }
      if (added.isEmpty) {
        _flash('没能读取选中的文件');
        return;
      }
      setState(() => _tasks.insertAll(0, added));
      await _runQueue();
    } catch (e) {
      _flash('选择文件失败：$e');
    }
  }

  /// 串行上传：一个文件一个请求，队列里逐个推进；进度与取消都精确到单个文件。
  Future<void> _runQueue() async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      for (final task in _tasks) {
        if (!task.active) continue;
        final token = CancelToken();
        task.cancelToken = token;
        setState(() {
          task.state = _TaskState.uploading;
          task.progress = 0;
        });
        try {
          final summary = await _api.uploadFiles(
            paths: <String>[task.path],
            libraryId: _target!.id,
            category: _categoryHint,
            cancelToken: token,
            onProgress: (sent, total) {
              if (!mounted) return;
              setState(() => task.progress = total <= 0 ? 0 : sent / total);
            },
          );
          final r = summary.results.isEmpty ? null : summary.results.first;
          if (r != null && !r.success) {
            setState(() {
              task.state = _TaskState.failed;
              task.message = r.error.isEmpty ? '上传失败' : r.error;
              task.progress = 1;
            });
          } else {
            setState(() {
              task.state = _TaskState.done;
              task.progress = 1;
              // 上传成功只代表文件写到了书库目录；能否被解析成书取决于文件内容
              // 与后端扫描结果，所以这里如实写「已上传」，不谎称「已入库」。
              task.message = r?.recovered == true ? '已恢复' : '已上传';
            });
          }
        } on DioException catch (e) {
          final canceled = e.type == DioExceptionType.cancel;
          setState(() {
            task.state = canceled ? _TaskState.canceled : _TaskState.failed;
            task.message = canceled ? '已取消' : (e.message ?? '上传失败');
            task.progress = canceled ? 0 : task.progress;
          });
        } catch (e) {
          setState(() {
            task.state = _TaskState.failed;
            task.message = '$e';
          });
        }
      }

      // 全部完成后按开关扫一次库，把刚上传的文件索引进书架
      final anyDone = _tasks.any((t) => t.state == _TaskState.done);
      if (_autoScan && anyDone) {
        setState(() => _scanning = true);
        try {
          await _api.scanLibrary(_target!.id);
          _flash('已上传，书库扫描完成');
          await NoticeCenter.add(
            title: '导入完成',
            body: '${_tasks.where((t) => t.state == _TaskState.done).length} 个文件已上传并扫描入库',
            kind: 'import',
          );
        } catch (e) {
          _flash('文件已上传，但扫描失败：$e');
        } finally {
          if (mounted) setState(() => _scanning = false);
        }
      } else if (anyDone) {
        _flash('已上传，记得在书库里扫描入库');
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _cancelTask(_UploadTask task) {
    task.cancelToken?.cancel();
    if (task.state == _TaskState.queued) {
      setState(() {
        task.state = _TaskState.canceled;
        task.message = '已取消';
      });
    }
  }

  void _removeFinished() {
    setState(() => _tasks.removeWhere((t) => !t.active));
  }

  Future<void> _showRecords() async {
    final c = context.colors;
    final done = _tasks.where((t) => !t.active).toList();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '本次会话记录',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '服务端不提供历史上传记录，这里只显示 App 启动以来真实上传过的文件。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 10),
              if (done.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Center(
                    child: Text(
                      '还没有上传记录',
                      style: TextStyle(fontSize: 12, color: c.sub),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: <Widget>[
                      for (final t in done)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            t.state == _TaskState.done
                                ? Icons.check_circle_outline
                                : Icons.error_outline,
                            size: 18,
                            color: t.state == _TaskState.done
                                ? c.accent
                                : c.muted,
                          ),
                          title: Text(
                            t.name,
                            style: TextStyle(fontSize: 12.5, color: c.ink),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            _fmtSize(t.size) +
                                (t.message.isEmpty ? '' : ' · ${t.message}'),
                            style: TextStyle(fontSize: 10.5, color: c.sub),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Text(
          '上传到书库',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '记录',
            onPressed: _showRecords,
            icon: Icon(Icons.history, size: 20, color: c.sub),
          ),
          const SizedBox(width: 4),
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
                    Icon(Icons.cloud_off_outlined, size: 40, color: c.muted),
                    const SizedBox(height: 12),
                    Text(
                      '加载书库失败：$_error',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: c.text2),
                    ),
                    const SizedBox(height: 14),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          else
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 30),
              children: <Widget>[
                _sectionLabel('目标书库', c),
                _targetCard(c),
                const SizedBox(height: 18),
                _sectionLabel('选择文件', c),
                _pickCard(c),
                const SizedBox(height: 12),
                _autoScanRow(c),
                const SizedBox(height: 20),
                _taskSection(c),
              ],
            ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 420),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.ink.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _toast,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: c.bg),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label, AppColors c) => Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
  );

  Widget _targetCard(AppColors c) {
    final target = _target;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.library_books_outlined,
              size: 18,
              color: c.accentDeep,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  target?.name ?? '无可管理书库',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  target == null
                      ? '请用有书库管理权限的账号登录'
                      : '${target.typeLabel} · ${target.comicCount ?? 0} 本 · ${target.rootPath}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: c.sub),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: _libs.isEmpty ? null : _pickTarget,
            child: Text(
              '更换',
              style: TextStyle(fontSize: 12, color: c.accentDeep),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickTarget() async {
    final c = context.colors;
    final picked = await showModalBottomSheet<LibraryInfo>(
      context: context,
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '选择目标书库',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
            for (final lib in _libs)
              ListTile(
                dense: true,
                leading: Icon(
                  lib.isNovel
                      ? Icons.menu_book_outlined
                      : Icons.collections_outlined,
                  size: 18,
                  color: lib.id == _target?.id ? c.accent : c.sub,
                ),
                title: Text(
                  lib.name,
                  style: TextStyle(fontSize: 13, color: c.ink),
                ),
                subtitle: Text(
                  '${lib.typeLabel} · ${lib.comicCount ?? 0} 本',
                  style: TextStyle(fontSize: 10.5, color: c.sub),
                ),
                trailing: lib.id == _target?.id
                    ? Icon(Icons.check_rounded, size: 18, color: c.accent)
                    : null,
                onTap: () => Navigator.pop(ctx, lib),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && picked.id != _target?.id) {
      setState(() => _target = picked);
    }
  }

  Widget _pickCard(AppColors c) => GestureDetector(
    onTap: _uploading ? null : _pickFiles,
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
      ),
      child: Column(
        children: <Widget>[
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(
              Icons.upload_file_outlined,
              size: 25,
              color: c.accentDeep,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '选择文件或文件夹',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '支持 ${_allowedExt.map((e) => '.$e').join(' ')}\n单个最大 4 GB，可多选',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10.5, color: c.sub, height: 1.6),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _uploading ? null : _pickFiles,
            icon: const Icon(Icons.folder_open_outlined, size: 17),
            label: Text(_uploading ? '上传中…' : '从手机选择'),
            style: FilledButton.styleFrom(
              backgroundColor: c.accent,
              minimumSize: const Size(180, 42),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _autoScanRow(AppColors c) => Row(
    children: <Widget>[
      UiSwitch(
        value: _autoScan,
        onChanged: (v) async {
          setState(() => _autoScan = v);
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(_kAutoScan, v);
        },
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          '上传后自动扫描入库',
          style: TextStyle(fontSize: 12, color: c.text2),
        ),
      ),
      if (_scanning)
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
    ],
  );

  Widget _taskSection(AppColors c) {
    final active = _tasks.where((t) => t.active).toList();
    final finished = _tasks.where((t) => !t.active).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '进行中',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${active.length} 个',
              style: TextStyle(fontSize: 11, color: c.sub),
            ),
            const Spacer(),
            if (finished.isNotEmpty)
              GestureDetector(
                onTap: _removeFinished,
                child: Text(
                  '清除已完成',
                  style: TextStyle(fontSize: 11, color: c.accentDeep),
                ),
              ),
          ],
        ),
        const SizedBox(height: 9),
        if (active.isEmpty && finished.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 22),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line),
              boxShadow: c.cardShadow,
            ),
            child: Text(
              '还没有上传任务',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line),
              boxShadow: c.cardShadow,
            ),
            child: Column(
              children: <Widget>[
                for (final t in active) _taskTile(t, c),
                for (final t in finished) _taskTile(t, c),
              ],
            ),
          ),
      ],
    );
  }

  Widget _taskTile(_UploadTask task, AppColors c) => Padding(
    padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: c.fill,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.insert_drive_file_outlined,
                size: 16,
                color: c.sub,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    task.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    task.state == _TaskState.uploading
                        ? '${(task.progress * 100).toStringAsFixed(0)}% · ${_fmtSize((task.size * task.progress).round())} / ${_fmtSize(task.size)}'
                        : task.message.isEmpty
                        ? '${_fmtSize(task.size)} · ${_stateLabel(task.state)}'
                        : '${_fmtSize(task.size)} · ${task.message}',
                    style: TextStyle(fontSize: 10, color: c.sub),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            if (task.active)
              GestureDetector(
                onTap: () => _cancelTask(task),
                child: Text(
                  '取消',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              )
            else
              Icon(
                task.state == _TaskState.done
                    ? Icons.check_circle_outline
                    : Icons.error_outline,
                size: 18,
                color: task.state == _TaskState.done ? c.accent : c.muted,
              ),
          ],
        ),
        if (task.state == _TaskState.uploading) ...<Widget>[
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: task.progress,
              minHeight: 4,
              backgroundColor: c.line,
              color: c.accent,
            ),
          ),
        ],
      ],
    ),
  );

  String _stateLabel(_TaskState s) => switch (s) {
    _TaskState.queued => '排队中',
    _TaskState.uploading => '上传中',
    _TaskState.done => '已上传',
    _TaskState.failed => '失败',
    _TaskState.canceled => '已取消',
  };

  String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}
