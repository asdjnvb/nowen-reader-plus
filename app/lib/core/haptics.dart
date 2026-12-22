import 'package:flutter/services.dart';

import 'ui_prefs.dart';

/// 触觉反馈统一入口。
///
/// 设置在 [UiPrefs.haptics] 里，默认开启；用户在设置里关掉后所有调用直接跳过。
/// Android 上走系统自带震动反馈，不需要额外权限。
class Haptics {
  Haptics._();

  /// 轻触：翻页、切页签、下钻目录、胶囊点击
  static void tap() {
    if (!UiPrefs.haptics.value) return;
    HapticFeedback.selectionClick();
  }

  /// 确认：收藏、保存成功、进入多选
  static void medium() {
    if (!UiPrefs.haptics.value) return;
    HapticFeedback.lightImpact();
  }
}
