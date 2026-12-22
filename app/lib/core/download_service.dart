import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'notice_center.dart';
import 'offline_library.dart';
import 'system_bridge.dart';

enum DownloadStatus { queued, downloading, paused, done, failed, canceled }

class DownloadTask {
  const DownloadTask({
    required this.comicId,
    required this.title,
    required this.coverUrl,
    required this.kind,
    required this.format,
    required this.status,
    required this.downloaded,
    required this.total,
    required this.createdAt,
    this.error,
    this.speed = 0,
    this.localPath,
  });

  final String comicId;
  final String title;
  final String coverUrl;

  /// comic / novel，仅用于界面角标
  final String kind;

  /// cbz / epub / txt
  final String format;
  final DownloadStatus status;
  final int downloaded;
  final int total;
  final String createdAt;
  final String? error;
  final int speed;
  final String? localPath;

  double get progress => total > 0 ? (downloaded / total).clamp(0.0, 1.0) : 0.0;

  bool get isActive =>
      status == DownloadStatus.queued || status == DownloadStatus.downloading;

  String get sizeText => total > 0 ? _fmtSize(total) : _fmtSize(downloaded);

  static String _fmtSize(int n) {
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
    if (n < 1024 * 1024 * 1024) {
      return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(n / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'comicId': comicId,
    'title': title,
    'coverUrl': coverUrl,
    'kind': kind,
    'format': format,
    'status': status.index,
    'downloaded': downloaded,
    'total': total,
    'createdAt': createdAt,
    'error': error,
    'localPath': localPath,
  };

  factory DownloadTask.fromMap(Map<String, dynamic> m) => DownloadTask(
    comicId: m['comicId'] as String,
    title: (m['title'] ?? '').toString(),
    coverUrl: (m['coverUrl'] ?? '').toString(),
    kind: (m['kind'] ?? 'comic').toString(),
    format: (m['format'] ?? '').toString(),
    status:
        DownloadStatus.values[(m['status'] is int ? m['status'] as int : 0)
            .clamp(0, DownloadStatus.values.length - 1)],
    downloaded: (m['downloaded'] is int) ? m['downloaded'] as int : 0,
    total: (m['total'] is int) ? m['total'] as int : 0,
    createdAt: (m['createdAt'] ?? '').toString(),
    error: m['error'] as String?,
    localPath: m['localPath'] as String?,
  );

  DownloadTask copyWith({
    DownloadStatus? status,
    int? downloaded,
    int? total,
    String? error,
    int? speed,
    String? localPath,
    String? format,
  }) => DownloadTask(
    comicId: comicId,
    title: title,
    coverUrl: coverUrl,
    kind: kind,
    format: format ?? this.format,
    status: status ?? this.status,
    downloaded: downloaded ?? this.downloaded,
    total: total ?? this.total,
    createdAt: createdAt,
    error: error,
    speed: speed ?? this.speed,
    localPath: localPath ?? this.localPath,
  );
}

/// 下载队列。一次只跑一个任务，避免多本同时抢带宽和写盘。
///
/// 断点续传用 HTTP Range：暂停时取消请求但保留临时文件，
/// 恢复时带 `Range: bytes=N-` 继续写。服务端不支持 Range 时回退成重下。
class DownloadService {
  DownloadService._();
  static final DownloadService instance = DownloadService._();

  static const _keyWifiOnly = 'download.wifiOnly';
  static const _keyMaxBytes = 'download.maxBytes';
  static const int defaultMaxBytes = 2 * 1024 * 1024 * 1024;

  Database? _db;
  ApiClient? _api;
  final ValueNotifier<List<DownloadTask>> tasks =
      ValueNotifier<List<DownloadTask>>(const <DownloadTask>[]);
  final ValueNotifier<bool> wifiOnly = ValueNotifier<bool>(false);
  final ValueNotifier<int> maxBytes = ValueNotifier<int>(defaultMaxBytes);

  final Map<String, CancelToken> _tokens = <String, CancelToken>{};
  DownloadTask? _running;
  bool _initialized = false;

  Future<void> init(ApiClient api) async {
    if (_initialized) return;
    _initialized = true;
    _api = api;
    // Windows/Linux 桌面端 sqflite 没有原生实现，走 FFI（SQLite 动态库）
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      '$dbPath${Platform.pathSeparator}nowen_downloads.db',
      version: 1,
      onCreate: (db, _) => db.execute('''
        CREATE TABLE IF NOT EXISTS downloads (
          comicId TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          coverUrl TEXT,
          kind TEXT,
          format TEXT,
          status INTEGER NOT NULL,
          downloaded INTEGER NOT NULL,
          total INTEGER NOT NULL,
          createdAt TEXT NOT NULL,
          error TEXT,
          localPath TEXT
        )
      '''),
    );
    final prefs = await SharedPreferences.getInstance();
    wifiOnly.value = prefs.getBool(_keyWifiOnly) ?? false;
    maxBytes.value = prefs.getInt(_keyMaxBytes) ?? defaultMaxBytes;

    final rows = await _db!.query('downloads', orderBy: 'createdAt DESC');
    var restored = rows.map(DownloadTask.fromMap).toList();
    // 上次进程被杀时正在下载的任务，恢复成暂停，让用户手动续
    restored = restored
        .map(
          (t) => t.status == DownloadStatus.downloading
              ? t.copyWith(status: DownloadStatus.paused)
              : t,
        )
        .toList();
    tasks.value = restored;
    _pump();
  }

  Future<void> setWifiOnly(bool value) async {
    wifiOnly.value = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyWifiOnly, value);
  }

  Future<void> setMaxBytes(int value) async {
    maxBytes.value = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyMaxBytes, value);
  }

  Future<Directory> get tempDir async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory(
      '${base.path}${Platform.pathSeparator}nowen-download-tmp',
    );
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  bool isDownloaded(String comicId) => tasks.value.any(
    (t) => t.comicId == comicId && t.status == DownloadStatus.done,
  );

  DownloadTask? taskOf(String comicId) {
    for (final t in tasks.value) {
      if (t.comicId == comicId) return t;
    }
    return null;
  }

  /// 加入下载队列。已下载完成的不重复下载。
  Future<DownloadTask?> enqueue({
    required String comicId,
    required String title,
    String coverUrl = '',
    required String kind,
  }) async {
    final old = taskOf(comicId);
    if (old != null && old.status == DownloadStatus.done) return old;
    if (old != null && old.isActive) return old;

    final task = DownloadTask(
      comicId: comicId,
      title: title,
      coverUrl: coverUrl,
      kind: kind,
      format: 'auto',
      status: DownloadStatus.queued,
      downloaded: old?.downloaded ?? 0,
      total: old?.total ?? 0,
      createdAt: old?.createdAt ?? DateTime.now().toIso8601String(),
      localPath: old?.localPath,
    );
    await _upsert(task);
    _pump();
    return task;
  }

  Future<void> pause(String comicId) async {
    final t = taskOf(comicId);
    if (t == null || !t.isActive) return;
    _tokens[comicId]?.cancel('paused');
    await _upsert(t.copyWith(status: DownloadStatus.paused));
  }

  Future<void> resume(String comicId) async {
    final t = taskOf(comicId);
    if (t == null || t.isActive) return;
    await _upsert(
      t.copyWith(status: DownloadStatus.queued, error: null, speed: 0),
    );
    _pump();
  }

  Future<void> cancel(String comicId) async {
    final t = taskOf(comicId);
    if (t == null) return;
    _tokens[comicId]?.cancel('canceled');
    if (t.localPath != null) {
      try {
        final f = File(t.localPath!);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _upsert(
      t.copyWith(
        status: DownloadStatus.canceled,
        downloaded: 0,
        error: null,
        speed: 0,
        localPath: null,
      ),
    );
  }

  /// 删除记录；[deleteFiles] 为真时把已缓存的书也一起清掉。
  Future<void> remove(String comicId, {bool deleteFiles = true}) async {
    _tokens[comicId]?.cancel('removed');
    if (deleteFiles) {
      await OfflineLibrary.instance.remove(comicId);
      final t = taskOf(comicId);
      if (t?.localPath != null) {
        try {
          final f = File(t!.localPath!);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
    await _db?.delete('downloads', where: 'comicId = ?', whereArgs: [comicId]);
    // 关键：内存列表也要真正移除这一项，只 _emit 一份内容相同的副本
    // ValueListenableBuilder 不会刷新，界面看起来就是「删不掉」。
    tasks.value = tasks.value.where((t) => t.comicId != comicId).toList();
    _api?.localComicIds.remove(comicId);
  }

  Future<void> retry(String comicId) async {
    final t = taskOf(comicId);
    if (t == null) return;
    if (t.localPath != null) {
      try {
        final f = File(t.localPath!);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _upsert(
      t.copyWith(
        status: DownloadStatus.queued,
        downloaded: 0,
        total: 0,
        error: null,
        speed: 0,
        localPath: null,
      ),
    );
    _pump();
  }

  // ------------------------------------------------------------ 队列

  Future<void> _pump() async {
    if (_running != null || _db == null) return;
    final next = tasks.value.firstWhere(
      (t) => t.status == DownloadStatus.queued,
      orElse: () => const DownloadTask(
        comicId: '',
        title: '',
        coverUrl: '',
        kind: '',
        format: '',
        status: DownloadStatus.canceled,
        downloaded: 0,
        total: 0,
        createdAt: '',
      ),
    );
    if (next.comicId.isEmpty) return;
    _running = next;
    try {
      await _run(next);
    } finally {
      _running = null;
      _tokens.remove(next.comicId);
    }
    _pump();
  }

  Future<void> _run(DownloadTask task) async {
    final api = _api;
    if (api == null) return;

    if (wifiOnly.value) {
      final results = await Connectivity().checkConnectivity();
      if (results.isNotEmpty &&
          results.every((r) => r == ConnectivityResult.mobile)) {
        await _upsert(
          task.copyWith(
            status: DownloadStatus.failed,
            error: '已开启「仅 Wi-Fi 下载」，当前是移动网络',
          ),
        );
        return;
      }
    }

    final tmp = File(
      '${(await tempDir).path}${Platform.pathSeparator}'
      '${OfflineLibrary.instance.idSegment(task.comicId)}.part',
    );
    var start = 0;
    if (await tmp.exists()) {
      start = await tmp.length();
    }
    final resume = start > 0;
    final headers = await api.cookieHeaders();
    if (resume) headers['Range'] = 'bytes=$start-';

    final token = CancelToken();
    _tokens[task.comicId] = token;
    await _upsert(
      task.copyWith(status: DownloadStatus.downloading, localPath: tmp.path),
    );

    var lastBytes = start;
    var lastAt = DateTime.now();
    final usedAtStart = await OfflineLibrary.instance.totalBytes();
    var limitHit = false;
    try {
      final url =
          '${api.baseUrl}/api/comics/'
          '${Uri.encodeComponent(task.comicId)}/export?format=auto';
      final res = await _dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          headers: headers,
          validateStatus: (s) => s != null && s >= 200 && s < 400,
        ),
        cancelToken: token,
      );
      final code = res.statusCode ?? 200;
      final append = resume && code == 206;
      final sink = tmp.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      var received = append ? start : 0;
      final serverTotal = res.headers.value('content-length');
      final declared = append
          ? start + (int.tryParse(serverTotal ?? '') ?? 0)
          : int.tryParse(serverTotal ?? '') ?? 0;
      await for (final chunk in res.data!.stream) {
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now();
        final dt = now.difference(lastAt).inMilliseconds;
        if (dt >= 200) {
          lastAt = now;
          final live = taskOf(task.comicId);
          if (live == null || live.status == DownloadStatus.canceled) break;
          if (usedAtStart + received > maxBytes.value) {
            limitHit = true;
            token.cancel('limit');
            break;
          }
          final bytes = (received - lastBytes) * 1000 ~/ dt;
          lastBytes = received;
          await _upsert(
            live.copyWith(
              downloaded: received,
              total: declared > received ? declared : received,
              speed: bytes,
            ),
          );
        }
      }
      await sink.close();
      received = await tmp.length();
      if (limitHit) {
        await _upsert(
          taskOf(task.comicId)!.copyWith(
            status: DownloadStatus.failed,
            downloaded: received,
            error: '超过缓存上限（${_fmtLimit(maxBytes.value)}），请调高上限或删除旧书',
          ),
        );
        return;
      }

      final current = taskOf(task.comicId);
      if (current == null || current.status == DownloadStatus.canceled) return;

      // 后端现场打包时没有 Content-Length，只能在结束时拿到真实大小
      final total = declared > received ? declared : received;
      await _upsert(
        current.copyWith(downloaded: received, total: total, speed: 0),
      );

      final cd = res.headers.value('content-disposition') ?? '';
      final ext = _extOf(cd, url);
      await OfflineLibrary.instance.install(
        comicId: task.comicId,
        title: task.title,
        format: ext,
        sourcePath: tmp.path,
        bytes: received,
      );
      await _upsert(
        taskOf(task.comicId)!.copyWith(
          status: DownloadStatus.done,
          format: ext,
          downloaded: received,
          total: total,
        ),
      );
      api.localComicIds.add(task.comicId);
      if (await tmp.exists()) await tmp.delete();
      // 下载完记一条通知，设置页的未读角标靠它
      await NoticeCenter.add(
        title: '下载完成',
        body: '《${task.title}》已存到本机，断网也能读',
        kind: 'download',
      );
      // 同时发一条系统通知：App 退到后台 / 开着别的页面也能看到
      unawaited(
        SystemBridge.notify(
          title: '下载完成',
          body: '《${task.title}》已存到本机，断网也能读',
        ),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        // 暂停/取消已经写过状态，这里不再覆盖
        return;
      }
      await _fail(task, e.message ?? '下载失败');
    } catch (e) {
      await _fail(task, e.toString());
    }
  }

  Future<void> _fail(DownloadTask task, String message) async {
    final current = taskOf(task.comicId);
    if (current == null || current.status == DownloadStatus.canceled) return;
    await _upsert(
      current.copyWith(status: DownloadStatus.failed, error: message, speed: 0),
    );
  }

  String _extOf(String disposition, String url) {
    final m = RegExp(
      r"filename\*?\s*=\s*(?:UTF-8'')?([^;\s]+)",
      caseSensitive: false,
    ).firstMatch(disposition);
    if (m != null) {
      final name = Uri.decodeComponent(m.group(1)!.replaceAll('"', ''));
      final ext = name.contains('.') ? name.split('.').last : '';
      if (ext.isNotEmpty) return ext.toLowerCase();
    }
    final q = Uri.parse(url).queryParameters['format'];
    return (q == null || q == 'auto') ? 'cbz' : q.toLowerCase();
  }

  static String _fmtLimit(int n) {
    if (n >= 1024 * 1024 * 1024) {
      return '${(n / 1024 / 1024 / 1024).toStringAsFixed(0)} GB';
    }
    return '${(n / 1024 / 1024).toStringAsFixed(0)} MB';
  }

  final Dio _dio = Dio();

  // ------------------------------------------------------------ 状态

  Future<void> _upsert(DownloadTask t) async {
    await _db?.insert(
      'downloads',
      t.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _emitWith(t);
  }

  void _emitWith(DownloadTask t) {
    final list = List<DownloadTask>.from(tasks.value);
    final i = list.indexWhere((x) => x.comicId == t.comicId);
    if (i >= 0) {
      list[i] = t;
    } else {
      list.insert(0, t);
    }
    tasks.value = list;
  }
}
