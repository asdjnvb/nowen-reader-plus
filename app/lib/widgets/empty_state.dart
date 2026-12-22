import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 统一的空状态 / 错误态插画组件。
///
/// 以前各页都是「一个灰图标 + 两行字」，单薄且各页长得不一样。
/// 这里统一成淡紫光晕 + 叠层圆斑 + 白底圆徽的轻插画，空态和错态只差一个色调，
/// 全 App 风格一致。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.error = false,
    this.padding = const EdgeInsets.fromLTRB(24, 44, 24, 24),
  });

  final IconData icon;
  final String title;
  final String? message;

  /// 底部操作（按钮 / 一行按钮），可选
  final Widget? action;

  /// true 时用警示红调，表示「出错了」而不是「没内容」
  final bool error;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _Illustration(icon: icon, error: error),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          if (message != null && message!.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: c.sub, height: 1.65),
            ),
          ],
          if (action != null) ...<Widget>[
            const SizedBox(height: 18),
            action!,
          ],
        ],
      ),
    );
  }
}

class _Illustration extends StatelessWidget {
  const _Illustration({required this.icon, required this.error});

  final IconData icon;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const red = Color(0xFFE5484D);
    final tint = error ? red : c.accent;
    return SizedBox(
      width: 112,
      height: 88,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Positioned(
            left: 10,
            top: 4,
            child: _Blob(
              size: 66,
              color: error
                  ? red.withValues(alpha: 0.08)
                  : c.accentWash.withValues(alpha: 0.9),
            ),
          ),
          Positioned(
            right: 8,
            bottom: 4,
            child: _Blob(size: 38, color: tint.withValues(alpha: 0.13)),
          ),
          Positioned(
            right: 20,
            top: 4,
            child: _Blob(size: 9, color: tint.withValues(alpha: 0.32)),
          ),
          Positioned(
            left: 14,
            bottom: 10,
            child: _Blob(size: 5, color: tint.withValues(alpha: 0.42)),
          ),
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: c.card,
              shape: BoxShape.circle,
              border: Border.all(color: c.line),
              boxShadow: c.cardShadow,
            ),
            child: Icon(icon, size: 26, color: tint),
          ),
        ],
      ),
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
