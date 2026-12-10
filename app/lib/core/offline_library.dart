import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 一本已缓存到手机的书。清单存在书目录下的 manifest.json，
/// 任务进度另存 sqflite（下载服务），两者分开，解包失败也能重试。
class OfflineManifest {
  const OfflineManifest({
    required this.comicId,
    required this.title,
    required this.kind,
    required this.createdAt,
    required this.totalBytes,
    this.pages = const <String>[],
    this.chapters = const <OfflineChapter>[],
  });

  final String comicId;
  final String title;

  /// 'comic'（图片页）或 'novel'（EPUB 章节）
  final String kind;
  final String createdAt;
  final int totalBytes;
  final List<String> pages;
  final List<OfflineChapter> chapters;

  bool get isNovel => kind == 'novel';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'comicId': comicId,
    'title': title,
    'kind': kind,
    'createdAt': createdAt,
    'totalBytes': totalBytes,
    'pages': pages,
    'chapters': chapters.map((c) => c.toJson()).toList(),
  };

  factory OfflineManifest.fromJson(Map<String, dynamic> j) {
    final chapters = <OfflineChapter>[];
    final raw = j['chapters'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map<String, dynamic>) chapters.add(OfflineChapter.fromJson(e));
      }
    }
    final pages = <String>[];
    final pr = j['pages'];
    if (pr is List) {
      for (final e in pr) {
        if (e is String && e.isNotEmpty) pages.add(e);
      }
    }
    return OfflineManifest(
      comicId: (j['comicId'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      kind: (j['kind'] ?? 'comic').toString(),
      createdAt: (j['createdAt'] ?? '').toString(),
      totalBytes: (j['totalBytes'] is int) ? j['totalBytes'] as int : 0,
      pages: pages,
      chapters: chapters,
    );
  }
}

class OfflineChapter {
  const OfflineChapter({required this.title, required this.file});

  final String title;

  /// 相对于书目录的路径
  final String file;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'file': file,
  };

  factory OfflineChapter.fromJson(Map<String, dynamic> j) => OfflineChapter(
    title: (j['title'] ?? '').toString(),
    file: (j['file'] ?? '').toString(),
  );
}

/// 手机本地书仓库。
///
/// 下载完成后把 cbz/zip 或 epub 解包到私有目录，阅读器通过
/// `nowenoffline://<书ID的base64>/page/<n>` 与
/// `nowenoffline://<书ID的base64>/file/<相对路径的base64>` 取内容。
/// 这样网络不可用时也能读，且不依赖后端在线。
class OfflineLibrary {
  OfflineLibrary._();
  static final OfflineLibrary instance = OfflineLibrary._();

  static const String scheme = 'nowenoffline';
  static const String _manifestName = 'manifest.json';

  Future<Directory> get root async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}nowen-offline');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String idSegment(String comicId) =>
      base64Url.encode(utf8.encode(comicId)).replaceAll('=', '');

  String _decodeId(String segment) {
    var s = segment;
    while (s.length % 4 != 0) {
      s += '=';
    }
    return utf8.decode(base64Url.decode(s));
  }

  Future<Directory> dirOf(String comicId) async => Directory(
    '${(await root).path}${Platform.pathSeparator}${idSegment(comicId)}',
  );

  Future<File> manifestFile(String comicId) async => File(
    '${(await dirOf(comicId)).path}${Platform.pathSeparator}$_manifestName',
  );

  Future<bool> has(String comicId) async =>
      (await manifestFile(comicId)).existsSync();

  Future<OfflineManifest?> manifest(String comicId) async {
    try {
      final f = await manifestFile(comicId);
      if (!await f.exists()) return null;
      final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return OfflineManifest.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  Future<List<OfflineManifest>> all() async {
    final out = <OfflineManifest>[];
    try {
      final r = await root;
      await for (final e in r.list()) {
        if (e is! Directory) continue;
        final f = File('${e.path}${Platform.pathSeparator}$_manifestName');
        if (!await f.exists()) continue;
        try {
          final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
          out.add(OfflineManifest.fromJson(j));
        } catch (_) {}
      }
    } catch (_) {}
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  Future<int> totalBytes() async {
    var n = 0;
    for (final m in await all()) {
      n += m.totalBytes;
    }
    return n;
  }

  /// 把下载好的整本书安装到本地仓库。
  ///
  /// [format] 用原文件扩展名判断：zip/cbz 当漫画解包，epub 走 OPF 解析，
  /// 其它（txt 等）当作单文件文本保留。
  Future<OfflineManifest> install({
    required String comicId,
    required String title,
    required String format,
    required String sourcePath,
    required int bytes,
  }) async {
    final dir = await dirOf(comicId);
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);

    final ext = format.toLowerCase().replaceFirst('.', '');
    final raw = await File(sourcePath).readAsBytes();
    final manifest = OfflineManifest(
      comicId: comicId,
      title: title,
      kind: ext == 'epub' ? 'novel' : 'comic',
      createdAt: DateTime.now().toIso8601String(),
      totalBytes: bytes > 0 ? bytes : raw.length,
    );

    if (ext == 'epub' || ext == 'zip' || ext == 'cbz') {
      final arc = ZipDecoder().decodeBytes(raw);
      final files = <String, Uint8List>{};
      for (final f in arc.files) {
        if (!f.isFile) continue;
        final rel = _safeRel(f.name);
        if (rel == null || rel.isEmpty) continue;
        files[rel] = Uint8List.fromList(f.readBytes() ?? const <int>[]);
      }
      for (final entry in files.entries) {
        final out = File('${dir.path}${Platform.pathSeparator}${entry.key}');
        await out.parent.create(recursive: true);
        await out.writeAsBytes(entry.value, flush: true);
      }
      if (ext == 'epub') {
        final info = _parseEpub(files);
        return _write(
          dir,
          OfflineManifest(
            comicId: comicId,
            title: title,
            kind: 'novel',
            createdAt: manifest.createdAt,
            totalBytes: manifest.totalBytes,
            chapters: info.chapters,
          ),
        );
      }
      final pages = files.keys.where(_isImageName).toList()
        ..sort(_naturalCompare);
      return _write(
        dir,
        OfflineManifest(
          comicId: comicId,
          title: title,
          kind: 'comic',
          createdAt: manifest.createdAt,
          totalBytes: manifest.totalBytes,
          pages: pages,
        ),
      );
    }

    // 非压缩包：txt 单文件，仍给它一页「文本」
    final name = ext.isEmpty ? 'book.txt' : 'book.$ext';
    await File('${dir.path}${Platform.pathSeparator}$name')
        .writeAsBytes(raw, flush: true);
    return _write(
      dir,
      OfflineManifest(
        comicId: comicId,
        title: title,
        kind: 'comic',
        createdAt: manifest.createdAt,
        totalBytes: manifest.totalBytes,
        pages: <String>[name],
      ),
    );
  }

  Future<OfflineManifest> _write(Directory dir, OfflineManifest m) async {
    await File('${dir.path}${Platform.pathSeparator}$_manifestName')
        .writeAsString(jsonEncode(m.toJson()), flush: true);
    return m;
  }

  Future<void> remove(String comicId) async {
    final dir = await dirOf(comicId);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// 目录清单：漫画是页，小说是章节，喂给 [ComicPages] 保持与后端同构。
  Future<ComicPages?> pages(String comicId) async {
    final m = await manifest(comicId);
    if (m == null) return null;
    if (m.isNovel) {
      return ComicPages(
        comicId: comicId,
        title: m.title,
        totalPages: m.chapters.length,
        isNovel: true,
        entries: <PageEntry>[
          for (var i = 0; i < m.chapters.length; i++)
            PageEntry(
              index: i,
              name: m.chapters[i].file,
              title: m.chapters[i].title,
            ),
        ],
      );
    }
    return ComicPages(
      comicId: comicId,
      title: m.title,
      totalPages: m.pages.length,
      entries: <PageEntry>[
        for (var i = 0; i < m.pages.length; i++)
          PageEntry(index: i, name: m.pages[i], title: '第 ${i + 1} 页'),
      ],
    );
  }

  /// 本地章节正文。图片 src 改写成 nowenoffline URI，
  /// 让小说阅读器原来的 fetchBytes 流程无需改动即可断网读图。
  Future<ChapterContent?> chapter(String comicId, int index) async {
    final m = await manifest(comicId);
    if (m == null || !m.isNovel) return null;
    if (index < 0 || index >= m.chapters.length) return null;
    final ch = m.chapters[index];
    final dir = await dirOf(comicId);
    String html;
    try {
      html = await File('${dir.path}${Platform.pathSeparator}${ch.file}')
          .readAsString();
    } catch (_) {
      return null;
    }
    return ChapterContent(
      content: _rewriteImages(html, comicId, ch.file),
      title: ch.title,
      mimeType: 'text/html; charset=utf-8',
    );
  }

  String pageUri(String comicId, int index) =>
      '$scheme://${idSegment(comicId)}/page/$index';

  String fileUri(String comicId, String relative) =>
      '$scheme://${idSegment(comicId)}/file/${base64Url.encode(utf8.encode(relative)).replaceAll('=', '')}';

  bool isLocalUri(String url) => url.startsWith('$scheme://');

  /// 读取本地 URI 指向的字节。非本地 URI 返回 null。
  Future<Uint8List?> bytesOf(String url) async {
    if (!isLocalUri(url)) return null;
    final uri = Uri.parse(url);
    if (uri.pathSegments.isEmpty) return null;
    String comicId;
    try {
      comicId = _decodeId(uri.host);
    } catch (_) {
      return null;
    }
    final dir = await dirOf(comicId);
    try {
      if (uri.pathSegments.first == 'page') {
        final idx = int.parse(uri.pathSegments[1]);
        final m = await manifest(comicId);
        if (m == null || idx < 0 || idx >= m.pages.length) return null;
        return await File('${dir.path}${Platform.pathSeparator}${m.pages[idx]}')
            .readAsBytes();
      }
      if (uri.pathSegments.first == 'file') {
        var seg = uri.pathSegments[1];
        while (seg.length % 4 != 0) {
          seg += '=';
        }
        final rel = utf8.decode(base64Url.decode(seg));
        return await File('${dir.path}${Platform.pathSeparator}$rel')
            .readAsBytes();
      }
    } catch (_) {}
    return null;
  }

  // ---------------------------------------------------------- 内部工具

  String _rewriteImages(String html, String comicId, String chapterFile) {
    final base = _dirname(chapterFile);
    return html.replaceAllMapped(
      RegExp(
        r'''(<img\b[^>]*\bsrc\s*=\s*)(["'])([^"']+)\2''',
        caseSensitive: false,
      ),
      (m) {
        var src = m.group(3)!.trim();
        if (isLocalUri(src)) return m.group(0)!;
        if (src.startsWith('data:')) return m.group(0)!;
        try {
          src = Uri.decodeComponent(src);
        } catch (_) {}
        src = src.split('#').first;
        final rel = _joinPath(base, src);
        return '${m.group(1)}${m.group(2)}${fileUri(comicId, rel)}${m.group(2)}';
      },
    );
  }

  _EpubInfo _parseEpub(Map<String, Uint8List> files) {
    final chapters = <OfflineChapter>[];
    var opfPath = 'OEBPS/content.opf';
    final container = files['META-INF/container.xml'];
    if (container != null) {
      final text = utf8.decode(container, allowMalformed: true);
      final m = RegExp(r'''full-path\s*=\s*["']([^"']+)["']''')
          .firstMatch(text);
      if (m != null) opfPath = m.group(1)!;
    }
    if (!files.containsKey(opfPath)) {
      final found = files.keys.where((k) => k.toLowerCase().endsWith('.opf'));
      if (found.isNotEmpty) opfPath = found.first;
    }
    final opfBytes = files[opfPath];
    if (opfBytes == null) return _EpubInfo(chapters);
    final opf = utf8.decode(opfBytes, allowMalformed: true);

    final hrefById = <String, String>{};
    for (final m in RegExp(
      r'<item\b[^>]*>',
      caseSensitive: false,
    ).allMatches(opf)) {
      final tag = m.group(0)!;
      final id = _attr(tag, 'id');
      final href = _attr(tag, 'href');
      final type = _attr(tag, 'media-type').toLowerCase();
      if (id.isEmpty || href.isEmpty) continue;
      if (type.contains('html') || href.toLowerCase().endsWith('.xhtml')) {
        hrefById[id] = href;
      }
    }
    final base = _dirname(opfPath);
    for (final m in RegExp(
      r'<itemref\b[^>]*>',
      caseSensitive: false,
    ).allMatches(opf)) {
      final idref = _attr(m.group(0)!, 'idref');
      final href = hrefById[idref];
      if (href == null || href.isEmpty) continue;
      final file = _joinPath(base, href);
      if (!files.containsKey(file)) continue;
      final html = utf8.decode(files[file]!, allowMalformed: true);
      chapters.add(
        OfflineChapter(title: _chapterTitle(html, chapters.length), file: file),
      );
    }
    // 有些 EPUB 的 spine 缺 itemref，兜底按文件名字序
    if (chapters.isEmpty) {
      final htmls =
          files.keys.where((k) => k.toLowerCase().endsWith('.xhtml')).toList()
            ..sort(_naturalCompare);
      for (var i = 0; i < htmls.length; i++) {
        chapters.add(
          OfflineChapter(
            title: _chapterTitle(
              utf8.decode(files[htmls[i]]!, allowMalformed: true),
              i,
            ),
            file: htmls[i],
          ),
        );
      }
    }
    return _EpubInfo(chapters);
  }

  String _chapterTitle(String html, int index) {
    for (final pattern in <RegExp>[
      RegExp(r'<h[1-6][^>]*>([\s\S]*?)</h[1-6]>', caseSensitive: false),
      RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false),
    ]) {
      final m = pattern.firstMatch(html);
      if (m == null) continue;
      final t = m
          .group(1)!
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (t.isNotEmpty) return t;
    }
    return '第 ${index + 1} 章';
  }

  String _attr(String tag, String name) {
    final m = RegExp(
      '$name\\s*=\\s*[\'"]([^\'"]*)[\'"]',
      caseSensitive: false,
    ).firstMatch(tag);
    return m?.group(1)?.trim() ?? '';
  }

  String _dirname(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  String _joinPath(String base, String rel) {
    if (rel.startsWith('/')) return _safeRel(rel.substring(1)) ?? rel;
    final p = base.isEmpty ? rel : '$base/$rel';
    final parts = <String>[];
    for (final seg in p.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(seg);
    }
    return parts.join('/');
  }

  String? _safeRel(String raw) {
    var s = raw.replaceAll('\\', '/');
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    final parts = <String>[];
    for (final seg in s.split('/')) {
      if (seg.isEmpty || seg == '.' || seg == '..') continue;
      parts.add(seg);
    }
    return parts.isEmpty ? null : parts.join('/');
  }

  bool _isImageName(String p) {
    final s = p.toLowerCase();
    return s.endsWith('.jpg') ||
        s.endsWith('.jpeg') ||
        s.endsWith('.png') ||
        s.endsWith('.webp') ||
        s.endsWith('.gif') ||
        s.endsWith('.bmp') ||
        s.endsWith('.avif');
  }

  /// 文件名里的数字按数值排，避免 page10 排在 page2 前面。
  int _naturalCompare(String a, String b) {
    final an = RegExp(r'\d+').allMatches(a).toList();
    final bn = RegExp(r'\d+').allMatches(b).toList();
    final n = an.length < bn.length ? an.length : bn.length;
    for (var i = 0; i < n; i++) {
      final x = int.tryParse(an[i].group(0) ?? '0') ?? 0;
      final y = int.tryParse(bn[i].group(0) ?? '0') ?? 0;
      if (x != y) return x.compareTo(y);
    }
    return a.compareTo(b);
  }
}

class _EpubInfo {
  const _EpubInfo(this.chapters);
  final List<OfflineChapter> chapters;
}
