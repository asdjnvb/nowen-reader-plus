import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'popover.dart';

/// 右上角「更多」浮窗里的动作（顺序即展示顺序）。
enum MoreAction { export, share, changeCover, moveToLibrary, refresh }

/// 贴着右上角三点按钮展开的「更多操作」浮窗（导出 / 分享 / 刷新）。
///
/// 用跟随锚点的浮窗而不是底部弹窗：按钮在右上角，菜单就从按钮底下掉出来，
/// 不遮住整页内容，也符合「点这儿展开」的直觉。
Future<MoreAction?> showMorePopover(
  BuildContext context, {
  required GlobalKey anchor,
}) {
  return showAnchorPopover<MoreAction>(
    context,
    anchor: anchor,
    align: PopoverAlign.right,
    width: 184,
    gap: 6,
    builder: (view, close, maxHeight) {
      final c = view.colors;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '更多操作',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: c.muted,
                    ),
                  ),
                ),
              ),
              _MoreRow(
                icon: Icons.file_download_outlined,
                label: '导出',
                onTap: () => close(MoreAction.export),
              ),
              _MoreRow(
                icon: Icons.share_outlined,
                label: '分享',
                onTap: () => close(MoreAction.share),
              ),
              _MoreRow(
                icon: Icons.image_outlined,
                label: '更换封面',
                onTap: () => close(MoreAction.changeCover),
              ),
              _MoreRow(
                icon: Icons.drive_file_move_outlined,
                label: '转移书库',
                onTap: () => close(MoreAction.moveToLibrary),
              ),
              _MoreRow(
                icon: Icons.refresh_rounded,
                label: '刷新',
                onTap: () => close(MoreAction.refresh),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _MoreRow extends StatelessWidget {
  const _MoreRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 17, color: c.text2),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: c.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
