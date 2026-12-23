import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'folder_stats_view.dart';
import 'manage_ui.dart';

/// 文件统计（管理工具）：对应后端 `GET /api/stats/files`、`/api/stats/folder-tree`。
///
/// 两个视图：
///  - 总览统计：总量 / 格式分布 / 大小与页数分布 / 入库时间线 / 作者 / Top 体积与页数
///  - 文件夹统计：按目录层级的书库分布树，可搜索、按漫画/小说筛选、逐级展开
class FileStatsPage extends StatefulWidget {
  const FileStatsPage({super.key});

  @override
  State<FileStatsPage> createState() => _FileStatsPageState();
}

class _FileStatsPageState extends State<FileStatsPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _stats;
  int _tab = 0;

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
      final data = await api.fileStats();
      if (!mounted) return;
      setState(() {
        _stats = data;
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

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '文件统计',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: Icon(Icons.refresh_rounded, size: 20, color: c.sub),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: _segment(c),
          ),
          Expanded(
            child: _tab == 0 ? _overview(c) : const FolderStatsView(),
          ),
        ],
      ),
    );
  }

  Widget _segment(AppColors c) {
    Widget tab(String label, int idx) {
      final on = _tab == idx;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_tab == idx) return;
            setState(() => _tab = idx);
          },
          child: Container(
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? c.card : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
              boxShadow: on ? c.cardShadow : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                color: on ? c.ink : c.sub,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          tab('总览统计', 0),
          tab('文件夹统计', 1),
        ],
      ),
    );
  }

  Widget _overview(AppColors c) {
    if (_loading && _stats == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _stats == null) {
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
    final s = _stats;
    if (s == null) return const SizedBox.shrink();

    final totalFiles = asIntOf(s['totalFiles']);
    final totalSize = asIntOf(s['totalSize']);
    final totalPages = asIntOf(s['totalPages']);
    final comicCount = asIntOf(s['comicCount']);
    final novelCount = asIntOf(s['novelCount']);
    final withMeta = asIntOf(s['withMetadata']);
    final withoutMeta = asIntOf(s['withoutMetadata']);
    final formats = asMapList(s['formatStats']);
    final sizes = asMapList(s['sizeDistribution']);
    final pages = asMapList(s['pageDistribution']);
    final authors = asMapList(s['authorStats']);
    final largest = asMapList(s['largestFiles']);
    final mostPages = asMapList(s['mostPages']);
    final timeline = asMapList(s['addedTimeline']);

    final formatTotal = formats.fold<int>(0, (a, f) => a + asIntOf(f['count']));
    final maxSize = sizes.fold<int>(
      1,
      (a, f) => asIntOf(f['count']) > a ? asIntOf(f['count']) : a,
    );
    final maxPage = pages.fold<int>(
      1,
      (a, f) => asIntOf(f['count']) > a ? asIntOf(f['count']) : a,
    );

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: ManageStatTile(
                  label: '总文件数',
                  value: fmtInt(totalFiles),
                  sub: '平均 ${fmtBytesCount(asIntOf(s['avgFileSize']))} / 本',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ManageStatTile(
                  label: '总占用空间',
                  value: fmtBytesCount(totalSize),
                  sub: '平均 ${fmtInt(asIntOf(s['avgPageCount']))} 页 / 本',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: ManageStatTile(
                  label: '漫画',
                  value: fmtInt(comicCount),
                  sub: '共 ${fmtInt(totalPages)} 页',
                  tone: c.dark ? c.accentLight : c.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ManageStatTile(
                  label: '小说',
                  value: fmtInt(novelCount),
                  sub: '有元数据 $withMeta · 缺失 $withoutMeta',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (formats.isNotEmpty) ...<Widget>[
            ManageCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const ManageSectionTitle('格式分布'),
                  const SizedBox(height: 6),
                  for (final f in formats)
                    ManageBarRow(
                      label: '${f['format'] ?? '其他'}',
                      value: '${fmtInt(asIntOf(f['count']))} 本',
                      trailingText: fmtBytesCount(asIntOf(f['totalSize'])),
                      ratio: formatTotal > 0
                          ? asIntOf(f['count']) / formatTotal
                          : 0,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (sizes.isNotEmpty) ...<Widget>[
            ManageCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const ManageSectionTitle('大小分布'),
                  const SizedBox(height: 6),
                  for (final f in sizes)
                    ManageBarRow(
                      label: '${f['range'] ?? '—'}',
                      value: '${fmtInt(asIntOf(f['count']))} 本',
                      ratio: asIntOf(f['count']) / maxSize,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (pages.isNotEmpty) ...<Widget>[
            ManageCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const ManageSectionTitle('页数分布'),
                  const SizedBox(height: 6),
                  for (final f in pages)
                    ManageBarRow(
                      label: '${f['range'] ?? '—'}',
                      value: '${fmtInt(asIntOf(f['count']))} 本',
                      ratio: asIntOf(f['count']) / maxPage,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (timeline.isNotEmpty) ...<Widget>[
            _timelineCard(c, timeline),
            const SizedBox(height: 12),
          ],
          if (authors.isNotEmpty) ...<Widget>[
            _authorCard(c, authors),
            const SizedBox(height: 12),
          ],
          if (largest.isNotEmpty) ...<Widget>[
            _fileListCard(c, '体积最大', largest, sizeMode: true),
            const SizedBox(height: 12),
          ],
          if (mostPages.isNotEmpty)
            _fileListCard(c, '页数最多', mostPages, sizeMode: false),
        ],
      ),
    );
  }

  Widget _timelineCard(AppColors c, List<Map<String, dynamic>> timeline) {
    final maxCount = timeline.fold<int>(
      1,
      (a, f) => asIntOf(f['count']) > a ? asIntOf(f['count']) : a,
    );
    final accent = c.dark ? c.accentLight : c.accent;
    return ManageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const ManageSectionTitle('入库时间线'),
          const SizedBox(height: 10),
          SizedBox(
            height: 110,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                for (final t in timeline)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      child: Tooltip(
                        message:
                            '${t['month'] ?? ''}：${asIntOf(t['count'])} 本',
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor:
                                (asIntOf(t['count']) / maxCount).clamp(
                                  0.04,
                                  1.0,
                                ),
                            child: Container(
                              decoration: BoxDecoration(
                                color: accent,
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(3),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Text(
                '${timeline.first['month'] ?? ''}',
                style: TextStyle(fontSize: 10, color: c.muted),
              ),
              const Spacer(),
              Text(
                '${timeline.last['month'] ?? ''}',
                style: TextStyle(fontSize: 10, color: c.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _authorCard(AppColors c, List<Map<String, dynamic>> authors) {
    final max = authors.fold<int>(
      1,
      (a, f) => asIntOf(f['count']) > a ? asIntOf(f['count']) : a,
    );
    return ManageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const ManageSectionTitle('作者 Top'),
          const SizedBox(height: 6),
          for (final f in authors.take(12))
            ManageBarRow(
              label: '${f['author'] ?? '—'}',
              value: '${fmtInt(asIntOf(f['count']))} 本',
              ratio: asIntOf(f['count']) / max,
            ),
        ],
      ),
    );
  }

  Widget _fileListCard(
    AppColors c,
    String title,
    List<Map<String, dynamic>> files, {
    required bool sizeMode,
  }) {
    return ManageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ManageSectionTitle(title),
          const SizedBox(height: 4),
          for (final f in files.take(10))
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                final id = '${f['id'] ?? ''}';
                if (id.isNotEmpty) context.push('/comic/$id');
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '${f['title'] ?? f['filename'] ?? '—'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: c.ink),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      sizeMode
                          ? fmtBytesCount(asIntOf(f['fileSize']))
                          : '${fmtInt(asIntOf(f['pageCount']))} 页',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.sub,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
