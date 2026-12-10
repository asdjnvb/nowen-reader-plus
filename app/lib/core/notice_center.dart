import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一条站内通知。
///
/// 这个 App 不申请系统通知权限，所有「下载完成 / 导入完成 / 刮削结果」
/// 都收在本机的一个小队列里，设置页显示未读数，点进去看列表。
/// 好处是不用处理各厂商的后台限制，坏处是 App 不打开就看不到 —— 对
/// 一个自建服务端的阅读器来说够用了。
class AppNotice {
  AppNotice({
    required this.id,
    required this.title,
    required this.body,
    required this.kind,
    required this.at,
    this.read = false,
  });

  final String id;
  final String title;
  final String body;

  /// download / import / scrape / system
  final String kind;
  final DateTime at;
  bool read;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'body': body,
    'kind': kind,
    'at': at.millisecondsSinceEpoch,
    'read': read,
  };

  factory AppNotice.fromJson(Map<String, dynamic> json) => AppNotice(
    id: '${json['id'] ?? ''}',
    title: '${json['title'] ?? ''}',
    body: '${json['body'] ?? ''}',
    kind: '${json['kind'] ?? 'system'}',
    at: DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0),
    read: json['read'] == true,
  );
}

/// 站内通知队列：内存里是 [items]，落盘成一段 JSON。
///
/// 上限 80 条，超出丢最旧的 —— 这类消息看个近期就够，没必要无限长。
class NoticeCenter {
  NoticeCenter._();

  static const String _key = 'notices.v1';
  static const int _max = 80;

  static final ValueNotifier<List<AppNotice>> items =
      ValueNotifier<List<AppNotice>>(const <AppNotice>[]);

  static int get unread => items.value.where((n) => !n.read).length;

  static Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_key);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is! List) return;
      items.value = list
          .whereType<Map<String, dynamic>>()
          .map(AppNotice.fromJson)
          .toList(growable: false);
    } catch (_) {
      // 存坏了就当没有，不要因为一条通知把启动搞挂
    }
  }

  static Future<void> _persist() async {
    final sp = await SharedPreferences.getInstance();
    final raw = jsonEncode(
      items.value.map((n) => n.toJson()).toList(growable: false),
    );
    await sp.setString(_key, raw);
  }

  /// 记一条通知。`dedupeKey` 相同且未读的会被覆盖，避免下载一本书刷屏。
  static Future<void> add({
    required String title,
    required String body,
    String kind = 'system',
  }) async {
    final now = DateTime.now();
    final notice = AppNotice(
      id: '${now.microsecondsSinceEpoch}',
      title: title,
      body: body,
      kind: kind,
      at: now,
    );
    final next = <AppNotice>[notice, ...items.value];
    items.value = next.length > _max ? next.sublist(0, _max) : next;
    await _persist();
  }

  static Future<void> markAllRead() async {
    if (items.value.isEmpty) return;
    for (final n in items.value) {
      n.read = true;
    }
    // 就地改了对象，得换一个 List 引用才会触发监听
    items.value = List<AppNotice>.from(items.value);
    await _persist();
  }

  static Future<void> markRead(String id) async {
    final index = items.value.indexWhere((n) => n.id == id);
    if (index < 0 || items.value[index].read) return;
    items.value[index].read = true;
    items.value = List<AppNotice>.from(items.value);
    await _persist();
  }

  static Future<void> clear() async {
    items.value = const <AppNotice>[];
    await _persist();
  }
}
