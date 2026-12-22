import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 统一封面控件。封面接口同样要做会话校验，
/// 所以任何用到封面的地方都必须把 [headers] 传进来，
/// 否则表现就是「能登录，但封面全是灰块」。
class CoverImage extends StatelessWidget {
  const CoverImage({
    super.key,
    required this.url,
    required this.headers,
    this.radius = 10,
    this.fit = BoxFit.cover,
  });

  final String url;
  final Map<String, String> headers;
  final double radius;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CachedNetworkImage(
        imageUrl: url,
        httpHeaders: headers,
        fit: fit,
        fadeInDuration: const Duration(milliseconds: 200),
        placeholder: (_, _) => const _ShimmerBox(),
        errorWidget: (_, _, _) => Container(
          color: c.line.withValues(alpha: 0.55),
          alignment: Alignment.center,
          child: Icon(Icons.broken_image_outlined, size: 18, color: c.sub),
        ),
      ),
    );
  }
}

/// 封面加载骨架屏：灰底上一道淡紫高光从左往右扫，比纯灰块更像「正在加载」，
/// 图片加载完 placeholder 被替换后动画自动停止并释放。
class _ShimmerBox extends StatefulWidget {
  const _ShimmerBox();

  @override
  State<_ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<_ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1350),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final base = c.line.withValues(alpha: 0.5);
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        // 高光从左侧外扫到右侧外
        final x = -1.6 + _ctrl.value * 3.2;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: base,
            gradient: LinearGradient(
              begin: Alignment(x - 1, 0),
              end: Alignment(x + 1, 0),
              colors: <Color>[base, c.accent.withValues(alpha: 0.14), base],
              stops: const <double>[0.25, 0.5, 0.75],
            ),
          ),
        );
      },
    );
  }
}

/// 小说/漫画的题型角标
class TypeBadge extends StatelessWidget {
  const TypeBadge({super.key, required this.isNovel});

  final bool isNovel;

  @override
  Widget build(BuildContext context) {
    if (!isNovel) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0x99000000),
        borderRadius: BorderRadius.circular(4),
      ),
      child: const Text(
        '小说',
        style: TextStyle(fontSize: 10, color: Color(0xFFFFFFFF)),
      ),
    );
  }
}
