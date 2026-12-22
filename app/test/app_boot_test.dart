import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nowen_reader_plus/app.dart';
import 'package:nowen_reader_plus/core/app_config.dart';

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

  test('地址与端口拆合', () {
    expect(splitServerAddress(null), (host: '', port: '6681'));
    expect(
      splitServerAddress('http://192.168.1.10:6681'),
      (host: 'http://192.168.1.10', port: '6681'),
    );
    expect(
      splitServerAddress('https://x.com/nowen'),
      (host: 'https://x.com/nowen', port: ''),
    );
    expect(composeServerAddress('192.168.1.10', '6681'), 'http://192.168.1.10:6681');
    expect(composeServerAddress('https://x.com', ''), 'https://x.com');
    expect(composeServerAddress('192.168.1.10:99', '6681'), 'http://192.168.1.10:6681');
    expect(composeServerAddress('', '6681'), isNull);
    expect(composeServerAddress('192.168.1.10', 'abc'), isNull);
    expect(composeServerAddress('192.168.1.10', '70000'), isNull);
  });
}
