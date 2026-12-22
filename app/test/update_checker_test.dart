import 'package:flutter_test/flutter_test.dart';

import 'package:nowen_reader_plus/core/update_checker.dart';

void main() {
  group('UpdateChecker.compareVersions', () {
    test('语义版本逐段比较（数值而非字符串）', () {
      expect(UpdateChecker.compareVersions('v1.0.16', '1.0.15'), greaterThan(0));
      expect(UpdateChecker.compareVersions('1.0.9', '1.0.10'), lessThan(0));
      expect(UpdateChecker.compareVersions('2.0.0', '1.99.99'), greaterThan(0));
      expect(UpdateChecker.compareVersions('v1.0.15', '1.0.15'), 0);
    });

    test('段数不同时缺的段按 0 补齐', () {
      expect(UpdateChecker.compareVersions('1.0.15.1', '1.0.15'), greaterThan(0));
      expect(UpdateChecker.compareVersions('1.0', '1.0.0'), 0);
      expect(UpdateChecker.compareVersions('v1', '1.0.0'), 0);
    });

    test('忽略 -beta / +build 等后缀', () {
      expect(
        UpdateChecker.compareVersions('v2.0.0-beta.1', '1.9.9'),
        greaterThan(0),
      );
      expect(UpdateChecker.compareVersions('1.0.15+16', '1.0.15'), 0);
    });

    test('空白与前缀 v/V 都能容忍', () {
      expect(UpdateChecker.compareVersions('  V1.0.16 ', '1.0.15'), greaterThan(0));
      expect(UpdateChecker.compareVersions('', '1.0.0'), lessThan(0));
    });

    test('仓库 Release tag 的 app- 前缀也能识别版本号', () {
      expect(
        UpdateChecker.compareVersions('app-1.0.16-30', '1.0.15'),
        greaterThan(0),
      );
      expect(
        UpdateChecker.compareVersions('app-1.0.0-6', '1.0.15'),
        lessThan(0),
      );
    });
  });
}
