import 'package:flutter/services.dart';

/// 原生能力桥：打开外部链接、发系统通知。
///
/// 不引入额外插件，直接走 [MethodChannel] 调用 MainActivity 里的实现；
/// 失败时静默忽略，不影响主流程。
class SystemBridge {
  SystemBridge._();

  static const MethodChannel _ch = MethodChannel('nowen/system');

  /// 用系统浏览器打开链接
  static Future<void> openUrl(String url) async {
    try {
      await _ch.invokeMethod<void>('openUrl', <String, dynamic>{'url': url});
    } catch (_) {
      // 原生侧不可用（如桌面调试）时忽略
    }
  }

  /// 发系统通知（Android 13+ 首次会请求通知权限）
  static Future<void> notify({
    required String title,
    required String body,
  }) async {
    try {
      await _ch.invokeMethod<void>('notify', <String, dynamic>{
        'title': title,
        'body': body,
      });
    } catch (_) {
      // 忽略
    }
  }
}
