import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/theme.dart';
import 'ui.dart';

/// 只读分享弹窗：为单本作品或整个系列创建 / 查看 / 撤销分享链接。
///
/// 单本传 [comicId]，系列传 [seriesId]（二选一）。链接格式与网页端一致：
/// `{baseUrl}/share/{token}`，token 就是分享记录的 `id`。
Future<void> showShareDialog(
  BuildContext context, {
  required ApiClient api,
  String? comicId,
  String? seriesId,
  required String title,
  bool canManage = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ShareDialog(
      api: api,
      comicId: comicId,
      seriesId: seriesId,
      title: title,
      canManage: canManage,
    ),
  );
}

const List<(int, String)> _expiryOptions = <(int, String)>[
  (0, '永久'),
  (1, '1 天'),
  (7, '7 天'),
  (30, '30 天'),
];

class _ShareDialog extends StatefulWidget {
  const _ShareDialog({
    required this.api,
    required this.title,
    this.comicId,
    this.seriesId,
    this.canManage = false,
  });

  final ApiClient api;
  final String title;
  final String? comicId;
  final String? seriesId;

  /// 管理员可逐条切换已有链接的「允许下载」（后端 PUT /api/shares/:id）。
  final bool canManage;

  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  List<ComicShare> _shares = const <ComicShare>[];
  bool _loading = true;
  bool _creating = false;
  String? _revokingId;
  String? _togglingId;
  String? _copiedId;
  String? _loadError;
  int _expiryDays = 7;
  bool _allowDownload = false;

  bool get _isSeries => widget.seriesId != null && widget.seriesId!.isNotEmpty;
  String get _targetId => _isSeries ? widget.seriesId! : (widget.comicId ?? '');

  @override
  void initState() {
    super.initState();
    _loadShares();
  }

  Future<void> _loadShares() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final list = _isSeries
          ? await widget.api.seriesShares(_targetId)
          : await widget.api.comicShares(_targetId);
      if (!mounted) return;
      setState(() {
        _shares = list;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.message;
        _loading = false;
      });
    }
  }

  String _linkOf(ComicShare share) => '${widget.api.baseUrl}/share/${share.id}';

  void _toast(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text, style: const TextStyle(fontSize: 13)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1600),
        ),
      );
  }

  Future<void> _copy(ComicShare share, {bool silent = false}) async {
    await Clipboard.setData(ClipboardData(text: _linkOf(share)));
    if (!mounted) return;
    setState(() => _copiedId = share.id);
    if (!silent) _toast('已复制分享链接');
    Future<void>.delayed(const Duration(milliseconds: 1800), () {
      if (mounted && _copiedId == share.id) {
        setState(() => _copiedId = null);
      }
    });
  }

  Future<void> _create() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final share = _isSeries
          ? await widget.api.createSeriesShare(
              _targetId,
              expiresInDays: _expiryDays,
              allowDownload: _allowDownload,
            )
          : await widget.api.createComicShare(
              _targetId,
              expiresInDays: _expiryDays,
              allowDownload: _allowDownload,
            );
      if (!mounted) return;
      setState(() {
        _shares = <ComicShare>[share, ..._shares];
        _loadError = null;
      });
      await _copy(share, silent: true);
      if (mounted) _toast('分享链接已创建并复制');
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  /// 管理员切换单条已有链接的「允许下载原文件」权限（仅管理员接口可用）。
  Future<void> _toggleDownload(ComicShare share) async {
    if (_togglingId != null) return;
    setState(() => _togglingId = share.id);
    try {
      final updated = await widget.api.updateShare(
        share.id,
        allowDownload: !share.allowDownload,
      );
      if (!mounted) return;
      setState(() {
        _shares = _shares
            .map((s) => s.id == share.id ? updated : s)
            .toList(growable: false);
        _togglingId = null;
      });
      _toast(updated.allowDownload ? '该链接已允许下载原文件' : '该链接已关闭下载');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _togglingId = null);
      _toast(e.message);
    }
  }

  Future<void> _revoke(ComicShare share) async {
    if (_revokingId != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('撤销分享'),
        content: const Text('撤销后这个分享链接会立即失效，确定撤销吗？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('撤销', style: TextStyle(color: _danger)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _revokingId = share.id);
    try {
      if (_isSeries) {
        await widget.api.revokeSeriesShare(_targetId, shareId: share.id);
      } else {
        await widget.api.revokeComicShare(_targetId, shareId: share.id);
      }
      if (!mounted) return;
      setState(() {
        _shares = _shares.where((s) => s.id != share.id).toList();
      });
      _toast('已撤销分享链接');
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _revokingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final screen = MediaQuery.sizeOf(context);
    final accent = c.dark ? c.accentLight : c.accent;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 400,
          maxHeight: screen.height * 0.8,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: c.line),
            boxShadow: c.overlayShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 8, 10),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            _isSeries ? '分享系列' : '分享作品',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: c.sub),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      icon: Icon(Icons.close_rounded, size: 20, color: c.sub),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: c.line),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _sectionLabel('创建分享链接', c.muted),
                      const SizedBox(height: 6),
                      Text(
                        '拿到链接的人无需登录即可只读浏览',
                        style: TextStyle(fontSize: 11.5, color: c.sub),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '有效期',
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: <Widget>[
                          for (final opt in _expiryOptions)
                            _PickChip(
                              label: opt.$2,
                              selected: _expiryDays == opt.$1,
                              onTap: () => setState(() => _expiryDays = opt.$1),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () =>
                            setState(() => _allowDownload = !_allowDownload),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      '允许下载原文件',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: c.ink,
                                      ),
                                    ),
                                    Text(
                                      '关闭后只能在网页里在线阅读',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: c.sub,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              UiSwitch(
                                value: _allowDownload,
                                onChanged: (v) =>
                                    setState(() => _allowDownload = v),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 42,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                            ),
                          ),
                          onPressed: _creating ? null : _create,
                          child: _creating
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  '创建并复制链接',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: <Widget>[
                          _sectionLabel('已有分享', c.muted),
                          const SizedBox(width: 6),
                          Text(
                            '${_shares.length}',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_loading)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.sub,
                              ),
                            ),
                          ),
                        )
                      else if (_loadError != null)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.fill,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  _loadError!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.text2,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: _loadShares,
                                child: const Text('重试'),
                              ),
                            ],
                          ),
                        )
                      else if (_shares.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            '还没有分享链接',
                            style: TextStyle(fontSize: 12, color: c.muted),
                          ),
                        )
                      else
                        for (final share in _shares) ...<Widget>[
                          _ShareCard(
                            share: share,
                            link: _linkOf(share),
                            copied: _copiedId == share.id,
                            revoking: _revokingId == share.id,
                            canManage: widget.canManage,
                            toggling: _togglingId == share.id,
                            onCopy: () => _copy(share),
                            onToggleDownload: () => _toggleDownload(share),
                            onRevoke: () => _revoke(share),
                          ),
                          const SizedBox(height: 8),
                        ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const Color _danger = Color(0xFFE5484D);

Widget _sectionLabel(String text, Color color) => Text(
  text,
  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
);

class _PickChip extends StatelessWidget {
  const _PickChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = c.dark ? c.accentLight : c.accent;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? c.accentWash : c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? accent.withValues(alpha: 0.55) : c.outer,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? accent : c.text2,
          ),
        ),
      ),
    );
  }
}

class _ShareCard extends StatelessWidget {
  const _ShareCard({
    required this.share,
    required this.link,
    required this.copied,
    required this.revoking,
    required this.canManage,
    required this.toggling,
    required this.onCopy,
    required this.onToggleDownload,
    required this.onRevoke,
  });

  final ComicShare share;
  final String link;
  final bool copied;
  final bool revoking;
  final bool canManage;
  final bool toggling;
  final VoidCallback onCopy;
  final VoidCallback onToggleDownload;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final good = share.usable;
    final badgeBg = good
        ? c.accentWash
        : (share.isExpired ? const Color(0x1FF59E0B) : c.fill);
    final badgeFg = good
        ? (c.dark ? c.accentLight : c.accent)
        : (share.isExpired ? const Color(0xFFB45309) : c.muted);
    final expiry = share.expiresAt == null || share.expiresAt!.isEmpty
        ? '永久有效'
        : (share.isExpired
              ? '已于 ${_fmtDate(share.expiresAt!)} 过期'
              : '至 ${_fmtDate(share.expiresAt!)}');
    final meta = <String>[
      expiry,
      share.allowDownload ? '可下载' : '仅在线阅读',
      if (share.viewCount > 0) '${share.viewCount} 次浏览',
    ].join(' · ');

    return Container(
      padding: const EdgeInsets.fromLTRB(11, 9, 8, 6),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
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
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.sub),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            link,
            maxLines: 1,
            style: TextStyle(fontSize: 11.5, color: c.text2),
          ),
          const SizedBox(height: 2),
          Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: c.dark ? c.accentLight : c.accent,
                    ),
                    onPressed: onCopy,
                    icon: Icon(
                      copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 15,
                    ),
                    label: Text(
                      copied ? '已复制' : '复制链接',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ),
              if (canManage)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: share.allowDownload
                        ? c.sub
                        : (c.dark ? c.accentLight : c.accent),
                  ),
                  onPressed: toggling ? null : onToggleDownload,
                  icon: toggling
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        )
                      : Icon(
                          share.allowDownload
                              ? Icons.download_done_rounded
                              : Icons.download_outlined,
                          size: 15,
                        ),
                  label: Text(
                    share.allowDownload ? '关闭下载' : '允许下载',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: _danger,
                ),
                onPressed: revoking ? null : onRevoke,
                child: revoking
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Text('撤销', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// ISO 时间 → 本地 `YYYY-MM-DD HH:mm`
String _fmtDate(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
