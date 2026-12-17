import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// 分享管理（管理员）：全站只读分享链接的集中维护。
///
/// 对应后端 `GET /api/shares`、`PUT /api/shares/:id`、`DELETE /api/shares/:id`：
///  - 查看有效 / 失效统计并按标题或 token 搜索
///  - 启用 / 停用单条分享
///  - 切换「允许下载原文件」
///  - 调整有效期（永久 / 1 天 / 7 天 / 30 天 / 365 天，从当前时间起算）
///  - 复制链接、删除分享
class ShareManagePage extends StatefulWidget {
  const ShareManagePage({super.key});

  @override
  State<ShareManagePage> createState() => _ShareManagePageState();
}

class _ShareManagePageState extends State<ShareManagePage> {
  final TextEditingController _searchCtrl = TextEditingController();

  List<ComicShare> _shares = const <ComicShare>[];
  final Set<String> _busy = <String>{};
  bool _loading = true;
  String? _error;
  String _query = '';
  String _toast = '';

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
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
      final list = await api.adminShares();
      if (!mounted) return;
      setState(() {
        _shares = list;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  void _flash(String msg) {
    if (!mounted) return;
    setState(() => _toast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _toast == msg) setState(() => _toast = '');
    });
  }

  String _linkOf(ComicShare share) =>
      '${_api?.baseUrl ?? ''}/share/${share.id}';

  Future<void> _replace(
    ComicShare share, {
    bool? enabled,
    bool? allowDownload,
    int? expiresInDays,
    String? okMsg,
  }) async {
    final api = _api;
    if (api == null || _busy.contains(share.id)) return;
    setState(() => _busy.add(share.id));
    try {
      final updated = await api.updateShare(
        share.id,
        enabled: enabled,
        allowDownload: allowDownload,
        expiresInDays: expiresInDays,
      );
      if (!mounted) return;
      setState(() {
        _shares = _shares
            .map((s) => s.id == share.id ? updated : s)
            .toList(growable: false);
        _busy.remove(share.id);
      });
      if (okMsg != null) _flash(okMsg);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy.remove(share.id));
      _flash(e.message);
    }
  }

  Future<void> _delete(ComicShare share) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除分享'),
        content: Text('删除后链接「${_shortLink(share.id)}」会立即失效且不可恢复，确定删除吗？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = _api;
    if (api == null || _busy.contains(share.id)) return;
    setState(() => _busy.add(share.id));
    try {
      await api.deleteShare(share.id);
      if (!mounted) return;
      setState(() {
        _shares = _shares
            .where((s) => s.id != share.id)
            .toList(growable: false);
        _busy.remove(share.id);
      });
      _flash('分享已删除');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy.remove(share.id));
      _flash(e.message);
    }
  }

  Future<void> _pickExpiry(ComicShare share) async {
    const options = <(int, String)>[
      (0, '永久有效'),
      (1, '1 天'),
      (7, '7 天'),
      (30, '30 天'),
      (365, '365 天'),
    ];
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) {
        final c = ctx.colors;
        return SimpleDialog(
          title: const Text('调整有效期', style: TextStyle(fontSize: 16)),
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                '从当前时间起重新计算；0 天 = 永久有效',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
            ),
            for (final opt in options)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(opt.$1),
                child: Text(opt.$2),
              ),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    await _replace(
      share,
      expiresInDays: picked,
      okMsg: picked == 0 ? '已改为永久有效' : '有效期已调整为 $picked 天',
    );
  }

  Future<void> _copy(ComicShare share) async {
    await Clipboard.setData(ClipboardData(text: _linkOf(share)));
    _flash('分享链接已复制');
  }

  List<ComicShare> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _shares;
    return _shares
        .where(
          (s) =>
              s.id.toLowerCase().contains(q) ||
              s.comicTitle.toLowerCase().contains(q) ||
              s.comicAuthor.toLowerCase().contains(q),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final list = _filtered;
    final activeCount = _shares.where((s) => s.usable).length;
    final invalidCount = _shares.length - activeCount;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: const Text(
          '分享管理',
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
      body: Stack(
        children: <Widget>[
          if (_loading && _shares.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (_error != null && _shares.isEmpty)
            Center(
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
            )
          else
            RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: <Widget>[
                  _summary(c, activeCount, invalidCount),
                  const SizedBox(height: 10),
                  UiSearchCard(
                    height: 42,
                    radius: 11,
                    fill: c.card,
                    border: c.line,
                    iconColor: c.muted,
                    controller: _searchCtrl,
                    hint: '搜索书名、作者或分享 token',
                    textStyle: TextStyle(fontSize: 13.5, color: c.ink),
                    hintStyle: TextStyle(fontSize: 13.5, color: c.muted),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                  const SizedBox(height: 12),
                  if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                        child: Text(
                          _shares.isEmpty
                              ? '还没有分享链接\n在作品或系列详情页的「更多 → 分享」里创建'
                              : '没有匹配的分享',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.6,
                            color: c.muted,
                          ),
                        ),
                      ),
                    )
                  else
                    for (final share in list) ...<Widget>[
                      _shareCard(c, share),
                      const SizedBox(height: 10),
                    ],
                ],
              ),
            ),
          if (_toast.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 26,
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 320),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.ink,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _toast,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: c.bg, height: 1.4),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _summary(AppColors c, int active, int invalid) {
    Widget stat(String label, int n, Color color) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$n',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Row(
        children: <Widget>[
          stat('全部分享', _shares.length, c.ink),
          stat('有效', active, c.dark ? c.accentLight : c.accent),
          stat('已失效', invalid, c.sub),
        ],
      ),
    );
  }

  Widget _shareCard(AppColors c, ComicShare share) {
    final accent = c.dark ? c.accentLight : c.accent;
    final busy = _busy.contains(share.id);
    final usable = share.usable;
    final badgeBg = usable
        ? c.accentWash
        : (share.isExpired ? const Color(0x1FF59E0B) : c.fill);
    final badgeFg = usable
        ? accent
        : (share.isExpired ? const Color(0xFFB45309) : c.muted);
    final isSeries = share.targetType == 'series' || share.seriesId.isNotEmpty;
    final expiry = share.expiresAt == null || share.expiresAt!.isEmpty
        ? '永久有效'
        : (share.isExpired
              ? '已于 ${_fmtTime(share.expiresAt!)} 过期'
              : '至 ${_fmtTime(share.expiresAt!)}');
    final meta = <String>[
      expiry,
      if (share.viewCount > 0) '${share.viewCount} 次浏览',
      if (share.lastViewedAt != null && share.lastViewedAt!.isNotEmpty)
        '最近 ${_fmtTime(share.lastViewedAt!)}',
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 8),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  share.stateLabel,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: badgeFg,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: c.fill,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: c.line),
                ),
                child: Text(
                  isSeries ? '系列' : '作品',
                  style: TextStyle(fontSize: 10.5, color: c.sub),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  share.comicTitle.isEmpty ? '未命名' : share.comicTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ],
          ),
          if (share.comicAuthor.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              share.comicAuthor,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
          ],
          const SizedBox(height: 7),
          Container(
            padding: const EdgeInsets.fromLTRB(9, 6, 4, 6),
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: SelectableText(
                    _linkOf(share),
                    maxLines: 1,
                    style: TextStyle(fontSize: 11, color: c.text2),
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: accent,
                  ),
                  onPressed: () => _copy(share),
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  label: const Text('复制', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(meta, style: TextStyle(fontSize: 11, color: c.sub)),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Expanded(
                child: _toggleCell(
                  c,
                  label: '启用',
                  value: share.enabled,
                  onTap: busy
                      ? null
                      : () => _replace(
                          share,
                          enabled: !share.enabled,
                          okMsg: share.enabled ? '已停用该分享' : '已启用该分享',
                        ),
                ),
              ),
              Expanded(
                child: _toggleCell(
                  c,
                  label: share.allowDownload ? '允许下载' : '禁止下载',
                  value: share.allowDownload,
                  onTap: busy
                      ? null
                      : () => _replace(
                          share,
                          allowDownload: !share.allowDownload,
                          okMsg: share.allowDownload
                              ? '已关闭该分享的下载'
                              : '已允许该分享下载原文件',
                        ),
                ),
              ),
            ],
          ),
          Divider(height: 10, thickness: 0.6, color: c.line),
          Row(
            children: <Widget>[
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: accent,
                ),
                onPressed: busy ? null : () => _pickExpiry(share),
                icon: const Icon(Icons.schedule_rounded, size: 15),
                label: const Text('调整有效期', style: TextStyle(fontSize: 12)),
              ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: const Color(0xFFE5484D),
                ),
                onPressed: busy ? null : () => _delete(share),
                icon: busy
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.delete_outline_rounded, size: 15),
                label: const Text('删除', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toggleCell(
    AppColors c, {
    required String label,
    required bool value,
    required VoidCallback? onTap,
  }) {
    return Row(
      children: <Widget>[
        Text(label, style: TextStyle(fontSize: 12, color: c.text2)),
        const SizedBox(width: 8),
        UiSwitch(
          value: value,
          width: 42,
          height: 26,
          onChanged: onTap == null ? null : (_) => onTap(),
        ),
      ],
    );
  }
}

String _shortLink(String id) {
  if (id.length <= 14) return id;
  return '${id.substring(0, 10)}…';
}

String _fmtTime(String raw) {
  final d = DateTime.tryParse(raw)?.toLocal();
  if (d == null) return raw;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}
