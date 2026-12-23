import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import 'manage_ui.dart';

/// 文件夹统计：后端 `GET /api/stats/folder-tree` 的目录层级树。
class FolderStatsView extends StatefulWidget {
  const FolderStatsView({super.key});

  @override
  State<FolderStatsView> createState() => _FolderStatsViewState();
}

class _FolderStatsViewState extends State<FolderStatsView> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>>? _tree;
  final Set<String> _expanded = <String>{};
  String _search = '';
  String _type = 'all';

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
      final rows = await api.folderTreeStats();
      if (!mounted) return;
      setState(() {
        _tree = rows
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

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (_loading && _tree == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _tree == null) {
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
              FilledButton(
                onPressed: () {
                  _tree = null;
                  _load();
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final raw = _tree ?? const <Map<String, dynamic>>[];
    final nodes = _filterNodes(raw);
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  onChanged: (v) => setState(() => _search = v),
                  style: TextStyle(fontSize: 13, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜索文件夹或文件名',
                    hintStyle: TextStyle(fontSize: 13, color: c.muted),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: c.muted,
                    ),
                    filled: true,
                    fillColor: c.fill,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _typeChip(c, 'all', '全部'),
              _typeChip(c, 'comic', '漫画'),
              _typeChip(c, 'novel', '小说'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: <Widget>[
              Text(
                raw.isEmpty ? '暂无文件夹层级数据' : '共 ${raw.length} 个顶级目录',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
              const Spacer(),
              if (raw.isNotEmpty)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () => setState(() => _expanded.clear()),
                  child: const Text('折叠', style: TextStyle(fontSize: 11.5)),
                ),
            ],
          ),
        ),
        Expanded(
          child: raw.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      '所有文件都在根目录下，没有子文件夹。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: c.muted),
                    ),
                  ),
                )
              : nodes.isEmpty
              ? Center(
                  child: Text(
                    '没有匹配的文件夹或文件',
                    style: TextStyle(fontSize: 13, color: c.muted),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    _tree = null;
                    await _load();
                  },
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 28),
                    children: <Widget>[
                      for (final n in nodes) ..._nodeWidgets(c, n, 0),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _typeChip(AppColors c, String value, String label) {
    final on = _type == value;
    final accent = c.dark ? c.accentLight : c.accent;
    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: GestureDetector(
        onTap: () => setState(() => _type = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: on ? accent : c.fill,
            borderRadius: BorderRadius.circular(8),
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

  List<Map<String, dynamic>> _filterNodes(List<Map<String, dynamic>> nodes) {
    final q = _search.trim().toLowerCase();
    final out = <Map<String, dynamic>>[];
    for (final n in nodes) {
      final name = '${n['name'] ?? ''}'.toLowerCase();
      final path = '${n['path'] ?? ''}'.toLowerCase();
      final nameHit = q.isEmpty || name.contains(q) || path.contains(q);
      final typeOk = _type == 'all' ||
          (_type == 'comic'
              ? asIntOf(n['comicCount']) > 0
              : asIntOf(n['novelCount']) > 0);
      if (!typeOk) continue;
      final children = _filterNodes(asMapList(n['children']));
      final files = asMapList(n['files']).where((f) {
        final t = '${f['type'] ?? ''}';
        if (_type != 'all' && t != _type) return false;
        if (q.isEmpty) return true;
        final hay = '${f['title'] ?? ''} ${f['filename'] ?? ''}'.toLowerCase();
        return hay.contains(q);
      }).toList(growable: false);
      if (!nameHit && children.isEmpty && files.isEmpty) continue;
      final copy = Map<String, dynamic>.from(n);
      copy['children'] = children;
      copy['files'] = files;
      out.add(copy);
    }
    return out;
  }

  List<Widget> _nodeWidgets(
    AppColors c,
    Map<String, dynamic> node,
    int depth,
  ) {
    final path = '${node['path'] ?? ''}';
    final kids = asMapList(node['children']);
    final files = asMapList(node['files']);
    final open = _expanded.contains(path) || _search.trim().isNotEmpty;
    final hasChild = kids.isNotEmpty || files.isNotEmpty;
    final widgets = <Widget>[
      InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: hasChild
            ? () {
                setState(() {
                  if (_expanded.contains(path)) {
                    _expanded.remove(path);
                  } else {
                    _expanded.add(path);
                  }
                });
              }
            : null,
        child: Padding(
          padding: EdgeInsets.fromLTRB(6.0 + depth * 14, 8, 8, 8),
          child: Row(
            children: <Widget>[
              Icon(
                hasChild
                    ? (open
                          ? Icons.folder_open_rounded
                          : Icons.folder_rounded)
                    : Icons.insert_drive_file_outlined,
                size: 17,
                color: hasChild ? (c.dark ? c.accentLight : c.accent) : c.muted,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '${node['name'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: hasChild ? FontWeight.w500 : FontWeight.w400,
                    color: c.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${asIntOf(node['fileCount'])} 项 · ${fmtBytesCount(asIntOf(node['totalSize']))}',
                style: TextStyle(
                  fontSize: 11,
                  color: c.muted,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ];
    if (open) {
      for (final k in kids) {
        widgets.addAll(_nodeWidgets(c, k, depth + 1));
      }
      for (final f in files) {
        final id = '${f['id'] ?? ''}';
        widgets.add(
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: id.isEmpty ? null : () => context.push('/comic/$id'),
            child: Padding(
              padding: EdgeInsets.fromLTRB(26.0 + depth * 14, 5, 8, 5),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${f['filename'] ?? f['title'] ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: c.sub),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${fmtInt(asIntOf(f['pageCount']))} 页',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.muted,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }
    return widgets;
  }
}
