import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 浮层相对锚点的水平对齐方式。
///
/// 同一个书库选择器从两个地方打开：顶栏书名（靠左）和「浏览书库 · 展开全部」
/// （靠右）。前者左对齐才像「从标题下拉」，后者右对齐才不会跑到屏幕另一头。
enum PopoverAlign { left, right }

/// 浮层里选中的值。
///
/// 用它包一层，是为了区分「明确选了『不限』（值就是 null）」和
/// 「点空白处把浮层关掉（不要改任何条件）」—— 两者在 `Future` 里都是 null。
class PopoverPick<T> {
  const PopoverPick(this.value);
  final T value;
}

/// 贴着 [anchor] 下方展开的小浮层：极淡遮罩 + 一张白卡。
///
/// 为什么不用 `showModalBottomSheet`：这些条件是挂在胶囊上的「下拉」，
/// 底部大抽屉既盖满全屏、又和胶囊 ✓ 暗示的交互对不上；
/// 贴着胶囊展开才符合「点这儿选一个」的心智模型，也不会挡住结果。
///
/// [builder] 会拿到可用高度（已扣掉键盘和屏幕底边），浮层里的列表用它做上限，
/// 免得内容比屏幕还长。
Future<T?> showAnchorPopover<T>(
  BuildContext context, {
  required GlobalKey anchor,
  required Widget Function(
    BuildContext view,
    void Function(T? value) close,
    double maxHeight,
  ) builder,
  double width = 236,
  double gap = 6,
  PopoverAlign align = PopoverAlign.left,
}) async {
  final box = anchor.currentContext?.findRenderObject() as RenderBox?;
  if (box == null) return null;

  // 键盘留在屏幕上会把浮层下半截吃掉，先收起
  FocusScope.of(context).unfocus();

  final colors = context.colors;
  final screen = MediaQuery.sizeOf(context);
  final keyboard = MediaQuery.viewInsetsOf(context).bottom;
  final origin = box.localToGlobal(Offset.zero);

  final maxWidth = screen.width - 24;
  final w = width > maxWidth ? maxWidth : width;
  final rawLeft = align == PopoverAlign.right ? origin.dx + box.size.width - w : origin.dx;
  final left = rawLeft.clamp(12.0, screen.width - w - 12);
  final top = origin.dy + box.size.height + gap;
  final space = (screen.height - keyboard - top - 20).clamp(120.0, 420.0);

  final completer = Completer<T?>();
  late OverlayEntry entry;
  void close([T? value]) {
    if (entry.mounted) entry.remove();
    if (!completer.isCompleted) completer.complete(value);
  }

  entry = OverlayEntry(
    builder: (view) => Stack(
      children: <Widget>[
        // 极淡的遮罩：浮层后面往往还压着一层内容（标签胶囊、书架封面），
        // 不压一层会和背景糊在一起；压太重又像被弹窗拦住。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => close(),
            child: ColoredBox(
              color: colors.dark ? const Color(0x47000000) : const Color(0x14000000),
            ),
          ),
        ),
        Positioned(
          left: left,
          top: top,
          width: w,
          child: PopoverCard(child: builder(view, close, space)),
        ),
      ],
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(entry);
  return completer.future;
}

/// 浮层外壳：白卡 + 圆角 + 阴影，带一点「从锚点底下展开」的动画
class PopoverCard extends StatelessWidget {
  const PopoverCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOutCubic,
      builder: (_, t, inner) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, -4 * (1 - t)), child: inner),
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.line, width: 0.8),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Color(c.dark ? 0x66000000 : 0x1F111827),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

/// 浮层里的一行：名称（可带一行说明）— 数量 — 勾选
class PopoverRow extends StatelessWidget {
  const PopoverRow({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.sub,
    this.count,
    this.leading,
    this.height,
    this.showCheck = true,
  });

  final String label;
  final String? sub;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  /// 行首图标（书架选择器用不到，留着给以后的「发现 / 榜单」）
  final Widget? leading;

  /// 固定行高；不给就按内容撑开（有 sub 时更高）
  final double? height;

  /// 行尾的 ✓。多选行前面已经有勾选框，这里就别再挂一个
  final bool showCheck;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Container(
        height: height,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: height == null ? 9 : 0),
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: selected ? c.accentWash : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: <Widget>[
            if (leading != null) ...<Widget>[leading!, const SizedBox(width: 8)],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected ? c.accentDeep : c.ink,
                    ),
                  ),
                  if (sub != null && sub!.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 1),
                    Text(
                      sub!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  ],
                ],
              ),
            ),
            if (count != null && count! > 0) ...<Widget>[
              const SizedBox(width: 8),
              Text('$count', style: TextStyle(fontSize: 11, color: c.muted)),
            ],
            if (selected && showCheck) ...<Widget>[
              const SizedBox(width: 6),
              Icon(Icons.check_rounded, size: 15, color: c.accent),
            ],
          ],
        ),
      ),
    );
  }
}
