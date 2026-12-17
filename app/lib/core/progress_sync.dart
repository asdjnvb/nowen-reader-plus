import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';

/// 一条本地记录的阅读进度。
///
/// `synced == false` 表示离线期间（或提交失败）的进度，连上书库后会自动补传；
/// `synced == true` 也保留下来，给离线书架展示本地进度与继续阅读用。
class ReadingProgressEntry {
  const ReadingProgressEntry({
    required this.comicId,
    required this.title,
    required this.kind,
    required this.page,
    required this.totalPages,
    required this.ratio,
    required this.updatedAt,
    this.synced = false,
  });

  final String comicId;
  final String title;

  /// 'comic' 或 'novel'
  final String kind;

  /// 漫画 = 页号（0 基）；小说 = 章节下标（0 基）
  final int page;
  final int totalPages;

  /// 全书比例 0..1
  final double ratio;
  final String updatedAt;

  /// 是否已经提交到书库
  final bool synced;

  bool get isNovel => kind == 'novel';

  ReadingProgressEntry copyWith({bool? synced}) => ReadingProgressEntry(
    comicId: comicId,
    title: title,
    kind: kind,
    page: page,
    totalPages: totalPages,
    ratio: ratio,
    updatedAt: updatedAt,
    synced: synced ?? this.synced,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'comicId': comicId,
    'title': title,
    'kind': kind,
    'page': page,
    'totalPages': totalPages,
    'ratio': ratio,
    'updatedAt': updatedAt,
    'synced': synced,
  };

  factory ReadingProgressEntry.fromJson(Map<String, dynamic> j) {
    final rawRatio = j['ratio'];
    final ratio = rawRatio is num
        ? rawRatio.toDouble().clamp(0.0, 1.0)
        : (rawRatio is String ? double.tryParse(rawRatio) ?? 0 : 0.0);
    return ReadingProgressEntry(
      comicId: (j['comicId'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      kind: (j['kind'] ?? 'comic').toString() == 'novel' ? 'novel' : 'comic',
      page: j['page'] is num ? (j['page'] as num).toInt() : 0,
      totalPages: j['totalPages'] is num ? (j['totalPages'] as num).toInt() : 0,
      ratio: ratio,
      updatedAt: (j['updatedAt'] ?? '').toString(),
      synced: j['synced'] == true,
    );
  }
}

/// 离线阅读进度队列。
///
/// 每次翻页 / 换章都会先写本地；在线时立刻尝试提交到书库，离线时留在待同步队列，
/// 等 Connectivity 恢复、App 回到前台或重新连上书库时自动逐条补传。
class ProgressSync {
  ProgressSync._();
  static final ProgressSync instance = ProgressSync._();

  /// 全部本地进度（最新在前，按 comicId 唯一），UI 直接监听。
  final ValueNotifier<List<ReadingProgressEntry>> entries =
      ValueNotifier<List<ReadingProgressEntry>>(const <ReadingProgressEntry>[]);

  /// 是否正在向后端提交进度。
  final ValueNotifier<bool> syncing = ValueNotifier<bool>(false);

  /// 最近一次同步失败原因（成功清空），离线书架据此提示。
  final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);

  bool _loaded = false;
  Future<void>? _loading;
  bool _syncLock = false;
  Future<void> _writeChain = Future<void>.value();

  List<ReadingProgressEntry> get pending =>
      entries.value.where((e) => !e.synced).toList(growable: false);

  int get pendingCount => entries.value.where((e) => !e.synced).length;

  ReadingProgressEntry? latestOf(String comicId) {
    for (final e in entries.value) {
      if (e.comicId == comicId) return e;
    }
    return null;
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _loadInner();
  }

  Future<void> _loadInner() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        final list = raw is Map ? raw['entries'] : raw;
        final byId = <String, ReadingProgressEntry>{};
        if (list is List) {
          for (final item in list) {
            if (item is! Map) continue;
            final e = ReadingProgressEntry.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (e.comicId.isEmpty) continue;
            final old = byId[e.comicId];
            if (old == null || e.updatedAt.compareTo(old.updatedAt) >= 0) {
              // 同一本书本地只留最新一条；若旧记录还没同步要保留未同步标记
              byId[e.comicId] = old != null && !old.synced && e.synced
                  ? e.copyWith(synced: false)
                  : e;
            }
          }
        }
        final merged = byId.values.toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        entries.value = List<ReadingProgressEntry>.unmodifiable(merged);
      }
    } catch (_) {
      // 队列文件损坏就当空的，不影响正常阅读
    } finally {
      _loaded = true;
    }
  }

  /// 记录一次阅读进度；每次都先落盘，再返回（网络提交由 [syncAll] 负责）。
  Future<void> record({
    required String comicId,
    required String title,
    required String kind,
    required int page,
    required int totalPages,
    required double ratio,
  }) async {
    if (comicId.isEmpty) return;
    await load();
    final entry = ReadingProgressEntry(
      comicId: comicId,
      title: title,
      kind: kind,
      page: page < 0 ? 0 : page,
      totalPages: totalPages < 0 ? 0 : totalPages,
      ratio: ratio.isNaN ? 0.0 : ratio.clamp(0.0, 1.0),
      updatedAt: DateTime.now().toIso8601String(),
    );
    final next = <ReadingProgressEntry>[
      entry,
      ...entries.value.where((e) => e.comicId != comicId),
    ];
    // 防文件无限增长：未同步的全部保留，已同步的最多留 300 条
    final trimmed = <ReadingProgressEntry>[];
    var syncedKept = 0;
    for (final e in next) {
      if (!e.synced) {
        trimmed.add(e);
      } else if (syncedKept < 300) {
        trimmed.add(e);
        syncedKept++;
      }
    }
    entries.value = List<ReadingProgressEntry>.unmodifiable(trimmed);
    await _persist();
  }

  /// 把待同步进度逐条提交到书库；返回本轮成功条数。
  ///
  /// 同一时间只跑一轮，重复调用直接返回 0（下一轮由后续触发接手）。
  Future<int> syncAll(ApiClient api) async {
    await load();
    if (_syncLock) return 0;
    final batch = pending;
    if (batch.isEmpty) {
      lastError.value = null;
      return 0;
    }
    _syncLock = true;
    syncing.value = true;
    lastError.value = null;
    var synced = 0;
    String? error;
    var stop = false;
    try {
      for (final e in batch) {
        if (stop) break;
        try {
          await api.saveProgress(
            e.comicId,
            e.page,
            totalPages: e.totalPages > 0 ? e.totalPages : null,
            ratio: e.ratio,
          );
          // 请求期间可能又翻了页：只有更新时间还一致才标记为已同步
          var changed = false;
          final next = entries.value
              .map((cur) {
                if (cur.comicId == e.comicId && cur.updatedAt == e.updatedAt) {
                  changed = true;
                  return cur.copyWith(synced: true);
                }
                return cur;
              })
              .toList(growable: false);
          if (changed) {
            entries.value = List<ReadingProgressEntry>.unmodifiable(next);
            await _persist();
          }
          synced++;
        } on ApiException catch (err) {
          if (err.kind == ApiErrorKind.offline) {
            error = '连不上书库，稍后会自动重试';
            stop = true;
          } else if (err.isUnauthorized) {
            error = '登录已过期，重新登录后会自动同步';
            stop = true;
          } else if (err.kind == ApiErrorKind.server) {
            error = err.message;
            stop = true;
          } else {
            // 书已删除 / 参数不合法之类，重试也不会成功，不再留在队列里
            final next = entries.value
                .where((cur) => cur.comicId != e.comicId)
                .toList(growable: false);
            entries.value = List<ReadingProgressEntry>.unmodifiable(next);
            await _persist();
            error ??= err.message;
          }
        } catch (err) {
          error = '同步失败：$err';
          stop = true;
        }
      }
    } finally {
      _syncLock = false;
      syncing.value = false;
      lastError.value = error;
    }
    return synced;
  }

  Future<File> _file() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}nowen-sync');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}progress.json');
  }

  Future<void> _persist() {
    final snapshot = entries.value;
    _writeChain = _writeChain.then((_) async {
      try {
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode(<String, dynamic>{
            'version': 1,
            'entries': snapshot.map((e) => e.toJson()).toList(),
          }),
          flush: true,
        );
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
        await tmp.rename(file.path);
      } catch (_) {
        // 写盘失败不打断阅读，内存里的记录仍在，下次翻页会再尝试
      }
    });
    return _writeChain;
  }
}
