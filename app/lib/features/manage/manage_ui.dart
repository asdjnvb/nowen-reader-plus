import 'package:flutter/material.dart';

import '../../core/cache_usage.dart';
import '../../core/theme.dart';

/// 管理工具各页共用的小组件与格式化助手（风格与设置子页保持一致）。

String fmtBytesCount(num bytes) {
  if (bytes <= 0) return '0 B';
  return formatCacheBytes(bytes.round());
}

/// 千分位整数
String fmtInt(num n) {
  final s = n.round().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}

/// unix 秒（或毫秒）→ `MM-DD HH:mm`
String fmtUnix(num ts) {
  if (ts <= 0) return '—';
  final ms = ts > 100000000000 ? ts.toInt() : ts.toInt() * 1000;
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String p2(int v) => v.toString().padLeft(2, '0');
  return '${p2(d.month)}-${p2(d.day)} ${p2(d.hour)}:${p2(d.minute)}';
}

Map<String, dynamic> asMap(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> asMapList(Object? v) => v is List
    ? v
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false)
    : const <Map<String, dynamic>>[];

int asIntOf(Object? v) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

class ManageCard extends StatelessWidget {
  const ManageCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.margin = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsets padding;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: child,
    );
  }
}

/// 小号标题行（卡片内分区用）
class ManageSectionTitle extends StatelessWidget {
  const ManageSectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// 顶部大数字统计格
class ManageStatTile extends StatelessWidget {
  const ManageStatTile({
    super.key,
    required this.label,
    required this.value,
    this.sub,
    this.tone,
  });

  final String label;
  final String value;
  final String? sub;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ManageCard(
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: tone ?? c.ink,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          if (sub != null && sub!.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ],
      ),
    );
  }
}

/// 带底部比例条的分布行（格式 / 大小 / 页数等）
class ManageBarRow extends StatelessWidget {
  const ManageBarRow({
    super.key,
    required this.label,
    required this.value,
    required this.ratio,
    this.color,
    this.trailingText,
  });

  final String label;
  final String value;
  final double ratio;
  final Color? color;
  final String? trailingText;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final r = ratio.isNaN ? 0.0 : ratio.clamp(0.0, 1.0);
    final accent = color ?? (c.dark ? c.accentLight : c.accent);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: c.ink),
                ),
              ),
              Text(
                trailingText == null ? value : '$value · $trailingText',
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
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: r <= 0 ? 0.001 : r,
              minHeight: 5,
              backgroundColor: c.fill,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }
}

/// 全页底部轻提示（统一各管理页）
void showManageToast(BuildContext context, String msg) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 12.5)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
}
