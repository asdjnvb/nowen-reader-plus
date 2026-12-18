import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 「转移书库」对话框的返回值：目标书库 + 冲突策略。
class MoveToLibraryChoice {
  const MoveToLibraryChoice({
    required this.libraryId,
    required this.libraryName,
    this.conflictStrategy = 'fail',
  });

  final String libraryId;
  final String libraryName;

  /// fail / skip / rename（系列转移固定 fail，不展示该选项）
  final String conflictStrategy;
}

/// 选择目标书库（+ 可选的冲突策略）的通用对话框。
///
/// 详情页单本、系列页整部、书架多选批量三处共用，避免各自造轮子。
/// [libraries] 传入前由调用方过滤掉源书库、无管理权限、锁定、停用的库。
/// [showStrategy] 为 false 时不显示冲突策略（系列转移只接受 fail）。
Future<MoveToLibraryChoice?> showMoveToLibraryDialog(
  BuildContext context, {
  required String title,
  required List<LibraryRef> libraries,
  bool showStrategy = true,
  int count = 1,
}) {
  return showDialog<MoveToLibraryChoice>(
    context: context,
    builder: (dctx) => _MoveToLibraryDialog(
      title: title,
      libraries: libraries,
      showStrategy: showStrategy,
      count: count,
    ),
  );
}

/// 弹窗只需要书库的这几项，调用方用自己的 LibraryInfo 转成它即可。
class LibraryRef {
  const LibraryRef({
    required this.id,
    required this.name,
    required this.typeLabel,
  });

  final String id;
  final String name;
  final String typeLabel;

  String get display => typeLabel.isEmpty ? name : '$name · $typeLabel';
}

class _MoveToLibraryDialog extends StatefulWidget {
  const _MoveToLibraryDialog({
    required this.title,
    required this.libraries,
    required this.showStrategy,
    required this.count,
  });

  final String title;
  final List<LibraryRef> libraries;
  final bool showStrategy;
  final int count;

  @override
  State<_MoveToLibraryDialog> createState() => _MoveToLibraryDialogState();
}

class _MoveToLibraryDialogState extends State<_MoveToLibraryDialog> {
  String? _libId;
  String _strategy = 'fail';

  static const _strategies = <(String, String)>[
    ('fail', '冲突则失败'),
    ('skip', '跳过冲突项'),
    ('rename', '自动改名'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final libs = widget.libraries;
    final selectedId = _libId ?? (libs.isNotEmpty ? libs.first.id : null);
    final scope = widget.count > 1 ? '这 ${widget.count} 项' : '这本书';

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '把$scope物理移动到目标书库，阅读进度、书签、标签、分享等都会保留；转移后书的位置会变化。',
              style: TextStyle(fontSize: 12, color: c.sub, height: 1.6),
            ),
            const SizedBox(height: 16),
            if (libs.isEmpty)
              Text(
                '没有可转移到的书库：目标书库需要已启用、未锁定，且你有管理权限。',
                style: TextStyle(fontSize: 12.5, color: c.sub),
              )
            else ...<Widget>[
              Text('目标书库', style: TextStyle(fontSize: 12, color: c.muted)),
              const SizedBox(height: 6),
              Container(
                decoration: BoxDecoration(
                  color: c.fill,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                child: DropdownButton<String>(
                  value: selectedId,
                  isExpanded: true,
                  underline: const SizedBox.shrink(),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  items: <DropdownMenuItem<String>>[
                    for (final l in libs)
                      DropdownMenuItem<String>(
                        value: l.id,
                        child: Text(
                          l.display,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => _libId = v),
                ),
              ),
            ],
            if (widget.showStrategy) ...<Widget>[
              const SizedBox(height: 16),
              Text('同名冲突时', style: TextStyle(fontSize: 12, color: c.muted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  for (final (value, label) in _strategies)
                    ChoiceChip(
                      label: Text(label),
                      selected: _strategy == value,
                      onSelected: (_) => setState(() => _strategy = value),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: libs.isEmpty
              ? null
              : () {
                  final id = selectedId!;
                  final lib = libs.firstWhere((l) => l.id == id);
                  Navigator.of(context).pop(
                    MoveToLibraryChoice(
                      libraryId: id,
                      libraryName: lib.name,
                      conflictStrategy: widget.showStrategy ? _strategy : 'fail',
                    ),
                  );
                },
          child: const Text('开始转移'),
        ),
      ],
    );
  }
}
