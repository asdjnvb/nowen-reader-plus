import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 封面缓存的实际占用：CachedNetworkImage 默认落在临时目录的 libCachedImageData 下。
Future<int> coverCacheBytes() async {
  try {
    final dir = await getTemporaryDirectory();
    final cacheDir = Directory('${dir.path}/libCachedImageData');
    if (!await cacheDir.exists()) return 0;
    var total = 0;
    await for (final e in cacheDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (e is File) {
        try {
          total += await e.length();
        } catch (_) {
          // 单个文件被删 / 被占用时跳过，不要因为一张图统计失败就整体报错
        }
      }
    }
    return total;
  } catch (_) {
    return 0;
  }
}

/// 缓存大小的统一展示格式（设置行、缓存管理页共用）。
String formatCacheBytes(int bytes) {
  if (bytes <= 0) return '0 KB';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  if (bytes < 1024 * 1024 * 1024) {
    final mb = bytes / 1024 / 1024;
    // 500MB 这种整值别写成 500.0 MB
    return mb >= 100 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
