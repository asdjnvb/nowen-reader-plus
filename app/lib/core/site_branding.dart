import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 站点品牌：后端站点设置里的名称与自定义图标。
class SiteBrandingData {
  const SiteBrandingData({
    this.name = 'NowenReader',
    this.icon,
    this.fetchedAt,
  });

  final String name;
  final Uint8List? icon;
  final DateTime? fetchedAt;
}

/// 站点品牌的全局状态与本地磁盘缓存。
///
/// 设计要点（用户要求「站点名称/图标改为手动请求获取」）：
/// - 首页顶栏只从这里读，**不主动发任何网络请求**；
/// - 只有「设置 → 站点设置 → 同步数据」会真正去后端拉一次并写缓存；
/// - 写入后通过 [current] 通知所有监听者，首页顶栏即时刷新；
/// - 冷启动先把上次同步结果读出来秒显，没有缓存就用内置默认值。
class SiteBrandingStore {
  /// 当前品牌状态。首页顶栏 `ValueListenableBuilder` 监听它。
  static final ValueNotifier<SiteBrandingData> current =
      ValueNotifier<SiteBrandingData>(const SiteBrandingData());

  static bool _cacheLoaded = false;

  /// 只读一次本地缓存灌进 [current]；幂等，首页启动调用即可。
  static Future<void> loadCached() async {
    if (_cacheLoaded) return;
    _cacheLoaded = true;
    final cached = await read();
    if (cached != null) current.value = cached;
  }

  /// 手动同步成功后调用：写磁盘 + 更新全局状态（顶栏会跟着刷新）。
  static Future<void> save(SiteBrandingData data) async {
    await write(data);
    current.value = data;
  }

  static Future<Directory> _dir() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/site_branding');
  }

  static Future<SiteBrandingData?> read() async {
    try {
      final dir = await _dir();
      final metaFile = File('${dir.path}/meta.json');
      if (!await metaFile.exists()) return null;
      final meta = jsonDecode(await metaFile.readAsString());
      if (meta is! Map) return null;
      final rawName = meta['name'];
      final name = rawName is String && rawName.trim().isNotEmpty
          ? rawName.trim()
          : 'NowenReader';
      Uint8List? icon;
      if (meta['hasIcon'] == true) {
        try {
          final iconFile = File('${dir.path}/icon.bin');
          if (await iconFile.exists()) {
            final bytes = await iconFile.readAsBytes();
            if (bytes.isNotEmpty) icon = bytes;
          }
        } catch (_) {
          // 图标文件缺失不影响名称回显
        }
      }
      final rawAt = meta['fetchedAt'];
      return SiteBrandingData(
        name: name,
        icon: icon,
        fetchedAt: rawAt is String ? DateTime.tryParse(rawAt) : null,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(SiteBrandingData data) async {
    try {
      final dir = await _dir();
      await dir.create(recursive: true);
      final iconFile = File('${dir.path}/icon.bin');
      final bytes = data.icon;
      final hasIcon = bytes != null && bytes.isNotEmpty;
      if (hasIcon) {
        final tmp = File('${iconFile.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(iconFile.path);
      } else if (await iconFile.exists()) {
        await iconFile.delete();
      }
      final metaFile = File('${dir.path}/meta.json');
      final tmp = File('${metaFile.path}.tmp');
      await tmp.writeAsString(
        jsonEncode(<String, dynamic>{
          'name': data.name,
          'hasIcon': hasIcon,
          'fetchedAt': (data.fetchedAt ?? DateTime.now()).toIso8601String(),
        }),
        flush: true,
      );
      await tmp.rename(metaFile.path);
    } catch (_) {
      // 本地缓存写失败只影响下次启动的秒开，不影响本次展示
    }
  }
}
