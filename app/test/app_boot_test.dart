import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nowen_reader_pro/app.dart';
import 'package:nowen_reader_pro/core/app_config.dart';

void main() {
  testWidgets('首次启动应停在连接页，且不抛任何异常', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final config = await AppConfig.load();

    await tester.pumpWidget(NowenReaderApp(config: config));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull,
        reason: '启动期有未捕获异常，真机就会闪退');
    expect(find.text('连接'), findsOneWidget);
  });

  test('地址规整', () {
    expect(normalizeBaseUrl('192.168.1.10:6681'), 'http://192.168.1.10:6681');
    expect(normalizeBaseUrl('http://nas.local/'), 'http://nas.local');
    expect(normalizeBaseUrl('https://x.com/nowen/'), 'https://x.com/nowen');
    expect(normalizeBaseUrl('  '), isNull);
  });
}
