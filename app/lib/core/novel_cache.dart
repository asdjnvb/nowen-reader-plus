import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 磁盘上的小说章节正文缓存（只存正文，不存排版）。
///
/// 排版结果依赖 TextPainter / ui.Image 和屏幕尺寸、字号、页边距等本地参数，
/// 没法跨会话复用；这里只把标题和段落落盘，重进书或翻到已读章节时省掉网络请求。
///
/// 落盘位置：应用支持目录 `novel_cache/<scope>/<bookKey>/`
/// - scope 由服务器地址 + 用户名哈希得到，避免切换账号后串读别人缓存
/// - bookKey 用 comicId 哈希，避免 comicId 里的特殊字符变成路径
/// - meta.json 记录目录指纹（章节数 + 每章标题），书库重扫后目录变了整本缓存作废
/// - 每个章节文件名为 `ch_<index>.json`
class NovelDiskCache {
  NovelDiskCache._();

  static final NovelDiskCache instance = NovelDiskCache._();

  /// 单本书最多保留多少章正文
  static const int maxChaptersPerBook = 200;

  /// 全局磁盘上限
  static const int maxTotalBytes = 50 * 1024 * 1024;

  static const String _metaName = 'meta.json';

  int _writes = 0;

  /// 服务器 + 用户维度的隔离标识
  static String scopeKey(String baseUrl, String? username) =>
      _stableHash('${baseUrl.trim()}|${username ?? ''}');

  /// 目录指纹：章节数 + 每章序号 / 文件名 / 标题。目录增删或标题变了就判定缓存失效。
  static String tocFingerprint(ComicPages toc) {
    final b = StringBuffer('${toc.entries.length}');
    for (final e in toc.entries) {
      b
        ..write('|')
        ..write(e.index)
        ..write(':')
        ..write(e.name)
        ..write(':')
        ..write(e.title);
    }
    return _stableHash(b.toString());
  }

  /// FNV-1a 32 位；不用 String.hashCode，跨进程不稳定
  static String _stableHash(String input) {
    var h = 0x811c9dc5;
    for (final c in input.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  Future<Directory?> _rootDir({bool create = true}) async {
    try {
      final support = await getApplicationSupportDirectory();
      final root = Directory(
        '${support.path}${Platform.pathSeparator}novel_cache',
      );
      if (create && !await root.exists()) {
        await root.create(recursive: true);
      }
      return root;
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> _bookDir(
    String scope,
    String comicId, {
    bool create = false,
  }) async {
    final root = await _rootDir(create: create);
    if (root == null) return null;
    final dir = Directory(
      '${root.path}${Platform.pathSeparator}$scope'
      '${Platform.pathSeparator}${_stableHash(comicId)}',
    );
    if (create && !await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 打开一本书时调用：校验目录指纹，不一致就清掉整本旧缓存并写入新指纹。
  Future<void> prepareBook(
    String scope,
    String comicId,
    String fingerprint,
  ) async {
    try {
      final dir = await _bookDir(scope, comicId, create: true);
      if (dir == null) return;
      final meta = File('${dir.path}${Platform.pathSeparator}$_metaName');
      if (await meta.exists()) {
        try {
          final raw = await meta.readAsString();
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['fingerprint'] == fingerprint) return;
        } catch (_) {
          // meta 损坏 → 当作失效重建
        }
      }
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      await dir.create(recursive: true);
      await meta.writeAsString(
        jsonEncode(<String, dynamic>{
          'fingerprint': fingerprint,
          'comicId': comicId,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        }),
        flush: true,
      );
    } catch (_) {
      // 缓存读写失败不影响正常阅读
    }
  }

  Future<NovelCachedChapter?> readChapter(
    String scope,
    String comicId,
    int index,
  ) async {
    if (scope.isEmpty || comicId.isEmpty || index < 0) return null;
    try {
      final dir = await _bookDir(scope, comicId);
      if (dir == null) return null;
      final f = File('${dir.path}${Platform.pathSeparator}ch_$index.json');
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return null;
      final rawTitle = decoded['title'];
      final rawParas = decoded['paragraphs'];
      if (rawParas is! List) return null;
      final paras = <String>[];
      for (final p in rawParas) {
        if (p is String) paras.add(p);
      }
      if (paras.isEmpty) return null;
      // 读命中刷新修改时间，淘汰时按最久未用先删
      unawaited(
        f.setLastModified(DateTime.now()).then((_) {}, onError: (_) {}),
      );
      return NovelCachedChapter(
        title: rawTitle is String ? rawTitle : '',
        paragraphs: paras,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> writeChapter(
    String scope,
    String comicId,
    int index,
    String title,
    List<String> paragraphs,
  ) async {
    if (scope.isEmpty || comicId.isEmpty || index < 0 || paragraphs.isEmpty) {
      return;
    }
    try {
      final dir = await _bookDir(scope, comicId, create: true);
      if (dir == null) return;
      final f = File('${dir.path}${Platform.pathSeparator}ch_$index.json');
      await f.writeAsString(
        jsonEncode(<String, dynamic>{
          'title': title,
          'paragraphs': paragraphs,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        }),
      );
      _writes++;
      if (_writes % 4 == 0) unawaited(_evict(dir));
    } catch (_) {
      // 写盘失败忽略
    }
  }

  Future<void> _evict(Directory bookDir) async {
    try {
      // 1) 单本最多保留 maxChaptersPerBook 章，按修改时间淘汰最旧
      final bookFiles = <File>[];
      await for (final e in bookDir.list(followLinks: false)) {
        if (e is File && _isChapterFile(e.path)) bookFiles.add(e);
      }
      if (bookFiles.length > maxChaptersPerBook) {
        final metas = <_FileMeta>[];
        for (final f in bookFiles) {
          try {
            final st = await f.stat();
            metas.add(_FileMeta(f, st.size, st.modified));
          } catch (_) {}
        }
        metas.sort((a, b) => a.modified.compareTo(b.modified));
        final remove = metas.length - maxChaptersPerBook;
        for (var i = 0; i < remove; i++) {
          try {
            await metas[i].file.delete();
          } catch (_) {}
        }
      }

      // 2) 全局上限，超出后继续淘汰最旧的到 85%
      final root = await _rootDir(create: false);
      if (root == null || !await root.exists()) return;
      final all = <_FileMeta>[];
      var total = 0;
      await for (final e in root.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        try {
          final st = await e.stat();
          total += st.size;
          all.add(_FileMeta(e, st.size, st.modified));
        } catch (_) {}
      }
      if (total <= maxTotalBytes) return;
      all.sort((a, b) => a.modified.compareTo(b.modified));
      final target = (maxTotalBytes * 0.85).round();
      for (final item in all) {
        if (total <= target) break;
        try {
          await item.file.delete();
          total -= item.size;
        } catch (_) {}
      }
    } catch (_) {
      // 淘汰失败不打扰阅读
    }
  }

  static bool _isChapterFile(String path) {
    final name = path.split(Platform.pathSeparator).last;
    return name.startsWith('ch_') && name.endsWith('.json');
  }

  Future<int> totalBytes() async {
    try {
      final root = await _rootDir(create: false);
      if (root == null || !await root.exists()) return 0;
      var total = 0;
      await for (final e in root.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        try {
          total += await e.length();
        } catch (_) {}
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> clearAll() async {
    try {
      final root = await _rootDir(create: false);
      if (root != null && await root.exists()) {
        await root.delete(recursive: true);
      }
    } catch (_) {}
    _writes = 0;
  }
}

class NovelCachedChapter {
  const NovelCachedChapter({required this.title, required this.paragraphs});

  final String title;
  final List<String> paragraphs;
}

class _FileMeta {
  const _FileMeta(this.file, this.size, this.modified);

  final File file;
  final int size;
  final DateTime modified;
}
