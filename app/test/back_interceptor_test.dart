import 'package:flutter_test/flutter_test.dart';

import 'package:nowen_reader_plus/core/back_exit.dart';

void main() {
  tearDown(() {
    for (final k in const <String>['home', 'search', 'later', 'global']) {
      BackInterceptor.unregister(k);
    }
    BackInterceptor.setActiveScope(null);
  });

  test('只询问当前激活作用域的处理器，后台页签不会吞返回键', () {
    var backgroundCalls = 0;
    var activeCalls = 0;
    BackInterceptor.register(
      'home',
      () {
        backgroundCalls++;
        return true; // 后台首页「还有临时状态」会消费返回
      },
      scope: 0,
    );
    BackInterceptor.register(
      'search',
      () {
        activeCalls++;
        return false; // 当前搜索页没有临时状态
      },
      scope: 1,
    );

    BackInterceptor.setActiveScope(1);
    expect(BackInterceptor.consume(), isFalse);
    expect(backgroundCalls, 0);
    expect(activeCalls, 1);
  });

  test('当前作用域的处理器消费返回时返回 true，且不再问后面的', () {
    var laterCalls = 0;
    BackInterceptor.register('search', () => true, scope: 1);
    BackInterceptor.register('later', () {
      laterCalls++;
      return true;
    }, scope: 1);

    BackInterceptor.setActiveScope(1);
    expect(BackInterceptor.consume(), isTrue);
    expect(laterCalls, 0);
  });

  test('未绑作用域的处理器全局生效（无论在哪个页签）', () {
    var calls = 0;
    BackInterceptor.register('global', () {
      calls++;
      return true;
    });

    BackInterceptor.setActiveScope(2);
    expect(BackInterceptor.consume(), isTrue);
    expect(calls, 1);

    BackInterceptor.setActiveScope(null);
    expect(BackInterceptor.consume(), isTrue);
    expect(calls, 2);
  });

  test('注销后不再被询问', () {
    var calls = 0;
    BackInterceptor.register(
      'search',
      () {
        calls++;
        return true;
      },
      scope: 1,
    );
    BackInterceptor.setActiveScope(1);
    expect(BackInterceptor.consume(), isTrue);
    expect(calls, 1);

    BackInterceptor.unregister('search');
    expect(BackInterceptor.consume(), isFalse);
    expect(calls, 1);
  });

  test('没有激活作用域时，带作用域的处理器全部跳过', () {
    BackInterceptor.register('home', () => true, scope: 0);
    BackInterceptor.setActiveScope(null);
    expect(BackInterceptor.consume(), isFalse);
  });
}
