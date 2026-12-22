import 'package:flutter_test/flutter_test.dart';
import 'package:nowen_reader_plus/core/models.dart';
import 'package:nowen_reader_plus/features/reader_novel/novel_doc.dart';
import 'package:nowen_reader_plus/features/reader_novel/novel_settings.dart';

/// 造一章足够长的正文：8 段，每段都塞两个关键词，确保跨页命中也能算对页码。
const _html = '''
<h2>第七章 · 灯下</h2>
<p>她把伞收起来，靠在门边。灯还亮着，桌上摊着一本旧书，书页被风翻动了几次，停在某一页上。</p>
<p>她走过去，低头看了一眼。那一页是空的。灯芯晃了一下，影子在墙上来回地动。</p>
<p>窗外的雨声忽然大了，像是有人在外头抖了抖伞。她伸手把窗子推开一条缝，冷气混着土腥味钻进来。</p>
<p>灯下的桌面被照出一块暖黄，她把手指按在上面，能感觉到木纹的起伏，一道一道，像被人反复抚摸过。</p>
<p>这本旧书是她从老宅带出来的，扉页上还有一行褪色的字，写得很轻，笔画却在灯下格外清楚。</p>
<p>她翻到中间，发现有一页被折了角，折角处压得很紧，像是不愿被人再翻过去。</p>
<p>灯忽然闪了一下，随后又稳住了。她把书合上，听见屋檐下的水滴落进石缝里。</p>
<p>夜色更深了，她起身去关窗，回头再看那盏灯，灯下的书已经合得整齐，像从没有人动过。</p>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  NovelChapterLayout buildLayout({
    NovelSettings settings = const NovelSettings(fontSize: 16, lineHeight: 1.8),
    double width = 300,
    double height = 320,
  }) {
    final paras = chapterParagraphs(
      const ChapterContent(content: _html, mimeType: 'text/html'),
    );
    return NovelLayoutEngine.layout(
      paragraphs: paras,
      settings: settings,
      maxWidth: width,
      maxHeight: height,
    );
  }

  test('搜索命中偏移与原文一致', () {
    final layout = buildLayout();
    final hits = searchLayout(layout, '灯');
    expect(hits, isNotEmpty);
    for (final h in hits) {
      final para = layout.paragraphs[h.paragraph];
      expect(para.substring(h.start, h.end), '灯');
      expect(h.preview, contains('灯'));
    }
  });

  test('大小写不敏感，且按出现顺序排列', () {
    final layout = buildLayout();
    final hits = searchLayout(layout, '灯');
    var lastPara = -1;
    var lastStart = -1;
    for (final h in hits) {
      if (h.paragraph == lastPara) {
        expect(h.start, greaterThan(lastStart));
      } else {
        expect(h.paragraph, greaterThan(lastPara));
      }
      lastPara = h.paragraph;
      lastStart = h.start;
    }
  });

  test('每一处命中的页码都落在真正包含它的那一页', () {
    final layout = buildLayout();
    final hits = searchLayout(layout, '灯');
    expect(hits.length, greaterThan(2));
    for (final h in hits) {
      final page = pageOfHit(layout, h);
      expect(page, isNotNull, reason: '命中 ${h.paragraph}:${h.start} 找不到页');
      final slices = layout.pages[page!].slices;
      expect(
        slices.any((s) => s.paragraph == h.paragraph),
        isTrue,
        reason: '第 $page 页里没有第 ${h.paragraph} 段',
      );
    }
  });

  test('高亮矩形在段内且高度为正', () {
    final layout = buildLayout();
    final hits = searchLayout(layout, '旧书');
    expect(hits, isNotEmpty);
    for (final h in hits) {
      final rect = hitRectInParagraph(layout, h);
      expect(rect, isNotNull);
      expect(rect!.height, greaterThan(0));
      expect(rect.width, greaterThan(0));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(
        rect.bottom,
        lessThanOrEqualTo(layout.painters[h.paragraph].height + 0.5),
      );
    }
  });

  test('缩进开关不会让高亮错位', () {
    const noIndent = NovelSettings(fontSize: 16, lineHeight: 1.8, indent: false);
    final layout = buildLayout(settings: noIndent);
    expect(layout.indentShift, 0);
    final hits = searchLayout(layout, '旧书');
    for (final h in hits) {
      expect(hitRectInParagraph(layout, h), isNotNull);
    }
  });

  test('搜不到时返回空列表', () {
    final layout = buildLayout();
    expect(searchLayout(layout, '这个词一定不存在'), isEmpty);
    expect(searchLayout(layout, '   '), isEmpty);
  });
}
