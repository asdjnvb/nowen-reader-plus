import 'package:flutter/material.dart';

import 'dart:async';

import '../../core/api.dart';
import 'novel_settings.dart';
import '../../widgets/ui.dart';

/// 小说阅读器的两个弹层：设置（P9d，含原「界面」面板的全部项）和目录。
///
/// 颜色全部走当前主题，所以夜间主题下弹层也是暗的；不用 Material 默认的
/// 底部面板底色，否则夜里会突然闪一块白。

Future<T?> _showSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double maxHeightFactor = 0.82,
}) {
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    builder: (ctx) {
      // 键盘弹出后可用高度要减掉它，否则带输入框的面板会被顶出屏幕
      final mq = MediaQuery.of(ctx);
      final avail = mq.size.height - mq.viewInsets.bottom;
      return Padding(
        padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: avail * maxHeightFactor),
          child: builder(ctx),
        ),
      );
    },
  );
}

/// 弹层外壳。palette 每次重建都重新取，切夜间主题时面板本身也跟着变暗，
/// 不会出现「白底 + 浅灰字」的不可读组合。
class _SheetShell extends StatelessWidget {
  const _SheetShell({required this.palette, required this.child});

  final NovelTheme palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              decoration: BoxDecoration(
                color: palette.line,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

class _SheetTitle extends StatelessWidget {
  const _SheetTitle({
    required this.title,
    required this.palette,
    this.trailing,
  });

  final String title;
  final NovelTheme palette;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 14, 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: palette.ink,
                letterSpacing: -0.01,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 一条「标签 + 滑杆 + 数值」
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.palette,
    required this.onChanged,
    this.divisions,
    this.display,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String? display;
  final NovelTheme palette;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 2, 10, 2),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: palette.sub),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: const Color(0xFF6366F1),
                inactiveTrackColor: palette.line,
                thumbColor: palette.card,
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 7.5,
                  elevation: 1,
                ),
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              display ?? value.toStringAsFixed(1),
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11.5, color: palette.sub),
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionChips<T> extends StatelessWidget {
  const _OptionChips({
    required this.options,
    required this.selected,
    required this.labelOf,
    required this.palette,
    required this.onPick,
    this.wrap = true,
  });

  final List<T> options;
  final T selected;
  final String Function(T) labelOf;
  final NovelTheme palette;
  final ValueChanged<T> onPick;
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final chips = <Widget>[
      for (final o in options)
        GestureDetector(
          onTap: () => onPick(o),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: o == selected
                  ? const Color(0xFF6366F1).withValues(alpha: 0.12)
                  : Colors.transparent,
              border: Border.all(
                color: o == selected ? const Color(0xFF6366F1) : palette.line,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              labelOf(o),
              style: TextStyle(
                fontSize: 12,
                fontWeight: o == selected ? FontWeight.w600 : FontWeight.w400,
                color: o == selected ? const Color(0xFF4F46E5) : palette.ctrl,
              ),
            ),
          ),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
      child: wrap
          ? Wrap(spacing: 7, runSpacing: 7, children: chips)
          : Row(
              children: <Widget>[
                for (var i = 0; i < chips.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: 7),
                  Expanded(child: Center(child: chips[i])),
                ],
              ],
            ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.palette,
    required this.onChanged,
    this.hint,
  });

  final String label;
  final String? hint;
  final bool value;
  final NovelTheme palette;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    label,
                    style: TextStyle(fontSize: 13, color: palette.ink),
                  ),
                  if (hint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        hint!,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: palette.sub,
                          height: 1.5,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 42,
              height: 24,
              padding: const EdgeInsets.all(2),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: value ? const Color(0xFF6366F1) : palette.line,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 3,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 12 套主题卡片（P9d 用，4 列）
class _ThemeGrid extends StatelessWidget {
  const _ThemeGrid({
    required this.palette,
    required this.current,
    required this.onPick,
  });

  final NovelTheme palette;
  final int current;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    String? lastGroup;
    final children = <Widget>[];
    for (var group in <String>['日间', '护眼', '夜间']) {
      if (group == lastGroup) continue;
      lastGroup = group;
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 12, 2, 7),
          child: Text(
            group,
            style: TextStyle(
              fontSize: 10.5,
              color: palette.sub,
              letterSpacing: 0.5,
            ),
          ),
        ),
      );
      children.add(
        Container(
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: 9,
            runSpacing: 9,
            children: <Widget>[
              for (var i = 0; i < NovelTheme.all.length; i++)
                if (NovelTheme.all[i].group == group)
                  GestureDetector(
                    onTap: () => onPick(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      width: 74,
                      padding: const EdgeInsets.fromLTRB(6, 7, 6, 8),
                      decoration: BoxDecoration(
                        color: NovelTheme.all[i].bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: i == current
                              ? const Color(0xFF6366F1)
                              : NovelTheme.all[i].line,
                          width: i == current ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        children: <Widget>[
                          Text(
                            '永',
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.1,
                              fontWeight: FontWeight.w600,
                              color: NovelTheme.all[i].ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            NovelTheme.all[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: i == current
                                  ? NovelTheme.all[i].ink
                                  : NovelTheme.all[i].sub,
                              fontWeight: i == current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

/// P9d「设置」：完整排版配置（含原先「界面」面板的字号 / 行距 / 字体 / 翻页）
Future<void> showNovelSettingsPanel(
  BuildContext context, {
  required NovelSettings settings,
  required ValueChanged<NovelSettings> onChanged,
}) {
  var s = settings;
  // 九宫格自定义：当前选中的格子（默认中间格，和默认「菜单」动作一致）
  var pickedCell = 4;
  return _showSheet<void>(
    context,
    maxHeightFactor: 0.9,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        void apply(NovelSettings next) {
          s = next;
          setSheet(() {});
          onChanged(next);
        }

        final palette = s.palette;
        return _SheetShell(
          palette: palette,
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 10),
            children: <Widget>[
              _SheetTitle(
                title: '小说阅读设置',
                palette: palette,
                trailing: TextButton(
                  onPressed: () => apply(const NovelSettings()),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '恢复默认',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF4F46E5)),
                  ),
                ),
              ),
              // 实时预览
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
                child: Text(
                  '实时预览 · ${palette.name}',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: palette.sub,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              Container(
                margin: const EdgeInsets.fromLTRB(18, 7, 18, 6),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: palette.bg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: palette.line),
                ),
                child: Text(
                  s.indent
                      ? '\u3000\u3000雨顺着屋檐落下来，她把伞收起来，靠在门边。桌上的旧书被风翻动了几次，停在某一页上。'
                      : '雨顺着屋檐落下来，她把伞收起来，靠在门边。桌上的旧书被风翻动了几次，停在某一页上。',
                  style: TextStyle(
                    fontSize: s.fontSize,
                    height: s.lineHeight,
                    color: palette.ink,
                    fontFamily: s.font.family,
                    letterSpacing: s.fontSize * 0.02,
                  ),
                ),
              ),
              _SliderRow(
                label: '字号',
                value: s.fontSize,
                min: 12,
                max: 32,
                divisions: 20,
                display: s.fontSize.toStringAsFixed(0),
                palette: palette,
                onChanged: (v) => apply(s.copyWith(fontSize: v)),
              ),
              _SliderRow(
                label: '行距',
                value: s.lineHeight,
                min: 1.3,
                max: 2.4,
                divisions: 22,
                display: s.lineHeight.toStringAsFixed(1),
                palette: palette,
                onChanged: (v) => apply(s.copyWith(lineHeight: v)),
              ),
              _SliderRow(
                label: '段距',
                value: s.paraSpacing,
                min: 0,
                max: 2,
                divisions: 20,
                display: s.paraSpacing.toStringAsFixed(1),
                palette: palette,
                onChanged: (v) => apply(s.copyWith(paraSpacing: v)),
              ),
              _SliderRow(
                label: '页边距',
                value: s.marginH,
                min: 14,
                max: 44,
                divisions: 15,
                display: s.marginH.toStringAsFixed(0),
                palette: palette,
                onChanged: (v) => apply(s.copyWith(marginH: v)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                child: Text(
                  '字体',
                  style: TextStyle(fontSize: 12.5, color: palette.sub),
                ),
              ),
              _OptionChips<NovelFont>(
                options: NovelFont.values,
                selected: s.font,
                labelOf: (f) => f.label,
                palette: palette,
                onPick: (f) => apply(s.copyWith(font: f)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                child: Text(
                  '对齐',
                  style: TextStyle(fontSize: 12.5, color: palette.sub),
                ),
              ),
              _OptionChips<TextAlign>(
                options: const <TextAlign>[
                  TextAlign.left,
                  TextAlign.justify,
                  TextAlign.center,
                ],
                selected: s.align,
                labelOf: (a) => switch (a) {
                  TextAlign.justify => '两端对齐',
                  TextAlign.center => '居中',
                  _ => '左对齐',
                },
                palette: palette,
                onPick: (a) => apply(s.copyWith(align: a)),
              ),
              _ToggleRow(
                label: '首行缩进 2 字',
                value: s.indent,
                palette: palette,
                onChanged: (v) => apply(s.copyWith(indent: v)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Text(
                  '主题（12 套）',
                  style: TextStyle(fontSize: 12.5, color: palette.sub),
                ),
              ),
              _ThemeGrid(
                palette: palette,
                current: s.theme,
                onPick: (i) => apply(s.copyWith(theme: i)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                child: Text(
                  '翻页',
                  style: TextStyle(fontSize: 12.5, color: palette.sub),
                ),
              ),
              _OptionChips<NovelPageEffect>(
                options: NovelPageEffect.values,
                selected: s.effect,
                labelOf: (e) => e.label,
                palette: palette,
                onPick: (e) => apply(s.copyWith(effect: e)),
              ),
              const SizedBox(height: 4),
              _ToggleRow(
                label: '音量键翻页',
                value: s.volumeKeys,
                palette: palette,
                onChanged: (v) => apply(s.copyWith(volumeKeys: v)),
              ),
              _ToggleRow(
                label: '自动翻页',
                hint: s.autoSeconds > 0
                    ? '每 ${s.autoSeconds} 秒翻一页'
                    : '开启后会自动往下翻',
                value: s.autoSeconds > 0,
                palette: palette,
                onChanged: (v) => apply(s.copyWith(autoSeconds: v ? 20 : 0)),
              ),
              _ToggleRow(
                label: '页脚显示进度',
                value: s.showBattery,
                palette: palette,
                onChanged: (v) => apply(s.copyWith(showBattery: v)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '点击区域 · 九宫格',
                        style: TextStyle(fontSize: 12.5, color: palette.sub),
                      ),
                    ),
                    Text(
                      '第 ${pickedCell + 1} 格 · ${s.tapGrid[pickedCell].label}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF4F46E5),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Column(
                  children: <Widget>[
                    for (var r = 0; r < 3; r++) ...<Widget>[
                      if (r > 0) const SizedBox(height: 4),
                      Row(
                        children: <Widget>[
                          for (var c = 0; c < 3; c++) ...<Widget>[
                            if (c > 0) const SizedBox(width: 4),
                            Expanded(
                              child: _TapGridCell(
                                label: s.tapGrid[r * 3 + c].label,
                                selected: pickedCell == r * 3 + c,
                                palette: palette,
                                onTap: () =>
                                    setSheet(() => pickedCell = r * 3 + c),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Text(
                  '默认左右两列翻页、中列呼出菜单；点格子后从下方选该格动作。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: palette.sub,
                    height: 1.55,
                  ),
                ),
              ),
              _OptionChips<NovelTapAction>(
                options: NovelTapAction.values,
                selected: s.tapGrid[pickedCell],
                labelOf: (a) => a.label,
                palette: palette,
                onPick: (a) {
                  final grid = List<NovelTapAction>.of(s.tapGrid);
                  grid[pickedCell] = a;
                  apply(s.copyWith(tapGrid: grid));
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
                child: Text(
                  '字号 / 行距 / 主题 / 翻页会随阅读偏好同步到服务端（scope global_novel），'
                  '页边距、段距、缩进只在本机生效。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: palette.sub,
                    height: 1.65,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// 目录。章节可能上千条，用 builder 按需建。
Future<void> showNovelToc(
  BuildContext context, {
  required NovelTheme palette,
  required List<PageEntry> entries,
  required int current,
  required ValueChanged<int> onPick,
}) {
  return _showSheet<void>(
    context,
    maxHeightFactor: 0.86,
    builder: (ctx) => _SheetShell(
      palette: palette,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _SheetTitle(
            title: '目录 · ${entries.length} 章',
            palette: palette,
            trailing: Text(
              '第 ${current + 1} 章',
              style: TextStyle(fontSize: 11, color: palette.sub),
            ),
          ),
          Flexible(
            child: _NovelTocList(
              entries: entries,
              current: current,
              palette: palette,
              onPick: (i) {
                Navigator.of(context).pop();
                onPick(i);
              },
            ),
          ),
        ],
      ),
    ),
  );
}

/// 目录列表：打开时把当前章定位在第二行，上面留一行显示上一章。
///
/// 目录可能上千章，用固定行高 + initialScrollOffset 才能不靠逐条测量
/// 就把当前章放到准确位置。
class _NovelTocList extends StatefulWidget {
  const _NovelTocList({
    required this.entries,
    required this.current,
    required this.palette,
    required this.onPick,
  });

  final List<PageEntry> entries;
  final int current;
  final NovelTheme palette;
  final ValueChanged<int> onPick;

  @override
  State<_NovelTocList> createState() => _NovelTocListState();
}

class _NovelTocListState extends State<_NovelTocList> {
  static const double _rowHeight = 44;

  late final ScrollController _controller;

  @override
  void initState() {
    super.initState();
    // 第一段 = 当前章；当前章是第 1 章时没有上一章，直接置顶
    final offset =
        (widget.current - 1).clamp(0, widget.entries.length) * _rowHeight;
    _controller = ScrollController(initialScrollOffset: offset.toDouble());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final entries = widget.entries;
    final current = widget.current;
    return ListView.builder(
      controller: _controller,
      itemExtent: _rowHeight,
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: entries.length,
      itemBuilder: (_, i) {
        final e = entries[i].label.isEmpty ? '第 ${i + 1} 章' : entries[i].label;
        final isCurrent = i == current;
        return InkWell(
          onTap: () => widget.onPick(i),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: isCurrent
                  ? const Color(0xFF6366F1).withValues(alpha: 0.08)
                  : Colors.transparent,
              border: Border(
                bottom: BorderSide(color: palette.line, width: 0.6),
              ),
            ),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 34,
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: isCurrent ? const Color(0xFF6366F1) : palette.sub,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    e,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: isCurrent
                          ? const Color(0xFF4F46E5)
                          : palette.ink,
                      fontWeight: isCurrent
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                if (isCurrent)
                  Text(
                    '当前',
                    style: TextStyle(fontSize: 10.5, color: palette.sub),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 全书搜索（原型 P8 的放大镜）。走后端 `/api/comics/:id/search`，
/// 服务端逐章扫正文并按章聚合，客户端点一条直接跳到那一章的第一处命中。
Future<void> showNovelSearch(
  BuildContext context, {
  required NovelTheme palette,
  required String bookTitle,
  required Future<NovelBookSearch> Function(String query) onSearch,
  required void Function(NovelSearchHit hit, String query) onPick,
}) {
  // 搜索是整屏交互：用底部面板的话，键盘一起来可用高度就没了，
  // 面板会塌成 0 高（而且平板上一半屏幕被键盘吃掉）。走独立页面。
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => _SearchSheet(
        palette: palette,
        bookTitle: bookTitle,
        onSearch: onSearch,
        onPick: onPick,
      ),
    ),
  );
}

class _SearchSheet extends StatefulWidget {
  const _SearchSheet({
    required this.palette,
    required this.bookTitle,
    required this.onSearch,
    required this.onPick,
  });

  final NovelTheme palette;
  final String bookTitle;
  final Future<NovelBookSearch> Function(String query) onSearch;
  final void Function(NovelSearchHit hit, String query) onPick;

  @override
  State<_SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<_SearchSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode(debugLabel: 'novel-search');
  Timer? _debounce;

  NovelBookSearch _result = NovelBookSearch.empty;
  String _query = '';
  bool _loading = false;
  bool _searched = false;
  String? _error;

  /// 请求序号：慢请求回来时如果已经不是最新一次，直接丢掉
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _query = '';
        _result = NovelBookSearch.empty;
        _searched = false;
        _loading = false;
        _error = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 320), () => _run(trimmed));
  }

  Future<void> _run(String q) async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
      _query = q;
    });
    try {
      final res = await widget.onSearch(q);
      if (!mounted || seq != _seq) return;
      setState(() {
        _result = res;
        _loading = false;
        _searched = true;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _searched = true;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _searched = true;
        _error = '搜索失败，检查网络后重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Scaffold(
      backgroundColor: palette.bg,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            SizedBox(
              height: 52,
              child: Row(
                children: <Widget>[
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('novel-search-back'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 18,
                      color: palette.ctrl,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '搜索全书',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
              child: UiSearchCard(
                height: 46,
                radius: 8,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                fill: palette.card,
                border: palette.line,
                accent: const Color(0xFF6366F1),
                iconColor: palette.sub,
                controller: _controller,
                focusNode: _focus,
                hint: '搜索整本书的正文…',
                textStyle: TextStyle(fontSize: 13.5, color: palette.ink),
                hintStyle: TextStyle(fontSize: 13.5, color: palette.sub),
                onChanged: _onChanged,
                suffix: _controller.text.isNotEmpty
                    ? GestureDetector(
                        onTap: () {
                          _controller.clear();
                          _onChanged('');
                        },
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: palette.sub,
                        ),
                      )
                    : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.bookTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: palette.sub),
                    ),
                  ),
                  Text(
                    _statusText(),
                    style: TextStyle(fontSize: 11, color: palette.sub),
                  ),
                ],
              ),
            ),
            Expanded(child: _buildList(palette)),
          ],
        ),
      ),
    );
  }

  String _statusText() {
    if (_loading) return '正在搜索整本书…';
    if (_error != null) return '出错了';
    if (!_searched) return '会扫完整本书，稍等几秒';
    if (_result.results.isEmpty) return '没有命中';
    final extra = _result.truncated ? '（已截断）' : '';
    return '${_result.matchedChapters} 章 · ${_result.totalMatches} 处$extra';
  }

  Widget _buildList(NovelTheme palette) {
    if (_loading && _result.results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 30, 18, 40),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.sub,
            ),
          ),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 28, 18, 38),
        child: Text(
          _error!,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, height: 1.7, color: palette.sub),
        ),
      );
    }
    if (_result.results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 26, 18, 34),
        child: Text(
          _searched ? '整本书里都没有「$_query」' : '输入关键词，会搜索全书所有章节',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, height: 1.7, color: palette.sub),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: _result.results.length,
      itemBuilder: (ctx, i) {
        final r = _result.results[i];
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            Navigator.of(ctx).pop();
            widget.onPick(r, _query);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 9, 18, 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        r.chapterTitle.isEmpty
                            ? '第 ${r.chapterIndex + 1} 章'
                            : r.chapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${r.matchCount} 处',
                      style: TextStyle(fontSize: 11, color: palette.sub),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                _previewLine(r.matchText, palette),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 片段里的关键词标成强调色，一眼看得出命中在哪
  Widget _previewLine(String text, NovelTheme palette) {
    final base = TextStyle(fontSize: 12, height: 1.5, color: palette.sub);
    final mark = base.copyWith(
      color: const Color(0xFF4F46E5),
      fontWeight: FontWeight.w600,
    );
    final at = _query.isEmpty
        ? -1
        : text.toLowerCase().indexOf(_query.toLowerCase());
    if (at < 0) {
      return Text(
        text,
        style: base,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text.rich(
      TextSpan(
        children: <TextSpan>[
          TextSpan(text: text.substring(0, at), style: base),
          TextSpan(text: text.substring(at, at + _query.length), style: mark),
          TextSpan(text: text.substring(at + _query.length), style: base),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// 九宫格里的一格：选中格实心紫 + 白字（和全局选中芯片一致）。
class _TapGridCell extends StatelessWidget {
  const _TapGridCell({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final NovelTheme palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF6366F1)
              : const Color(0xFF6366F1).withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? const Color(0xFF6366F1) : palette.line,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? Colors.white : palette.ctrl,
          ),
        ),
      ),
    );
  }
}
