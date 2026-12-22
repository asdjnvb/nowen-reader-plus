import 'package:flutter_test/flutter_test.dart';
import 'package:nowen_reader_plus/core/models.dart';
import 'package:nowen_reader_plus/features/reader_novel/novel_doc.dart';
import 'package:nowen_reader_plus/features/reader_novel/novel_settings.dart';

const _sample = '''
  <html><head><style>p{color:red}</style></head><body>
  <h2>第六章 · 雨夜</h2>
  <p>雨水顺着屋檐落下来，她把伞收起来，靠在门边。屋里的灯还亮着，桌上摊着一本旧书，书页被风翻动了几次，停在某一页上。</p>
  <p>她走过去，低头看了一眼。</p>
  <p>那一页是空的。</p>
  <p>窗外的雨声忽然大了一阵，像是有人在外头抖了抖伞。她伸手把窗子推开一条缝，冷气混着土腥味钻进来，灯芯晃了一下，影子在墙上长长短短地动。</p>
  <p>她想起白天在旧书店里看到的那个男人，穿着一件洗得发白的蓝布外套，站在最里面的书架前，很久都没有动。</p>
  <p>那时候她还不知道，那个人已经等了她三年。&amp; 之后是 &ldquo;很长很长的沉默&rdquo;。</p>
  <p>雨小了一些，屋檐下的水连成一条细线，落在石阶上，溅起很轻的声音。</p>
  </body></html>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HTML 清洗', () {
    test('丢掉 head/style，保留段落结构，解实体', () {
      final paras = chapterParagraphs(const ChapterContent(
        content: _sample,
        mimeType: 'text/html; charset=utf-8',
      ));

      expect(paras.length, 8); // 标题 + 7 段
      expect(paras.first, '第六章 · 雨夜');
      expect(paras.any((p) => p.contains('color:red')), isFalse);
      expect(paras.any((p) => p.contains('<')), isFalse);
      expect(paras.any((p) => p.contains('&amp;')), isFalse);
      expect(paras.any((p) => p.contains('&ldquo;')), isFalse);
      expect(paras[6], contains('三年。& 之后是 “很长很长的沉默”。'));
    });

    test('纯文本按行成段，去掉全角缩进', () {
      final paras = chapterParagraphs(const ChapterContent(
        content: '　　第一段\n\n　　第二段\n第三段',
      ));
      expect(paras, <String>['第一段', '第二段', '第三段']);
    });

    test('段落内的 br 不会把一行切成两段', () {
      final paras = chapterParagraphs(const ChapterContent(
        content: '<p>上句<br/>下句</p>',
        mimeType: 'text/html',
      ));
      expect(paras, <String>['上句', '下句']);
    });
  });

  group('分页', () {
    final paragraphs = chapterParagraphs(const ChapterContent(
      content: _sample,
      mimeType: 'text/html',
    ));

    test('不丢字、不重叠、页高不超限', () {
      const settings = NovelSettings(fontSize: 17, lineHeight: 1.95);
      const width = 300.0;
      const height = 420.0;

      final layout = NovelLayoutEngine.layout(
        paragraphs: paragraphs,
        settings: settings,
        maxWidth: width,
        maxHeight: height,
      );

      expect(layout.pages, isNotEmpty);
      expect(layout.pageCount, greaterThan(1));

      // 每页占用高度不能超过给定高度（末页除外，末页本来就填不满）
      for (var i = 0; i < layout.pages.length; i++) {
        final page = layout.pages[i];
        expect(page.slices, isNotEmpty, reason: '第 $i 页空白');
        var used = 0.0;
        for (var k = 0; k < page.slices.length; k++) {
          final s = page.slices[k];
          if (k > 0 && s.paragraphStart) used += settings.paraGap;
          used += s.height;
          expect(s.height, greaterThan(0));
        }
        expect(used, lessThanOrEqualTo(height + 0.6), reason: '第 $i 页超高：$used');
      }

      // 每段被切成的片段必须首尾相接，覆盖所有行，且不重复
      for (var p = 0; p < paragraphs.length; p++) {
        final metrics = layout.painters[p].computeLineMetrics();
        final chunks = <NovelPageSlice>[];
        for (final page in layout.pages) {
          for (final s in page.slices) {
            if (s.paragraph == p) chunks.add(s);
          }
        }
        expect(chunks, isNotEmpty, reason: '第 $p 段没有被渲染');

        final firstTop = metrics.first.baseline - metrics.first.ascent;
        expect(chunks.first.top, closeTo(firstTop, 0.01));

        final lastBottom = metrics.last.baseline - metrics.last.ascent + metrics.last.height;
        expect(chunks.last.bottom, closeTo(lastBottom, 0.01));

        for (var i = 1; i < chunks.length; i++) {
          expect(chunks[i].top, closeTo(chunks[i - 1].bottom, 0.01),
              reason: '第 $p 段第 $i 个片段与前一段不连续');
        }
      }
    });

    test('页码比例与反查一致', () {
      const settings = NovelSettings();
      final layout = NovelLayoutEngine.layout(
        paragraphs: paragraphs,
        settings: settings,
        maxWidth: 320,
        maxHeight: 520,
      );
      final ratio = layout.ratioOf(0);
      expect(ratio, greaterThan(0));
      expect(NovelLayoutEngine.pageForRatio(layout.pageCount, ratio),
          inInclusiveRange(0, layout.pageCount - 1));
    });

    test('字号变大页数只会变多', () {
      const width = 320.0;
      const height = 520.0;
      final small = NovelLayoutEngine.layout(
        paragraphs: paragraphs,
        settings: const NovelSettings(fontSize: 14),
        maxWidth: width,
        maxHeight: height,
      );
      final big = NovelLayoutEngine.layout(
        paragraphs: paragraphs,
        settings: const NovelSettings(fontSize: 24),
        maxWidth: width,
        maxHeight: height,
      );
      expect(big.pageCount, greaterThanOrEqualTo(small.pageCount));
    });
  });

  test('主题表 12 套、分组齐全', () {
    expect(NovelTheme.all.length, 12);
    expect(NovelTheme.all.where((t) => t.group == '日间').length, 4);
    expect(NovelTheme.all.where((t) => t.group == '护眼').length, 5);
    expect(NovelTheme.all.where((t) => t.isNight).length, 3);
  });
}
