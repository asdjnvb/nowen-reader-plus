import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 品牌头：几何 mark + 名称 + 副标题。
class BrandHeader extends StatelessWidget {
  const BrandHeader({super.key, required this.subtitle});

  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            gradient: c.brandGradient,
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
          alignment: Alignment.center,
          child: const Text(
            'N',
            style: TextStyle(
              color: Color(0xFFFFFFFF),
              fontSize: 18,
              fontWeight: FontWeight.w700,
              height: 1,
              letterSpacing: -0.4,
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'NowenReader Plus',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            color: c.ink,
            letterSpacing: -0.6,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          style: TextStyle(fontSize: 14, color: c.sub, height: 1.5),
        ),
      ],
    );
  }
}

/// 字段标签
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.2,
          color: context.colors.sub,
        ),
      ),
    );
  }
}

InputDecoration appInputDecoration(BuildContext context, {String? hint}) {
  final c = context.colors;
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: c.muted, fontSize: 14),
    filled: true,
    fillColor: c.card,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadii.md),
      borderSide: BorderSide(color: c.line),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadii.md),
      borderSide: BorderSide(color: c.accent, width: 1.5),
    ),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadii.md),
      borderSide: BorderSide(color: c.line),
    ),
  );
}

/// 主按钮：三段渐变底、白字、12 圆角、14/600、高 46。
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 46,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: onPressed == null || busy ? null : c.brandGradient,
          color: onPressed == null || busy
              ? c.accent.withValues(alpha: 0.4)
              : null,
          borderRadius: BorderRadius.circular(AppRadii.lg),
          boxShadow: onPressed == null || busy
              ? null
              : <BoxShadow>[
                  BoxShadow(
                    color: c.accent.withValues(alpha: 0.24),
                    offset: const Offset(0, 4),
                    blurRadius: 12,
                  ),
                ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: busy ? null : onPressed,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            child: Center(
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFFFFFFFF),
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (icon != null) ...<Widget>[
                          Icon(icon, size: 18, color: const Color(0xFFFFFFFF)),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          label,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.1,
                            color: Color(0xFFFFFFFF),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 错误提示条
class ErrorBanner extends StatelessWidget {
  const ErrorBanner(this.message, {super.key});

  static const Color _red = Color(0xFFE5484D);

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: _red.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.error_outline, size: 16, color: _red),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: _red, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

/// 分区标题：左边一道渐变竖条 + 标题，右侧动作。
class SectionTitle extends StatelessWidget {
  const SectionTitle(
    this.title, {
    super.key,
    this.action,
    this.onAction,
    this.fontSize = 15,
    this.padding = const EdgeInsets.fromLTRB(16, 18, 16, 9),
  });

  final String title;
  final String? action;
  final VoidCallback? onAction;
  final double fontSize;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: 13,
            margin: const EdgeInsets.only(right: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[c.accentLight, c.accent],
              ),
            ),
          ),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w600,
                color: c.ink,
                letterSpacing: -0.1,
              ),
            ),
          ),
          if (action != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: Row(
                  children: <Widget>[
                    Text(
                      action!,
                      style: TextStyle(fontSize: 12.5, color: c.sub),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.chevron_right_rounded, size: 15, color: c.muted),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 自定义开关（替代 Material Switch）：
/// 打开 = accent 实心轨道 + 白色滑块带 ✓；关闭 = fill 轨道 + 1px 描边 + 灰滑块。
/// 颜色全部由主题推导，深浅色模式下都不会出现「滑块和轨道连成一片」。
class UiSwitch extends StatelessWidget {
  const UiSwitch({
    super.key,
    required this.value,
    this.onChanged,
    this.width = 50,
    this.height = 30,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double width;
  final double height;

  static const double _inset = 3;
  static const double _thumb = 24;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onChanged != null;

    return Semantics(
      toggled: value,
      child: GestureDetector(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: value ? c.accent : c.fill,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: value ? Colors.transparent : c.line,
                width: 1,
              ),
              boxShadow: value
                  ? [
                      BoxShadow(
                        color: c.accent.withValues(alpha: c.dark ? 0.35 : 0.25),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: _thumb,
                height: _thumb,
                margin: const EdgeInsets.all(_inset - 1),
                decoration: BoxDecoration(
                  color: value
                      ? Colors.white
                      : (c.dark ? c.text2 : Colors.white),
                  shape: BoxShape.circle,
                  border: value
                      ? null
                      : Border.all(color: c.line, width: c.dark ? 0 : 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: c.dark ? 0.4 : 0.12),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: value
                    ? Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: c.accent,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 全 app 统一搜索框：聚焦时整张卡片描边变 accent（不是只框内层文字）。
/// 内层 TextField 所有边框关掉，颜色由外层卡片接管。
class UiSearchCard extends StatefulWidget {
  const UiSearchCard({
    super.key,
    this.controller,
    this.focusNode,
    this.hint = '',
    this.onChanged,
    this.onSubmitted,
    this.height = 44,
    this.fill,
    this.border,
    this.accent,
    this.icon = Icons.search_rounded,
    this.iconColor,
    this.textStyle,
    this.hintStyle,
    this.suffix,
    this.radius = 12,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
  });

  final TextEditingController? controller;
  /// 外部需要控制焦点（如面板打开自动聚焦）时传入；否则组件自建
  final FocusNode? focusNode;
  final String hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final double height;
  final Color? fill;
  final Color? border;
  final Color? accent;
  final IconData icon;
  final Color? iconColor;
  final TextStyle? textStyle;
  final TextStyle? hintStyle;
  final Widget? suffix;
  final double radius;
  final EdgeInsets padding;

  @override
  State<UiSearchCard> createState() => _UiSearchCardState();
}

class _UiSearchCardState extends State<UiSearchCard> {
  final FocusNode _ownNode = FocusNode();

  FocusNode get _node => widget.focusNode ?? _ownNode;

  @override
  void dispose() {
    _ownNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedBuilder(
      animation: _node,
      builder: (context, _) {
        final focused = _node.hasFocus;
        return Container(
          height: widget.height,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: widget.fill ?? c.card,
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(
              color: focused
                  ? (widget.accent ?? c.accent)
                  : (widget.border ?? c.line),
              width: focused ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                widget.icon,
                size: 17,
                color: widget.iconColor ?? c.muted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _node,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  textInputAction: TextInputAction.search,
                  // 全局 inputDecorationTheme 带 vertical 12 的 contentPadding，
                  // 高度 <44 的紧凑搜索框（目录分类 38）会把文字挤到偏上；
                  // 这里清零内边距并强制垂直居中，高度由外层 Container 决定。
                  textAlignVertical: TextAlignVertical.center,
                  style: widget.textStyle ??
                      TextStyle(fontSize: 13.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: widget.hint,
                    hintStyle: widget.hintStyle ??
                        TextStyle(fontSize: 13.5, color: c.muted),
                  ),
                ),
              ),
              if (widget.suffix != null) widget.suffix!,
            ],
          ),
        );
      },
    );
  }
}
