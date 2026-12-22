import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 全局 UI 开关：改一处、全站立即生效。
///
/// 为什么单独抽一层：封面那条阅读进度散落在书架网格卡、继续阅读小卡、
/// 单本详情头图、系列详情头图四处。如果每个页面各自 setState 传参，
/// 用户在设置里一关，已经渲染的页面不会跟着变；用 [ValueNotifier] +
/// 在 `CoverProgressBar` 内部统一监听，调用点一行都不用改。
class UiPrefs {
  UiPrefs._();

  static const String _kCoverProgress = 'ui.showCoverProgress';
  static const String _kOnlineEnabled = 'ui.onlineEnabled';
  static const String _kHaptics = 'ui.haptics';

  /// 封面上那条紫色阅读进度是否显示
  static final ValueNotifier<bool> coverProgress = ValueNotifier<bool>(true);

  /// 在线小说 / 书源总开关。关掉之后首页书架的「在线小说」芯片、
  /// 设置里的在线书源入口、发现页都收起来，当作纯本地阅读器用。
  static final ValueNotifier<bool> onlineEnabled = ValueNotifier<bool>(true);

  /// 触觉反馈（翻页、收藏、长按、保存等轻震动）
  static final ValueNotifier<bool> haptics = ValueNotifier<bool>(true);

  /// 启动时读一次。没存过就是默认开启（老用户升级后行为不变）
  static Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    coverProgress.value = sp.getBool(_kCoverProgress) ?? true;
    onlineEnabled.value = sp.getBool(_kOnlineEnabled) ?? true;
    haptics.value = sp.getBool(_kHaptics) ?? true;
  }

  static Future<void> setCoverProgress(bool value) async {
    // 先改内存值让界面立刻响应，再落盘；写盘失败也不该回退视觉状态
    coverProgress.value = value;
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kCoverProgress, value);
  }

  static Future<void> setOnlineEnabled(bool value) async {
    onlineEnabled.value = value;
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kOnlineEnabled, value);
  }

  static Future<void> setHaptics(bool value) async {
    haptics.value = value;
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kHaptics, value);
  }
}
