import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';
import '../../widgets/ui.dart';

/// 搜索页第三个分段：内置漫画源（哔咔 / 禁漫）搜索与下载。
///
/// 与「在线」分段的 Legado 书源完全独立：这里只搜索并把作品下载成 CBZ
/// 写进本地书库，不支持在线阅读。后端任务在服务端常驻，失败 / 取消
/// 会保留暂存，点「继续下载」即可断点续传。
class ComicDownloadView extends StatefulWidget {
  const ComicDownloadView({super.key, this.onQueryPicked});

  /// 点空态示例词时把关键词回写父页搜索框。
  final ValueChanged<String>? onQueryPicked;

  @override
  State<ComicDownloadView> createState() => ComicDownloadViewState();
}

class ComicDownloadViewState extends State<ComicDownloadView> {
  static const List<(String value, String label)> _sourceTabs =
      <(String, String)>[('all', '全部源'), ('bika', '哔咔'), ('jm', '禁漫')];

  ApiClient? _api;
  Map<String, String> _headers = const <String, String>{};
  bool _booted = false;

  String _source = 'all';
  final List<ComicSourceItem> _results = <ComicSourceItem>[];
  final Map<String, String> _sourceErrors = <String, String>{};
  String _query = '';
  bool _loading = false;
  bool _loadingMore = false;
  int _page = 1;
  bool _hasMore = false;
  String? _error;
  int _seq = 0;

  List<LibraryInfo> _libraries = const <LibraryInfo>[];
  List<ComicDownloadJob> _jobs = const <ComicDownloadJob>[];
  bool _jobsLoading = true;
  String? _jobsError;
  String _selectedLibraryId = '';
  final Set<String> _busyJobs = <String>{};
  Timer? _poll;

  List<LibraryInfo> get _comicLibraries => _libraries
      .where(
        (l) =>
            l.type == 'comic' &&
            l.layout != 'calibre' &&
            !l.locked &&
            l.enabled &&
            l.canManage,
      )
      .toList(growable: false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_booted) return;
    _booted = true;
    final api = SessionScope.of(context).apiOrNull;
    _api = api;
    if (api == null) {
      setState(() {
        _jobsLoading = false;
        _error = '未连接到书库，漫画源下载需要登录书库后使用';
      });
      return;
    }
    api.cookieHeaders().then((h) {
      if (mounted) setState(() => _headers = h);
    });
    _loadLibraries();
    // 老服务端没有漫画源接口时别弹 toast 打扰；错误留在任务区说明
    _loadJobs(silent: true);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _flash(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _loadLibraries() async {
    final api = _api;
    if (api == null) return;
    try {
      final list = await api.libraries();
      if (!mounted) return;
      setState(() {
        _libraries = list
            .where(
              (l) =>
                  l.type == 'comic' &&
                  l.layout != 'calibre' &&
                  !l.locked &&
                  l.enabled &&
                  l.canManage,
            )
            .toList(growable: false);
      });
    } on ApiException catch (e) {
      if (e.isUnauthorized && mounted) {
        SessionScope.of(context).handleUnauthorized();
      }
    } catch (_) {
      // 书库列表拿不到时，点下载会给出明确提示
    }
  }

  Future<void> _loadJobs({bool silent = false}) async {
    final api = _api;
    if (api == null) return;
    if (!silent && mounted) setState(() => _jobsLoading = true);
    try {
      final jobs = await api.comicDownloadJobs(limit: 50);
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
        _jobsError = null;
      });
      _schedulePoll();
    } on ApiException catch (e) {
      if (e.isUnauthorized && mounted) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      if (mounted) setState(() => _jobsError = '下载任务不可用：$e');
      if (!silent) _flash('下载任务加载失败：$e');
    } catch (e) {
      if (mounted) setState(() => _jobsError = '下载任务不可用：$e');
      if (!silent) _flash('下载任务加载失败：$e');
    } finally {
      if (mounted) setState(() => _jobsLoading = false);
    }
  }

  /// 有进行中的任务才轮询，全部结束后自动停下，避免空转耗电。
  void _schedulePoll() {
    _poll?.cancel();
    if (!_jobs.any((j) => j.isActive)) return;
    _poll = Timer(const Duration(seconds: 2), () {
      if (mounted) _loadJobs(silent: true);
    });
  }

  /// 父页搜索框提交时调用；禁漫也支持直接输入 PID。
  void search(String value) {
    final q = value.trim();
    if (q.isEmpty) {
      _flash('请输入关键词（禁漫也可直接输入 PID）');
      return;
    }
    final api = _api;
    if (api == null) {
      _flash('未连接到书库，漫画源下载需要登录书库后使用');
      return;
    }
    final seq = ++_seq;
    setState(() {
      _query = q;
      _error = null;
      _results.clear();
      _sourceErrors.clear();
      _loading = true;
      _hasMore = false;
      _page = 1;
    });
    api
        .comicSourceSearch(q, source: _source, page: 1)
        .then((result) {
          if (!mounted || seq != _seq) return;
          setState(() {
            _results
              ..clear()
              ..addAll(result.results);
            _sourceErrors
              ..clear()
              ..addAll(result.errors);
            _page = result.page;
            // 后端每页固定 20 条；满页就再给一次「加载更多」。
            _hasMore = result.results.length >= 20;
            _loading = false;
          });
        })
        .catchError((Object e) {
          if (!mounted || seq != _seq) return;
          if (e is ApiException && e.isUnauthorized) {
            SessionScope.of(context).handleUnauthorized();
            return;
          }
          setState(() {
            _error = '$e';
            _loading = false;
          });
        });
  }

  void clear() {
    _seq++;
    setState(() {
      _query = '';
      _results.clear();
      _sourceErrors.clear();
      _hasMore = false;
      _error = null;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    final api = _api;
    if (api == null || _loadingMore || !_hasMore) return;
    final seq = _seq;
    final next = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final result = await api.comicSourceSearch(
        _query,
        source: _source,
        page: next,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _results.addAll(result.results);
        _sourceErrors.addAll(result.errors);
        _page = result.page;
        _hasMore = result.results.length >= 20;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      _flash('加载更多失败：$e');
    }
  }

  Future<void> _startDownload(ComicSourceItem item) async {
    final api = _api;
    if (api == null) return;
    final c = context.colors;
    final libs = _comicLibraries;
    if (libs.isEmpty) {
      _flash('没有可写入的漫画书库（需标准布局、未锁定且有管理权限）');
      return;
    }
    var selected =
        _selectedLibraryId.isNotEmpty &&
            libs.any((l) => l.id == _selectedLibraryId)
        ? _selectedLibraryId
        : libs.first.id;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('下载到书库', style: TextStyle(fontSize: 16)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  item.isSeries
                      ? '${item.episodeCount} 话将拆成多个 CBZ，放进「[作者] 书名」目录识别为系列'
                      : '下载为单个 CBZ：${item.pageCount} 页',
                  style: TextStyle(fontSize: 12, color: c.sub),
                ),
                const SizedBox(height: 16),
                Text('目标书库', style: TextStyle(fontSize: 12, color: c.sub)),
                const SizedBox(height: 6),
                DropdownButton<String>(
                  value: selected,
                  isExpanded: true,
                  items: <DropdownMenuItem<String>>[
                    for (final lib in libs)
                      DropdownMenuItem<String>(
                        value: lib.id,
                        child: Text(
                          lib.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setLocal(() => selected = v);
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  '下载在后台进行，失败可断点续传；进度在下方「下载任务」里看。',
                  style: TextStyle(fontSize: 11.5, height: 1.5, color: c.muted),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开始下载'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    _selectedLibraryId = selected;
    try {
      final job = await api.startComicSourceDownload(
        source: item.source,
        id: item.id,
        libraryId: selected,
      );
      if (!mounted) return;
      setState(() {
        _jobs = <ComicDownloadJob>[job, ..._jobs];
      });
      _schedulePoll();
      _flash('已创建下载任务：${item.title}');
    } catch (e) {
      _flash('创建下载任务失败：$e');
    }
  }

  Future<void> _jobAction(
    ComicDownloadJob job,
    Future<void> Function(ApiClient api, String id) action,
    String okMessage,
  ) async {
    final api = _api;
    if (api == null || _busyJobs.contains(job.id)) return;
    setState(() => _busyJobs.add(job.id));
    try {
      await action(api, job.id);
      if (!mounted) return;
      _flash(okMessage);
      await _loadJobs(silent: true);
    } catch (e) {
      _flash('操作失败：$e');
    } finally {
      if (mounted) setState(() => _busyJobs.remove(job.id));
    }
  }

  Future<void> _deleteJob(ComicDownloadJob job) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除下载任务'),
        content: Text(
          '删除《${job.title}》的任务记录并清理暂存文件；'
          '已写进书库的漫画不受影响。',
          style: const TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _jobAction(job, (api, id) => api.deleteComicDownload(id), '任务已删除');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: <Widget>[
        _sourceRow(c),
        const SizedBox(height: 12),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ErrorBanner(_error!),
          ),
        if (_sourceErrors.isNotEmpty) ...<Widget>[
          ..._sourceErrors.entries.map(
            (e) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${_labelOf(e.key)}：${e.value}',
                style: TextStyle(fontSize: 11.5, color: c.sub, height: 1.4),
              ),
            ),
          ),
          const SizedBox(height: 6),
        ],
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (_query.isEmpty && _results.isEmpty)
          _intro(c)
        else if (_results.isEmpty)
          _empty(c)
        else
          Column(
            children: <Widget>[
              for (final item in _results) _resultCard(c, item),
              if (_loadingMore)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (_hasMore)
                TextButton(onPressed: _loadMore, child: const Text('加载更多')),
            ],
          ),
        const SizedBox(height: 22),
        _jobsHeader(c),
        const SizedBox(height: 10),
        if (_jobsLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (_jobsError != null)
          Text(
            '$_jobsError（当前服务端可能尚未部署漫画下载接口）',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          )
        else if (_jobs.isEmpty)
          Text(
            '还没有下载任务。搜到作品后点「下载」，进度会显示在这里。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
          )
        else
          for (final job in _jobs) _jobCard(c, job),
      ],
    );
  }

  String _labelOf(String source) => switch (source) {
    'bika' => '哔咔',
    'jm' => '禁漫',
    _ => source,
  };

  Widget _sourceRow(AppColors c) {
    return Row(
      children: <Widget>[
        for (final (value, label) in _sourceTabs) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(label, style: const TextStyle(fontSize: 12)),
              selected: _source == value,
              onSelected: (_) {
                if (_source == value) return;
                setState(() => _source = value);
                if (_query.isNotEmpty) search(_query);
              },
              selectedColor: c.accent,
              backgroundColor: c.fill,
              side: BorderSide(color: _source == value ? c.accent : c.line),
              labelStyle: TextStyle(
                color: _source == value ? Colors.white : c.text2,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _intro(AppColors c) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.download_for_offline_outlined,
                size: 19,
                color: c.accent,
              ),
              const SizedBox(width: 8),
              Text(
                '搜索漫画源，下载到本地书架',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '哔咔 / 禁漫：输入书名、作者，禁漫也可以直接输入 PID 或本子链接。'
            '搜到后选一个漫画书库下载，完成后在书架里按本地漫画阅读。',
            style: TextStyle(fontSize: 12, height: 1.7, color: c.sub),
          ),
          const SizedBox(height: 8),
          Text(
            '前提：服务端已开启「启用成人向刮削源」，否则搜索会被后端拒绝。',
            style: TextStyle(fontSize: 11, height: 1.6, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _empty(AppColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Center(
        child: Column(
          children: <Widget>[
            Icon(Icons.search_off_rounded, size: 32, color: c.muted),
            const SizedBox(height: 10),
            Text(
              '没有找到《$_query》',
              style: TextStyle(fontSize: 13.5, color: c.text2),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () {
                const sample = '葬送的芙莉莲';
                widget.onQueryPicked?.call(sample);
                search(sample);
              },
              child: const Text('试试搜「葬送的芙莉莲」'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultCard(AppColors c, ComicSourceItem item) {
    final cover = item.coverRef.isNotEmpty
        ? _api?.comicSourceImageUrl(item.coverRef) ?? ''
        : _api?.absolute(item.cover) ?? item.cover;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 58,
            height: 82,
            child: cover.isEmpty
                ? Container(
                    color: c.line.withValues(alpha: 0.55),
                    child: Icon(
                      Icons.auto_stories_outlined,
                      size: 20,
                      color: c.muted,
                    ),
                  )
                : CoverImage(url: cover, headers: _headers, radius: 6),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    item.sourceLabel,
                    if (item.author.isNotEmpty) item.author,
                    if (item.episodeCount > 0) '${item.episodeCount} 话',
                    if (item.pageCount > 0) '${item.pageCount} 页',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.sub),
                ),
                if (item.description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    item.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.45,
                      color: c.muted,
                    ),
                  ),
                ],
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    height: 28,
                    child: OutlinedButton.icon(
                      onPressed: () => _startDownload(item),
                      icon: const Icon(Icons.download_rounded, size: 14),
                      label: const Text('下载', style: TextStyle(fontSize: 12)),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        side: BorderSide(
                          color: c.accent.withValues(alpha: 0.5),
                        ),
                        foregroundColor: c.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _jobsHeader(AppColors c) {
    final active = _jobs.where((j) => j.isActive).length;
    return Row(
      children: <Widget>[
        Icon(Icons.downloading_rounded, size: 17, color: c.accent),
        const SizedBox(width: 7),
        Text(
          '下载任务',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        if (active > 0)
          Container(
            margin: const EdgeInsets.only(left: 8),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: c.accentWash,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              '$active 进行中',
              style: TextStyle(fontSize: 10, color: c.accent),
            ),
          ),
        const Spacer(),
        IconButton(
          tooltip: '刷新任务',
          onPressed: () => _loadJobs(silent: true),
          icon: Icon(Icons.refresh_rounded, size: 17, color: c.sub),
        ),
      ],
    );
  }

  Widget _jobCard(AppColors c, ComicDownloadJob job) {
    final statusColor = switch (job.status) {
      'running' || 'queued' => c.accent,
      'done' => const Color(0xFF10B981),
      'skipped' => const Color(0xFFF59E0B),
      'failed' => const Color(0xFFF43F5E),
      _ => c.muted,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  job.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  job.statusLabel,
                  style: TextStyle(fontSize: 10.5, color: statusColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            children: <Widget>[
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: job.progress,
                    minHeight: 4,
                    backgroundColor: c.line.withValues(alpha: 0.6),
                    color: statusColor,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                job.progressText,
                style: TextStyle(fontSize: 10.5, color: c.sub),
              ),
            ],
          ),
          if (job.message.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              job.message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
            ),
          ],
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              if (job.isDone && job.newComicId.isNotEmpty)
                _jobButton(
                  c,
                  icon: Icons.open_in_new_rounded,
                  label: '查看',
                  busy: false,
                  onTap: () => context.push('/comic/${job.newComicId}'),
                ),
              if (job.isActive)
                _jobButton(
                  c,
                  icon: Icons.cancel_outlined,
                  label: '取消',
                  busy: _busyJobs.contains(job.id),
                  onTap: () => _jobAction(
                    job,
                    (api, id) => api.cancelComicDownload(id),
                    '已发送取消请求',
                  ),
                ),
              if (job.canRetry)
                _jobButton(
                  c,
                  icon: Icons.replay_rounded,
                  label: '继续下载',
                  busy: _busyJobs.contains(job.id),
                  onTap: () => _jobAction(
                    job,
                    (api, id) => api.retryComicDownload(id),
                    '已继续下载',
                  ),
                ),
              _jobButton(
                c,
                icon: Icons.delete_outline,
                label: '删除',
                busy: _busyJobs.contains(job.id),
                onTap: () => _deleteJob(job),
                color: const Color(0xFFF43F5E),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _jobButton(
    AppColors c, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    required bool busy,
    Color? color,
  }) {
    return TextButton.icon(
      onPressed: busy ? null : onTap,
      icon: Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 11)),
      style: TextButton.styleFrom(
        foregroundColor: color ?? c.sub,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}
