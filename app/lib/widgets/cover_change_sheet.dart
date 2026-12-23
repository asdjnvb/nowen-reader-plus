import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 更换封面：底部弹层选择来源，返回 upload / first / url / reset，取消返回 null。
Future<String?> showCoverChangeSheet(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      final c = ctx.colors;
      Widget row(IconData icon, String title, String sub, String value) =>
          ListTile(
            leading: Icon(icon, size: 21, color: c.sub),
            title: Text(title, style: TextStyle(fontSize: 14, color: c.ink)),
            subtitle: Text(sub, style: TextStyle(fontSize: 11.5, color: c.muted)),
            onTap: () => Navigator.of(ctx).pop(value),
          );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '更换封面',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
            row(
              Icons.photo_library_outlined,
              '从设备选择图片',
              '支持相册 / 文件里的 JPG、PNG、WebP',
              'upload',
            ),
            row(
              Icons.auto_awesome_mosaic_outlined,
              '使用第一张图',
              '用作品第一页重新生成封面',
              'first',
            ),
            row(
              Icons.link_rounded,
              '输入图片链接',
              '从 http / https 地址下载图片',
              'url',
            ),
            row(
              Icons.restart_alt_rounded,
              '恢复默认封面',
              '清除自定义封面，回到自动生成',
              'reset',
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}

/// 输入图片链接的简单对话框
Future<String?> showCoverUrlDialog(BuildContext context) async {
  final ctrl = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('输入图片链接'),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        keyboardType: TextInputType.url,
        decoration: const InputDecoration(
          hintText: 'https://example.com/cover.jpg',
          isDense: true,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () {
            final v = ctrl.text.trim();
            if (v.startsWith('http://') || v.startsWith('https://')) {
              Navigator.of(ctx).pop(v);
            }
          },
          child: const Text('确定'),
        ),
      ],
    ),
  );
  ctrl.dispose();
  return result;
}
