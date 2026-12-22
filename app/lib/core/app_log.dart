import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 轻量本地日志：把未捕获异常和关键错误写进应用私有目录，
/// 真机出问题时不连电脑也能在「设置 → 诊断日志」里看到并复制出来。
///
/// 只在内存里留最近 [maxReadLines] 行，落盘文件超过 [_maxBytes] 时自动截半，
/// 避免越写越大。
class AppLog {
  AppLog._();

  static const int _maxBytes = 256 * 1024;
  static const int maxReadLines = 400;

  static File? _file;
  static final List<String> _tail = <String>[];
  static bool _ready = false;

  static bool get isReady => _ready;
  static String get filePath => _file?.path ?? '';

  /// 启动时调用一次。失败不影响 App 运行（只退化成 debugPrint）。
  static Future<void> init() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final logs = Directory('${dir.path}/logs');
      if (!logs.existsSync()) await logs.create(recursive: true);
      _file = File('${logs.path}/app.log');
      if (!_file!.existsSync()) {
        await _file!.create(recursive: true);
      } else if (await _file!.length() > _maxBytes) {
        await _trim();
      }
      _ready = true;
      write('AppLog', '==== 启动 ${DateTime.now().toIso8601String()} ====');
    } catch (e) {
      debugPrint('[NowenError] AppLog init failed: $e');
    }
  }

  static Future<void> _trim() async {
    final f = _file;
    if (f == null) return;
    try {
      final lines = await f.readAsLines();
      final half = lines.sublist(lines.length ~/ 2);
      await f.writeAsString('${half.join('\n')}\n', flush: true);
    } catch (_) {
      // 截断失败不继续抛，后续写入仍然可用
    }
  }

  /// 写一条日志，格式：`[时间] [标签] 内容`。同步写内存，异步落盘不阻塞页面。
  static void write(String tag, String message, [StackTrace? stack]) {
    final now = DateTime.now();
    final ts =
        '${now.year}-${_pad2(now.month)}-${_pad2(now.day)} '
        '${_pad2(now.hour)}:${_pad2(now.minute)}:${_pad2(now.second)}';
    var line = '[$ts] [$tag] $message';
    if (stack != null) {
      final first = stack.toString().split('\n').take(6).join('\n    ');
      line = '$line\n    $first';
    }
    // 内存尾巴同步更新，即使落盘失败也能在页面上看到
    _tail.add(line);
    if (_tail.length > maxReadLines) {
      _tail.removeRange(0, _tail.length - maxReadLines);
    }
    debugPrint('[NowenError] $line');
    final f = _file;
    if (f == null) return;
    // 不 await，避免错误回调里再卡住主流程
    f.writeAsString('$line\n', mode: FileMode.append, flush: false)
        .catchError((Object _) => f);
  }

  static String _pad2(int n) => n.toString().padLeft(2, '0');

  /// 读取最近的日志文本（文件不可用时退回内存尾巴）
  static Future<String> read({int lines = maxReadLines}) async {
    final f = _file;
    if (f != null && await f.exists()) {
      try {
        final all = await f.readAsLines();
        final start = all.length > lines ? all.length - lines : 0;
        return all.sublist(start).join('\n');
      } catch (_) {
        // 读文件失败继续用内存
      }
    }
    final start = _tail.length > lines ? _tail.length - lines : 0;
    return _tail.sublist(start).join('\n');
  }

  /// 清空日志文件与内存
  static Future<void> clear() async {
    _tail.clear();
    final f = _file;
    if (f == null || !await f.exists()) return;
    try {
      await f.writeAsString('', flush: true);
    } catch (_) {
      // 清空失败忽略
    }
  }
}

/// 记录异常 + 堆栈，供 main / Zone 错误处理调用
void logError(String tag, Object error, [StackTrace? stack]) {
  AppLog.write(tag, '$error', stack);
}
