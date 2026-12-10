import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/theme.dart';
import 'popover.dart';

/// P2 的「浏览书库」芯片条：全部 → 各书库（带本数）。
///
/// 原型里它占的正是老版「漫画 / 小说」分段控件的位置，
/// 所以选中的口径是「书库」而不是「类型」：全部书库 = 不带 libraryIds。
class LibraryStrip extends StatelessWidget {
  const LibraryStrip({
    super.key,
    required this.libraries,
    required this.selectedIds,
    required this.onPick,
    this.onToggle,
    this.allCount,
    this.counts = const <String, int>{},
    this.onlineSelected = false,
    this.onlineCount = 0,
    this.onToggleOnline,
  });

  final List<LibraryInfo> libraries;

  /// 已选书库，空表示「全部书库」。可以多选，后端 `libraryIds=a,b`。
  final List<String> selectedIds;

  /// 「全部」：清空选择
  final ValueChanged<String?> onPick;

  /// 某个库：只选它 / 取消它。不给就退回 [onPick] 的单选行为。
  final ValueChanged<String>? onToggle;

  /// 「全部」芯片上的数字。书架按系列折叠后条目数会少于各库 comicCount 之和，
  /// 这个值由调用方给，保证和顶部副标题一致。
  final int? allCount;

  /// 各书库折叠后的条目数，缺省时退回后端给的 comicCount
  final Map<String, int> counts;

  /// 「在线小说」虚拟书库：与本地书库互斥，走 contentType=online
  final bool onlineSelected;
  final int onlineCount;
  final VoidCallback? onToggleOnline;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final total = libraries.fold<int>(0, (sum, l) => sum + (l.comicCount ?? 0));

    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        children: <Widget>[
          _LibChip(
            label: '全部',
            count: allCount ?? (libraries.isEmpty ? null : total),
            active: selectedIds.isEmpty,
            onTap: () => onPick(null),
            colors: c,
          ),
          for (final lib in libraries)
            _LibChip(
              label: lib.name,
              count: counts[lib.id] ?? lib.comicCount,
              active: selectedIds.contains(lib.id),
              onTap: () =>
                  onToggle != null ? onToggle!(lib.id) : onPick(lib.id),
              colors: c,
            ),
          if (onToggleOnline != null)
            _LibChip(
              label: '在线小说',
              count: onlineCount,
              active: onlineSelected,
              onTap: onToggleOnline!,
              colors: c,
              online: true,
            ),
        ],
      ),
    );
  }
}

class _LibChip extends StatelessWidget {
  const _LibChip({
    required this.label,
    required this.count,
    required this.active,
    required this.onTap,
    required this.colors,
    this.online = false,
  });

  final String label;
  final int? count;
  final bool active;
  final VoidCallback onTap;
  final AppColors colors;

  /// 在线书库：芯片上带一个「在线」小角标（原型 `.libchip.ol`）
  final bool online;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final fg = active ? const Color(0xFFFFFFFF) : c.ink;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.accent : c.card,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: active ? c.accent : c.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: fg,
                ),
              ),
              if (online) ...<Widget>[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: active ? const Color(0x44FFFFFF) : c.accentWash,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '在线',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                      color: active ? const Color(0xFFFFFFFF) : c.accent,
                    ),
                  ),
                ),
              ],
              if (count != null && count! > 0) ...<Widget>[
                const SizedBox(width: 5),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: active ? const Color(0xCCFFFFFF) : c.sub,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 书架顶栏「选择书库」的浮层（原型 P2 的 libsheet）。
///
/// 和搜索页的筛选胶囊用同一套浮层：贴着标题往下展开，不再弹整屏底部抽屉。
/// 返回值用 [PopoverPick] 包一层 —— 直接关掉返回 null，选「全部书库」返回
/// `PopoverPick(null)`，两者含义不同。
Future<PopoverPick<String?>?> showLibrarySheet(
  BuildContext context, {
  required GlobalKey anchor,
  required List<LibraryInfo> libraries,
  required List<String> selectedIds,
  required ValueChanged<List<String>> onChanged,
  Map<String, int> counts = const <String, int>{},
  PopoverAlign align = PopoverAlign.left,
  VoidCallback? onManage,
  bool onlineSelected = false,
  int onlineCount = 0,
  VoidCallback? onToggleOnline,
}) {
  return showAnchorPopover<PopoverPick<String?>>(
    context,
    anchor: anchor,
    width: 250,
    align: align,
    builder: (view, close, maxHeight) => _LibraryPicker(
      libraries: libraries,
      selectedIds: selectedIds,
      counts: counts,
      onManage: onManage,
      maxHeight: maxHeight,
      onChanged: onChanged,
      close: close,
      onlineSelected: onlineSelected,
      onlineCount: onlineCount,
      onToggleOnline: onToggleOnline,
    ),
  );
}

/// 书库多选：每勾一个即时生效（提交给 [onChanged]），「完成」只负责收起浮层。
class _LibraryPicker extends StatefulWidget {
  const _LibraryPicker({
    required this.libraries,
    required this.selectedIds,
    required this.counts,
    required this.maxHeight,
    required this.onChanged,
    required this.close,
    this.onManage,
    this.onlineSelected = false,
    this.onlineCount = 0,
    this.onToggleOnline,
  });

  final List<LibraryInfo> libraries;
  final List<String> selectedIds;
  final Map<String, int> counts;
  final double maxHeight;
  final ValueChanged<List<String>> onChanged;
  final ValueChanged<PopoverPick<String?>?> close;

  /// 书库管理（排序 / 显隐 / 新建）入口。传 null 就不显示这一行。
  final VoidCallback? onManage;

  final bool onlineSelected;
  final int onlineCount;
  final VoidCallback? onToggleOnline;

  @override
  State<_LibraryPicker> createState() => _LibraryPickerState();
}

class _LibraryPickerState extends State<_LibraryPicker> {
  late final List<String> _picked = <String>[...widget.selectedIds];

  void _toggle(String id) {
    setState(() {
      if (!_picked.remove(id)) _picked.add(id);
    });
    widget.onChanged(<String>[..._picked]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final libraries = widget.libraries;
    final total = libraries.isEmpty
        ? null
        : libraries.fold<int>(
            0,
            (sum, l) => sum + (widget.counts[l.id] ?? l.comicCount ?? 0),
          );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            children: <Widget>[
              Text(
                '选择书库',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.sub,
                ),
              ),
              const Spacer(),
              Text(
                '${libraries.length + 1} 个',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight - 90),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 6),
            children: <Widget>[
              PopoverRow(
                label: '全部书库',
                count: total,
                selected: _picked.isEmpty,
                height: 42,
                onTap: () {
                  setState(_picked.clear);
                  widget.onChanged(const <String>[]);
                },
              ),
              for (final lib in libraries)
                PopoverRow(
                  label: lib.name,
                  count: widget.counts[lib.id] ?? lib.comicCount,
                  selected: _picked.contains(lib.id),
                  height: 42,
                  onTap: () => _toggle(lib.id),
                ),
              if (widget.onToggleOnline != null) ...<Widget>[
                PopoverRow(
                  label: '在线小说',
                  sub: '来自在线书源 · 仅小说',
                  count: widget.onlineCount,
                  selected: widget.onlineSelected,
                  height: 50,
                  // 在线与本地互斥，切过去就收起浮层，下次打开时选中态是新的
                  onTap: () {
                    widget.onToggleOnline!();
                    widget.close(null);
                  },
                  leading: Icon(
                    Icons.cloud_outlined,
                    size: 15,
                    color: c.accent,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (widget.onManage != null) ...<Widget>[
          Container(
            height: 0.8,
            margin: const EdgeInsets.symmetric(horizontal: 12),
            color: c.line,
          ),
          InkWell(
            onTap: () {
              widget.close(null);
              widget.onManage!();
            },
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: <Widget>[
                  Icon(Icons.tune_rounded, size: 15, color: c.sub),
                  const SizedBox(width: 8),
                  Text('管理书库', style: TextStyle(fontSize: 13, color: c.sub)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
        ],
      ],
    );
  }
}
