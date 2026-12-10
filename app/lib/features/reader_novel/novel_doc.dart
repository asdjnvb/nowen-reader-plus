import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/models.dart';
import 'novel_settings.dart';

/// 章节正文 → 段落数组。
///
/// EPUB/MOBI 回来的是 HTML 片段，TXT 是纯文本。两种都收敛成「一段一个字符串」，
/// 交给 [NovelLayoutEngine] 分页。HTML 里的 `<img>` 会变成一个「图片段」——
/// 服务端已经把相对路径重写成 `/api/comics/:id/epub-resource/...`，
/// 客户端按 [imageUrlOf] 取出来单独加载、按块排版。
List<String> chapterParagraphs(ChapterContent chapter) {
  final raw = chapter.content;
  if (raw.trim().isEmpty) return const <String>[];

  final List<String> lines;
  if (chapter.isHtml) {
    var s = raw;
    // 脚本 / 样式 / head 整块删掉，别让它们变成正文
    s = s.replaceAll(
      RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false),
      '',
    );
    s = s.replaceAll(
      RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false),
      '',
    );
    s = s.replaceAll(
      RegExp(r'<head[^>]*>[\s\S]*?</head>', caseSensitive: false),
      '',
    );
    // 图片：先换成占位段（独立成行），剩下的标签后面再统一清掉。
    // 没有 src 的 <img> 直接扔，免得留一个空块。
    s = s.replaceAllMapped(RegExp(r'<img\b[^>]*>', caseSensitive: false), (m) {
      final tag = m.group(0)!;
      final src = RegExp(
        r'''\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')''',
        caseSensitive: false,
      ).firstMatch(tag);
      final url = (src?.group(1) ?? src?.group(2) ?? '').trim();
      if (url.isEmpty) return '\n';
      return '\n$kNovelImageMark$url\n';
    });
    // 换行标签
    s = s.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    // 块级标签的开关都当换行，段落边界靠它
    s = s.replaceAll(
      RegExp(
        r'</?(p|div|h[1-6]|li|tr|section|article|blockquote|pre)\b[^>]*>',
        caseSensitive: false,
      ),
      '\n',
    );
    s = s.replaceAll(RegExp(r'<[\s\S]*?>'), '');
    s = decodeHtmlEntities(s);
    lines = s.split(RegExp(r'\r?\n'));
  } else {
    lines = raw.split(RegExp(r'\r?\n'));
  }

  final out = <String>[];
  for (var line in lines) {
    if (line.startsWith(kNovelImageMark)) {
      final url = line.substring(kNovelImageMark.length).trim();
      if (url.isNotEmpty) out.add('$kNovelImageMark$url');
      continue;
    }
    // 去掉首尾空白与正文里已有的全角缩进，缩进交给设置开关统一控制
    line = line.replaceAll('\u00A0', ' ').trim();
    line = line.replaceFirst(RegExp(r'^[\u3000\s]+'), '');
    line = line.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
    if (line.isEmpty) continue;
    out.add(line);
  }
  return out;
}

/// 图片段的前缀。用 \u0001 而不是 \u0000：后者在 [decodeHtmlEntities] 里会被清掉。
const String kNovelImageMark = '\u0001IMG\u0001';

/// 这一段是不是图片（正文图、封面页）
bool isImageParagraph(String s) => s.startsWith(kNovelImageMark);

/// 图片段里的资源地址（多半是 `/api/comics/:id/epub-resource/...`）
String imageUrlOf(String s) =>
    isImageParagraph(s) ? s.substring(kNovelImageMark.length) : '';

/// 只解最常见的几种实体。正文里的 `&amp;` 不解会直接显示成字符码。
String decodeHtmlEntities(String input) {
  const named = <String, String>{
    'nbsp': ' ',
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'mdash': '—',
    'ndash': '–',
    'hellip': '…',
    'ldquo': '“',
    'rdquo': '”',
    'lsquo': '‘',
    'rsquo': '’',
    'middot': '·',
    'bull': '•',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'deg': '°',
  };
  var s = input.replaceAllMapped(
    RegExp(r'&(#x?[0-9A-Fa-f]{2,6}|[A-Za-z]{2,8});'),
    (m) {
      final body = m.group(1)!;
      if (body.startsWith('#x') || body.startsWith('#X')) {
        final code = int.tryParse(body.substring(2), radix: 16);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      }
      if (body.startsWith('#')) {
        final code = int.tryParse(body.substring(1));
        return code == null ? m.group(0)! : String.fromCharCode(code);
      }
      return named[body.toLowerCase()] ?? m.group(0)!;
    },
  );
  // HTML 里 &#39; 之外的零散 &nbsp; 已覆盖，这里收尾掉残渣
  s = s.replaceAll('\u0000', '');
  return s;
}

/// 一页由若干「段内片段」拼成。同一段可以跨页，所以片段用段内 y 区间表示。
class NovelPageSlice {
  const NovelPageSlice({
    required this.paragraph,
    required this.top,
    required this.bottom,
    required this.paragraphStart,
  });

  final int paragraph;

  /// 这一段在这一页是不是从段首开始（决定要不要补段间距）
  final bool paragraphStart;

  /// 段内起始 y（含）
  final double top;

  /// 段内结束 y（不含）
  final double bottom;

  double get height => bottom - top;
}

class NovelPageData {
  const NovelPageData(this.slices);

  final List<NovelPageSlice> slices;

  bool get isEmpty => slices.isEmpty;
}

/// 一章的分页结果。`painters` 是整章的段落排版结果，绘制时按片段裁切复用，
/// 避免「按行切片重新排版」造成的断行漂移。
class NovelChapterLayout {
  NovelChapterLayout({
    required this.paragraphs,
    required this.painters,
    required this.pages,
    required this.width,
    required this.height,
    required this.signature,
    this.indentShift = 0,
    this.paraGap = 0,
    this.images = const <String, ui.Image>{},
  });

  final List<String> paragraphs;
  final List<TextPainter> painters;
  final List<NovelPageData> pages;
  final double width;
  final double height;
  final String signature;

  /// 本章用到的图片（url → 已解码位图）。绘制时按片段裁切平移复用。
  final Map<String, ui.Image> images;

  /// 正文里凭空补的全角缩进字符数（0 或 2）。
  /// 搜索偏移是按 [paragraphs] 原文算的，画高亮时要补回这段偏移。
  final int indentShift;

  final double paraGap;

  /// 段内 y → 页内 y 的累加口径必须和 [NovelPagePainter.paint] 完全一致，
  /// 否则跳转定位会差一行。这里抽成一处，绘制与搜索共用。
  List<double> pageOffsets(NovelPageData page) {
    final out = <double>[];
    var y = 0.0;
    for (var k = 0; k < page.slices.length; k++) {
      final slice = page.slices[k];
      if (slice.height <= 0) {
        out.add(y);
        continue;
      }
      if (k > 0 && slice.paragraphStart) y += paraGap;
      out.add(y);
      y += slice.height;
    }
    return out;
  }

  int get pageCount => pages.length;

  /// 章节内位置比例，用于进度回写（后端 `positionRatio` 就是章节内比例）
  double ratioOf(int page) {
    if (pages.isEmpty) return 0;
    return ((page + 1) / pages.length).clamp(0.0, 1.0);
  }

  void dispose() {
    for (final p in painters) {
      p.dispose();
    }
  }
}

/// 一段排版块：要么是文本（有 TextPainter），要么是图片（有 url + 尺寸）。
class _Block {
  _Block.text(this.index, this.painter)
    : imageUrl = '',
      image = null,
      imageW = 0,
      imageH = 0;

  _Block.image(this.index, this.imageUrl, this.image, this.imageW, this.imageH)
    : painter = null;

  final int index;
  final TextPainter? painter;
  final String imageUrl;
  final ui.Image? image;
  final double imageW;
  final double imageH;
}

/// 分页引擎。
///
/// 做法：每段单独用 [TextPainter] 排版一次，拿到真实行高（`computeLineMetrics`），
/// 再按「行」往页里填。这样跨段、跨页都不会丢字或重复，字号/行距/页边距一改就重排。
/// 图片段按「整块」参与分页，绝不从中间截断。
class NovelLayoutEngine {
  /// 一页至少要有这么多行，否则说明可用高度算错了，直接兜底单行
  static const double _minPageHeight = 40;

  /// 单张图最多占一页的多少比例 —— 整页图会顶掉页脚和上下留白
  static const double _maxImagePageRatio = 0.86;

  static NovelChapterLayout layout({
    required List<String> paragraphs,
    required NovelSettings settings,
    required double maxWidth,
    required double maxHeight,
    Map<String, ui.Image> images = const <String, ui.Image>{},
  }) {
    final palette = settings.palette;
    final style = TextStyle(
      fontSize: settings.fontSize,
      height: settings.lineHeight,
      color: palette.ink,
      fontFamily: settings.font.family,
      fontFamilyFallback: const <String>[
        'Noto Sans CJK SC',
        'Noto Serif CJK SC',
      ],
      letterSpacing: settings.fontSize * 0.02,
      leadingDistribution: TextLeadingDistribution.even,
    );

    final blocks = <_Block>[];
    for (var i = 0; i < paragraphs.length; i++) {
      final para = paragraphs[i];
      if (isImageParagraph(para)) {
        final url = imageUrlOf(para);
        final img = images[url];
        final size = img == null
            // 图还没下回来：先按 3:2 占个位，图到了会触发一次重排
            ? Size(maxWidth, maxWidth / 1.5)
            : _fitImage(img, maxWidth, maxHeight);
        blocks.add(_Block.image(i, url, img, size.width, size.height));
        continue;
      }
      final text = settings.indent ? '\u3000\u3000$para' : para;
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textAlign: settings.align,
        textDirection: TextDirection.ltr,
        textHeightBehavior: const TextHeightBehavior(
          applyHeightToFirstAscent: true,
          applyHeightToLastDescent: true,
          leadingDistribution: TextLeadingDistribution.even,
        ),
      )..layout(maxWidth: maxWidth);
      blocks.add(_Block.text(i, tp));
    }

    // painters 与 paragraphs 一一对应（图片段给一个空 painter），
    // 搜索高亮、命中定位都按「段下标」取值，不能因为图片错位。
    final painters = <TextPainter>[];
    for (final b in blocks) {
      painters.add(
        b.painter ??
            (TextPainter(
              text: const TextSpan(text: ''),
              textDirection: TextDirection.ltr,
            )..layout()),
      );
    }

    final pages = _paginate(
      blocks: blocks,
      maxHeight: math.max(maxHeight, _minPageHeight),
      paraGap: settings.paraGap,
    );

    return NovelChapterLayout(
      paragraphs: paragraphs,
      painters: painters,
      pages: pages.isEmpty
          ? <NovelPageData>[const NovelPageData(<NovelPageSlice>[])]
          : pages,
      width: maxWidth,
      height: maxHeight,
      signature: settings.signature,
      indentShift: settings.indent ? 2 : 0,
      paraGap: settings.paraGap,
      images: images,
    );
  }

  /// 图片在正文里的显示尺寸：小图不放大，大图按宽度铺满，
  /// 再高的图也不能超过一页的可视高度。
  static Size _fitImage(ui.Image img, double maxWidth, double maxHeight) {
    final iw = img.width.toDouble();
    final ih = img.height.toDouble();
    if (iw <= 0 || ih <= 0) return Size(maxWidth, maxWidth / 1.5);
    var w = math.min(iw, maxWidth);
    var h = w * ih / iw;
    final cap = maxHeight * _maxImagePageRatio;
    if (h > cap) {
      h = cap;
      w = h * iw / ih;
    }
    return Size(w, h);
  }

  static List<NovelPageData> _paginate({
    required List<_Block> blocks,
    required double maxHeight,
    required double paraGap,
  }) {
    final pages = <NovelPageData>[];
    var slices = <NovelPageSlice>[];
    // 当前页已占高度（不含尚未落位的段间距）
    var used = 0.0;

    for (final b in blocks) {
      // ---- 图片块：整块原子，放不下就整张挪到下一页 ----
      if (b.imageUrl.isNotEmpty) {
        final gap = used > 0 ? paraGap : 0.0;
        if (used > 0 && used + gap + b.imageH > maxHeight + 0.5) {
          pages.add(NovelPageData(slices));
          slices = <NovelPageSlice>[];
          used = 0;
        }
        slices.add(
          NovelPageSlice(
            paragraph: b.index,
            top: 0,
            bottom: b.imageH,
            paragraphStart: true,
          ),
        );
        used += (used > 0 ? paraGap : 0) + b.imageH;
        continue;
      }

      final tp = b.painter!;
      final metrics = tp.computeLineMetrics();
      if (metrics.isEmpty) continue;

      var chunkStartLine = 0;
      var chunkStartY = metrics.first.baseline - metrics.first.ascent;
      var lastBottom = chunkStartY;
      // 段间距属于「这一段的开头」，要在每一行的占用里都算进去，
      // 否则最后一行判断能过、实际排版却超出页高（差正好一个段距）
      var gap = used > 0 ? paraGap : 0.0;

      for (var j = 0; j < metrics.length; j++) {
        final m = metrics[j];
        final top = m.baseline - m.ascent;
        final bottom = top + m.height;

        final needed = gap + (bottom - chunkStartY);

        // 放不下就换页：把 [chunkStartLine, j) 这几行留在当前页
        if (used + needed > maxHeight + 0.5 && used > 0) {
          // 一行都没装进来的情况（本段第一行就放不下）不要产出零高片段，
          // 否则会出现「空白页 + 整段挪到下一页」的错位
          if (lastBottom > chunkStartY) {
            slices.add(
              NovelPageSlice(
                paragraph: b.index,
                top: chunkStartY,
                bottom: lastBottom,
                paragraphStart: chunkStartLine == 0,
              ),
            );
          }
          pages.add(NovelPageData(slices));
          slices = <NovelPageSlice>[];
          used = 0;
          chunkStartLine = j;
          chunkStartY = top;
          lastBottom = bottom;
          gap = 0;
          continue;
        }
        lastBottom = bottom;
      }

      // 段落剩下的部分并进当前页
      slices.add(
        NovelPageSlice(
          paragraph: b.index,
          top: chunkStartY,
          bottom: lastBottom,
          paragraphStart: chunkStartLine == 0,
        ),
      );
      used += gap + (lastBottom - chunkStartY);
    }

    if (slices.isNotEmpty) pages.add(NovelPageData(slices));
    return pages;
  }

  /// 按比例定位章节内页码（续读时用）
  static int pageForRatio(int pageCount, double ratio) {
    if (pageCount <= 0) return 0;
    final p = (ratio.clamp(0.0, 1.0) * pageCount).floor();
    return p.clamp(0, pageCount - 1);
  }
}

/// 一处命中：[paragraph] 段里的 [start, end) 字符区间（按原文算，不含缩进补齐）。
class NovelHit {
  const NovelHit({
    required this.paragraph,
    required this.start,
    required this.end,
    required this.preview,
  });

  final int paragraph;
  final int start;
  final int end;

  /// 结果列表里显示的一小段上下文
  final String preview;

  int get length => end - start;
}

/// 搜索结果：命中 + 它落在第几页（拿不到页就是 null，比如跨页起始异常）。
class NovelSearchResult {
  const NovelSearchResult({required this.hit, this.page});

  final NovelHit hit;
  final int? page;
}

/// 在本章已排好的段落里找关键词。大小写不敏感，命中区间按原文偏移记录。
List<NovelHit> searchLayout(NovelChapterLayout layout, String query) {
  final q = query.trim();
  if (q.isEmpty) return const <NovelHit>[];
  final needle = q.toLowerCase();
  final hits = <NovelHit>[];
  for (var i = 0; i < layout.paragraphs.length; i++) {
    final para = layout.paragraphs[i];
    if (isImageParagraph(para)) continue;
    final hay = para.toLowerCase();
    var from = 0;
    while (from <= hay.length - needle.length) {
      final at = hay.indexOf(needle, from);
      if (at < 0) break;
      final end = at + needle.length;
      final begin = math.max(0, at - 14);
      final tail = math.min(para.length, end + 14);
      final before = begin > 0 ? '…' : '';
      final after = tail < para.length ? '…' : '';
      hits.add(
        NovelHit(
          paragraph: i,
          start: at,
          end: end,
          preview: '$before${para.substring(begin, tail)}$after',
        ),
      );
      from = end;
      if (hits.length >= 500) return hits;
    }
  }
  return hits;
}

/// 命中在段内的矩形（段坐标系），拿不到（比如被折叠）就给 null。
Rect? hitRectInParagraph(NovelChapterLayout layout, NovelHit hit) {
  if (isImageParagraph(layout.paragraphs[hit.paragraph])) return null;
  final painter = layout.painters[hit.paragraph];
  final shift = layout.indentShift;
  final plain = painter.plainText;
  if (hit.end + shift > plain.length) return null;
  final boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: hit.start + shift, extentOffset: hit.end + shift),
    boxHeightStyle: ui.BoxHeightStyle.tight,
  );
  if (boxes.isEmpty) return null;
  var rect = Rect.fromLTRB(
    boxes.first.left,
    boxes.first.top,
    boxes.first.right,
    boxes.first.bottom,
  );
  for (var i = 1; i < boxes.length; i++) {
    rect = rect.expandToInclude(
      Rect.fromLTRB(
        boxes[i].left,
        boxes[i].top,
        boxes[i].right,
        boxes[i].bottom,
      ),
    );
  }
  return rect;
}

/// 命中落在第几页：用来「搜完直接跳过去」。
int? pageOfHit(NovelChapterLayout layout, NovelHit hit) {
  final rect = hitRectInParagraph(layout, hit);
  if (rect == null) return null;
  final centerY = (rect.top + rect.bottom) / 2;
  for (var p = 0; p < layout.pages.length; p++) {
    final page = layout.pages[p];
    for (final slice in page.slices) {
      if (slice.paragraph != hit.paragraph) continue;
      if (centerY >= slice.top - 0.5 && centerY < slice.bottom + 0.5) return p;
    }
  }
  return null;
}

/// 把一页画出来。片段用「整段排版 + 平移 + 裁切」绘制，断行与分页时完全一致。
class NovelPagePainter extends CustomPainter {
  NovelPagePainter({
    required this.layout,
    required this.page,
    required this.paraGap,
    this.hits = const <NovelHit>[],
    this.activeHit,
    this.highlight,
    this.activeHighlight,
  });

  final NovelChapterLayout layout;
  final NovelPageData page;
  final double paraGap;

  /// 本页上的命中（已经按页筛过）
  final List<NovelHit> hits;

  /// 当前选中的那一条，画得更实一点
  final NovelHit? activeHit;

  final Color? highlight;
  final Color? activeHighlight;

  @override
  void paint(Canvas canvas, Size size) {
    final offsets = layout.pageOffsets(page);
    for (var k = 0; k < page.slices.length; k++) {
      final slice = page.slices[k];
      if (slice.height <= 0) continue;
      final y = offsets[k];

      // 图片块：按片段高度等比画，横向居中。drawW 由 slice 高度反推
      // （排版时已经按宽度 / 页高约束过，反推出来的就是当时的宽度）
      final para = layout.paragraphs[slice.paragraph];
      if (isImageParagraph(para)) {
        final img = layout.images[imageUrlOf(para)];
        if (img != null) {
          final iw = img.width.toDouble();
          final ih = img.height.toDouble();
          if (iw > 0 && ih > 0) {
            final drawW = math.min(slice.height * iw / ih, size.width);
            final left = (size.width - drawW) / 2;
            canvas.drawImageRect(
              img,
              Rect.fromLTWH(0, 0, iw, ih),
              Rect.fromLTWH(left, y, drawW, slice.height),
              Paint()..filterQuality = FilterQuality.medium,
            );
          }
        }
        continue;
      }

      final painter = layout.painters[slice.paragraph];
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, y, size.width, slice.height + 0.5));
      canvas.translate(0, y - slice.top);

      // 高亮先画，文字压在上面
      if (hits.isNotEmpty) {
        for (final hit in hits) {
          if (hit.paragraph != slice.paragraph) continue;
          final rect = hitRectInParagraph(layout, hit);
          if (rect == null) continue;
          final isActive = identical(hit, activeHit);
          final color = isActive ? (activeHighlight ?? highlight) : highlight;
          if (color == null) continue;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              rect.inflate(1.5),
              const Radius.circular(4),
            ),
            Paint()..color = color,
          );
        }
      }

      painter.paint(canvas, Offset.zero);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant NovelPagePainter old) =>
      old.layout != layout ||
      old.page != page ||
      old.paraGap != paraGap ||
      old.hits != hits ||
      old.activeHit != activeHit;
}

/// 章节内所有可朗读文本（TTS 用，去掉缩进空格与图片段）
String pagesText(List<String> paragraphs, NovelPageData page) {
  if (page.slices.isEmpty) return '';
  final buf = StringBuffer();
  final seen = <int>{};
  for (final s in page.slices) {
    if (!seen.add(s.paragraph)) continue;
    final para = paragraphs[s.paragraph];
    if (isImageParagraph(para)) continue;
    buf.write(para);
  }
  return buf.toString();
}

/// 给状态栏用的章节名：`第六章 · 雨夜`
String chapterLabel(PageEntry entry, int index) {
  final t = entry.label.trim();
  if (t.isEmpty) return '第 ${index + 1} 章';
  return t;
}
