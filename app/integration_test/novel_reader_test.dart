import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nowen_reader_plus/core/app_config.dart';
import 'package:nowen_reader_plus/core/session.dart';
import 'package:nowen_reader_plus/core/session_scope.dart';
import 'package:nowen_reader_plus/features/reader_novel/novel_reader_page.dart';

/// 真机/模拟器上的端到端验证。
///
/// 关键点：**完全不经过 adb 注入**，点击由 tester 直接在应用内部派发，
/// 所以不受小米那套输入注入限制。跑法：
///   `flutter test integration_test -d <deviceId>`
///
/// 依赖设备上已经登录过（cookie 落在应用私有目录），并且能连到服务器。
const String _bookId = '1c5bfe229ebb';
const int _startChapter = 62;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('小说阅读器：正文、菜单、全书搜索', (tester) async {
    final config = await AppConfig.load();
    expect(config.baseUrl, isNotNull, reason: '设备上还没配置过服务器地址');

    final session = SessionController(config);
    await session.bootstrap();
    for (var i = 0; i < 40 && session.status != SessionStatus.ready; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    expect(session.status, SessionStatus.ready, reason: '会话没就绪，先手动登录一次');

    await tester.pumpWidget(
      SessionScope(
        controller: session,
        child: MaterialApp(
          home: NovelReaderPage(
            comicId: _bookId,
            title: '第三重人格',
            startChapter: _startChapter,
          ),
        ),
      ),
    );

    // 等章节正文 + 排版
    await _settle(tester, seconds: 40);
    expect(find.byType(NovelReaderPage), findsOneWidget);

    // 页脚右下角：页码 + 百分比，且不再拼「共 N 章」
    expect(find.textContaining(RegExp(r'^\d+/\d+$')), findsWidgets);
    expect(find.textContaining(RegExp(r'^\d+%$')), findsWidgets);
    expect(find.textContaining(RegExp(r'\d+ 章$')), findsNothing);

    // 点屏幕中央呼出菜单
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.tapAt(Offset(size.width / 2, size.height / 2));
    await _settle(tester, seconds: 2);
    expect(find.text('上一章'), findsOneWidget);
    expect(find.text('下一章'), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('搜索全书'), findsNothing);

    // 进搜索页
    await tester.tap(find.byIcon(Icons.search_rounded));
    await _settle(tester, seconds: 3);
    expect(find.text('搜索全书'), findsOneWidget);

    // 输入 ASCII 关键词（adb 注入打不出中文，但 tester 可以随便输）
    await tester.enterText(find.byType(TextField), 'SIM');
    await _settle(tester, seconds: 60);

    // 全书搜索是服务端扫完整本，结果按章节标题 + 「N 处」聚合
    expect(find.text('搜索全书'), findsOneWidget);
    expect(find.textContaining('处'), findsWidgets);

    // 返回阅读器，状态不丢
    await tester.tap(find.byKey(const Key('novel-search-back')));
    await _settle(tester, seconds: 3);
    expect(find.byType(NovelReaderPage), findsOneWidget);
  });
}

/// 真实等待 + 持续 pump：integration_test 里网络/解析都是真实时间，
/// 单纯 pumpAndSettle 会在没有帧调度时提前返回。
Future<void> _settle(WidgetTester tester, {int seconds = 5}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 120));
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }
}
