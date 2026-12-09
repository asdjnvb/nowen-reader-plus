import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/ui_prefs.dart';

/// 封面底边那条阅读进度（详情页 / 系列详情页共用）。
///
/// 原来只有 3dp 纯白，贴在亮色封面上几乎看不见，所以这里：
/// - 加粗到 8dp
/// - 未读轨道用半透明黑压住封面，浅色封面也能看出「有进度这回事」
/// - 已读部分用主题紫渐变（accentLight → accent），末端一个白心紫边圆点当把手
/// - 刚开读（如 4/181）时给最小 14dp 可见宽度，避免看着像没进度
///
/// 直接放在头图 Stack 的最底部（`Positioned(bottom: 0)`），左右铺满。
///
/// 书架的网格卡 / 继续阅读小卡也用这条，但封面本身小（86–115dp），
/// 所以那边把 [showThumb] 关掉、[height] 压到 4–5dp、[minVisible] 收到 10dp，
/// 不然一个圆点就快占满封面底边。
class CoverProgressBar extends StatelessWidget {
  const CoverProgressBar({
    super.key,
    required this.progress,
    this.height = 8,
    this.showThumb = true,
    this.minVisible = 14,
  });

  /// 0–1，超出范围会被截断
  final double progress;
  final double height;

  /// 末端那个白心紫边圆点把手。小卡片上不要它
  final bool showThumb;

  /// 刚开读时进度条的最小可见宽度，避免看着像没进度
  final double minVisible;

  @override
  Widget build(BuildContext context) {
    // 开关在设置里（[UiPrefs.coverProgress]），关掉就彻底不画 —— 返回零尺寸，
    // 外面包着的 Positioned / ClipRRect 自然跟着塌掉，不会留白条。
    return ValueListenableBuilder<bool>(
      valueListenable: UiPrefs.coverProgress,
      builder: (context, enabled, _) {
        if (!enabled) return const SizedBox.shrink();
        return _buildBar(context);
      },
    );
  }

  Widget _buildBar(BuildContext context) {
    final c = context.colors;
    final ratio = progress.clamp(0.0, 1.0);
    // 圆点比条略大 1dp，再大就会被头图 Stack 裁掉
    const dotSize = 10.0;

    return LayoutBuilder(
      builder: (_, constraints) {
        final width = constraints.maxWidth;
        // 刚开读（4/181 = 2%）时白条太短会看着像没进度，
        // 给个最小可见宽度，圆点跟着挪
        final barWidth = ratio <= 0
            ? 0.0
            : (width * ratio).clamp(minVisible.clamp(0.0, width), width);
        return SizedBox(
          height: height,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              // 轨道 + 已读条
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    // 没进度时压得很淡，免得封面底部凭空多一条黑边
                    color: ratio <= 0
                        ? const Color(0x38FFFFFF)
                        : const Color(0x80000000),
                    border: const Border(
                      top: BorderSide(color: Color(0x4DFFFFFF)),
                    ),
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ratio <= 0
                        ? null
                        : Container(
                            width: barWidth,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: <Color>[c.accentLight, c.accent],
                              ),
                              // 紫条自己发一点光，压在花哨封面上也分得出来
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: c.accent.withValues(alpha: 0.75),
                                  blurRadius: 12,
                                ),
                              ],
                            ),
                          ),
                  ),
                ),
              ),
              // 末端把手：白心 + 紫边，一眼能看出读到哪
              if (showThumb && ratio > 0)
                Positioned(
                  left: (barWidth - dotSize / 2).clamp(0.0, width - dotSize),
                  top: (height - dotSize) / 2,
                  child: Container(
                    width: dotSize,
                    height: dotSize,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFFFF),
                      shape: BoxShape.circle,
                      border: Border.all(color: c.accent, width: 1.6),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x99000000),
                          blurRadius: 6,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
