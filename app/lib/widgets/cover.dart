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
    final placeholder = Container(color: c.line.withValues(alpha: 0.55));

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CachedNetworkImage(
        imageUrl: url,
        httpHeaders: headers,
        fit: fit,
        fadeInDuration: const Duration(milliseconds: 160),
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => Container(
          color: c.line.withValues(alpha: 0.55),
          alignment: Alignment.center,
          child: Icon(Icons.broken_image_outlined, size: 18, color: c.sub),
        ),
      ),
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
