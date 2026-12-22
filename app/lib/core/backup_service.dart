import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_version.dart';

class BackupException implements Exception {
  const BackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 设置备份与恢复。
///
/// 备份范围是白名单前缀的本地偏好：界面开关（ui.*）、漫画/小说阅读设置、
/// 搜索词与筛选条件、服务器地址配置。不包含登录 Cookie / 密码 / 缓存文件，
/// 所以换机导入后还需要重新登录一次。
class BackupService {
  BackupService._();

  static const String appTag = 'nowen-reader-plus-backup';
  static const List<String> _prefixes = <String>[
    'ui.',
    'comic.reader.',
    'novel.reader.',
    'search.',
    'server.',
  ];
  static const List<String> _excludedPrefixes = <String>[
    'server.last_good_slot',
  ];

  static bool _allowed(String key) =>
      _prefixes.any(key.startsWith) &&
      !_excludedPrefixes.any(key.startsWith);

  /// 导出 JSON 文本（含 `app / version / exportedAt / prefs`）
  static Future<String> exportJson() async {
    final sp = await SharedPreferences.getInstance();
    final prefs = <String, dynamic>{};
    final keys = sp.getKeys().toList()..sort();
    for (final key in keys) {
      if (!_allowed(key)) continue;
      final value = sp.get(key);
      if (value is bool || value is int || value is double || value is String) {
        prefs[key] = value;
      } else if (value is List) {
        prefs[key] = value.whereType<String>().toList(growable: false);
      }
    }
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'app': appTag,
      'version': AppVersion.version,
      'exportedAt': DateTime.now().toIso8601String(),
      'prefs': prefs,
    });
  }

  /// 导出条目数量（用于提示「已复制 N 项」）
  static Future<int> exportCount() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getKeys().where(_allowed).length;
  }

  /// 导入并覆盖同名项，返回写入的条目数。
  /// JSON 格式不对 / 没有可识别键时抛 [BackupException]。
  static Future<int> importJson(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) throw const BackupException('备份内容为空');
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw const BackupException('不是有效的 JSON 文本，请检查是否复制完整');
    }
    if (decoded is! Map) {
      throw const BackupException('备份格式不对：根节点应为对象');
    }
    final prefs = decoded['prefs'];
    if (prefs is! Map) {
      throw const BackupException('备份格式不对：缺少 prefs 字段');
    }
    final sp = await SharedPreferences.getInstance();
    var count = 0;
    for (final entry in prefs.entries) {
      final key = '${entry.key}';
      if (!_allowed(key)) continue;
      final value = entry.value;
      if (value is bool) {
        await sp.setBool(key, value);
        count++;
      } else if (value is int) {
        await sp.setInt(key, value);
        count++;
      } else if (value is double) {
        await sp.setDouble(key, value);
        count++;
      } else if (value is String) {
        await sp.setString(key, value);
        count++;
      } else if (value is List) {
        await sp.setStringList(key, value.whereType<String>().toList());
        count++;
      }
    }
    if (count == 0) throw const BackupException('备份里没有可恢复的设置项');
    return count;
  }
}
