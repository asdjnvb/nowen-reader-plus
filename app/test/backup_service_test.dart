import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nowen_reader_plus/core/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ui.haptics': false,
      'ui.onlineEnabled': true,
      'comic.reader.orientation': 'landscape',
      'search.history': <String>['斗罗大陆', '诡秘之主'],
      'server.url': 'http://192.168.31.106:6681',
      'server.last_good_slot': 'slot-1',
      'auth.cookie': 'nowen_session=secret',
      'cache.recent': <String>['x'],
    });
  });

  test('导出只包含白名单前缀，且排除 last_good_slot / 登录态', () async {
    final text = await BackupService.exportJson();
    final data = jsonDecode(text) as Map<String, dynamic>;
    expect(data['app'], BackupService.appTag);
    final prefs = data['prefs'] as Map<String, dynamic>;
    expect(prefs.containsKey('ui.haptics'), isTrue);
    expect(prefs['ui.haptics'], false);
    expect(prefs['comic.reader.orientation'], 'landscape');
    expect(prefs['search.history'], <String>['斗罗大陆', '诡秘之主']);
    expect(prefs.containsKey('server.last_good_slot'), isFalse);
    expect(prefs.containsKey('auth.cookie'), isFalse);
    expect(prefs.containsKey('cache.recent'), isFalse);
  });

  test('导出再导入：恢复被改掉的偏好，不覆盖白名单外的键', () async {
    final backup = await BackupService.exportJson();

    // 模拟「误改设置后想恢复」
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ui.haptics': true,
      'comic.reader.orientation': 'portrait',
      'auth.cookie': 'nowen_session=keep',
    });

    final written = await BackupService.importJson(backup);
    expect(written, greaterThan(0));

    final sp = await SharedPreferences.getInstance();
    expect(sp.getBool('ui.haptics'), false);
    expect(sp.getString('comic.reader.orientation'), 'landscape');
    expect(sp.getStringList('search.history'), <String>['斗罗大陆', '诡秘之主']);
    // 备份里没有的键原样保留
    expect(sp.getString('auth.cookie'), 'nowen_session=keep');
  });

  test('非法内容抛 BackupException', () async {
    expect(
      () => BackupService.importJson(''),
      throwsA(isA<BackupException>()),
    );
    expect(
      () => BackupService.importJson('not json'),
      throwsA(isA<BackupException>()),
    );
    expect(
      () => BackupService.importJson('[1,2,3]'),
      throwsA(isA<BackupException>()),
    );
    expect(
      () => BackupService.importJson('{"prefs":{"auth.cookie":"x"}}'),
      throwsA(isA<BackupException>()),
    );
  });
}
