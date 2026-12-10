import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 书架卡右上角的进度环。
///
/// 尺寸与配色照抄网页版 `library-book-card.css` 的 `.library-book-progress`：
/// 43×43 外圈、5px 环宽、轨道 `#444B57`、内圆 `#202329`、文字 10px `#F1F2F4`。
/// 用 conic-gradient 表达进度（从 12 点方向顺时针填充），比 CircularProgressIndicator
/// 更贴合设计稿，也不会自带 Material 的动画和最小尺寸。
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.progress,
    required this.color,
    this.size = 43,
  });

  /// 0..1
  final double progress;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final value = progress.clamp(0.0, 1.0);
    final stroke = size * 5 / 43;

    return SizedBox(
      width: size,
      height: size,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: Color(0xFF202329),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Color(0x55000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned.fill(
              child: CustomPaint(
                painter: _RingPainter(
                  progress: value,
                  color: color,
                  stroke: stroke,
                ),
              ),
            ),
            Text(
              '${(value * 100).round()}%',
              style: TextStyle(
                fontSize: size * 10 / 43,
                height: 1,
                fontWeight: FontWeight.w500,
                color: const Color(0xFFF1F2F4),
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.progress,
    required this.color,
    required this.stroke,
  });

  final double progress;
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - stroke / 2;

    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = const Color(0xFF444B57);
    canvas.drawCircle(center, radius, track);

    if (progress <= 0) return;

    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt
      ..color = color;
    // -90° 起笔 = 12 点方向，顺时针
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.stroke != stroke;
}

/// 书架卡进度环的配色规则（对齐网页版 `library-card.ts`）：
/// 读完 → 金色，小说 → 紫色，漫画 → 绿色。
Color ringColorFor({
  required bool isNovel,
  required double progress,
  required String readingStatus,
}) {
  if (readingStatus == 'finished' || progress >= 0.999)
    return const Color(0xFFD6B56D);
  if (isNovel) return const Color(0xFFB98FE1);
  return const Color(0xFF8CC6AD);
}
