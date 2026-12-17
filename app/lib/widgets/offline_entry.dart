import 'package:flutter/material.dart';

import '../core/cache_usage.dart';
import '../core/theme.dart';

/// 连不上书库时也能进入离线书架的入口卡片（连接页 / 登录页共用）。
class OfflineShelfEntryCard extends StatelessWidget {
  const OfflineShelfEntryCard({
    super.key,
    required this.count,
    required this.bytes,
    required this.onTap,
    this.emphasized = false,
  });

  final int count;
  final int bytes;
  final VoidCallback onTap;

  /// 连接失败 / 离线时高亮，提醒用户这里还能看本地内容
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = c.dark ? c.accentLight : c.accent;
    final has = count > 0;
    final subtitle = has
        ? '已缓存 $count 本 · ${formatCacheBytes(bytes)}，不连书库也能读'
        : '查看已下载到本机的漫画和小说';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Ink(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          decoration: BoxDecoration(
            color: emphasized
                ? (c.dark
                      ? Color.alphaBlend(accent.withValues(alpha: 0.10), c.card)
                      : c.accentWash)
                : c.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: emphasized ? accent.withValues(alpha: 0.38) : c.line,
            ),
            boxShadow: c.cardShadow,
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: c.dark ? 0.22 : 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(Icons.offline_pin_rounded, size: 20, color: accent),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          '离线书架',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                        if (has) ...<Widget>[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(
                                alpha: c.dark ? 0.24 : 0.13,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '离线可用',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.35,
                        color: c.sub,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 20, color: c.sub),
            ],
          ),
        ),
      ),
    );
  }
}
