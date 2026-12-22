import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

/// 本地偏好：服务器地址（双地址）、上次登录的用户名。
/// 服务器地址绝不写死在代码里 —— 家里 NAS、公司、内网穿透地址都不一样。
class AppConfig {
  AppConfig._(
    this._prefs,
    this.baseUrl,
    this.altUrl,
    this.lastUser,
    this.autoFallback,
    this.trustSelfSigned,
    this.lastGoodSlot,
    this.themeMode,
    this.accent,
  );

  static const _keyBaseUrl = 'server.base_url';
  static const _keyAltUrl = 'server.alt_url';
  static const _keyLastUser = 'server.last_user';
  static const _keyAutoFallback = 'server.auto_fallback';
  static const _keyTrustCert = 'server.trust_self_signed';
  static const _keyLastGood = 'server.last_good_slot';
  static const _keyThemeMode = 'ui.theme_mode';
  static const _keyAccent = 'ui.accent';

  final SharedPreferences _prefs;

  /// 主地址（局域网优先），形如 `http://192.168.1.10:6681`
  String? baseUrl;

  /// 备用地址（域名 / 内网穿透），可为空
  String? altUrl;

  /// 上次登录的用户名，用于登录页预填
  String? lastUser;

  /// 主地址连不上时自动换备用地址重试
  bool autoFallback;

  /// 信任自签名证书（只对自己的服务器开）
  bool trustSelfSigned;

  /// 最近一次连上的那一路：`lan` / `remote`
  String? lastGoodSlot;

  /// 外观模式（P11e）。用 ValueNotifier 是因为改完要立刻重建 MaterialApp，
  /// 而 [AppConfig] 本身不是 Listenable。
  final ValueNotifier<ThemeMode> themeMode;

  /// App 外壳主题配色 id（P11e，六套之一）。同样用 ValueNotifier 触发外壳重建。
  final ValueNotifier<String> accent;

  static Future<AppConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppConfig._(
      prefs,
      prefs.getString(_keyBaseUrl),
      prefs.getString(_keyAltUrl),
      prefs.getString(_keyLastUser),
      prefs.getBool(_keyAutoFallback) ?? true,
      prefs.getBool(_keyTrustCert) ?? false,
      prefs.getString(_keyLastGood) ?? 'lan',
      ValueNotifier<ThemeMode>(_parseThemeMode(prefs.getInt(_keyThemeMode))),
      ValueNotifier<String>(prefs.getString(_keyAccent) ?? 'indigo'),
    );
  }

  Future<void> saveServer(String url) async {
    baseUrl = url;
    await _prefs.setString(_keyBaseUrl, url);
  }

  /// P12 保存：两个地址 + 两个开关一起落盘
  Future<void> saveServers({
    String? primary,
    String? alternate,
    bool? autoFallback,
    bool? trustSelfSigned,
  }) async {
    if (primary != null) {
      baseUrl = primary;
      await _prefs.setString(_keyBaseUrl, primary);
    }
    if (alternate != null) {
      altUrl = alternate;
      await _prefs.setString(_keyAltUrl, alternate);
    }
    if (autoFallback != null) {
      this.autoFallback = autoFallback;
      await _prefs.setBool(_keyAutoFallback, autoFallback);
    }
    if (trustSelfSigned != null) {
      this.trustSelfSigned = trustSelfSigned;
      await _prefs.setBool(_keyTrustCert, trustSelfSigned);
    }
  }

  Future<void> saveLastGoodSlot(String slot) async {
    lastGoodSlot = slot;
    await _prefs.setString(_keyLastGood, slot);
  }

  Future<void> saveLastUser(String username) async {
    lastUser = username;
    await _prefs.setString(_keyLastUser, username);
  }

  Future<void> saveThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    await _prefs.setInt(_keyThemeMode, mode.index);
  }

  Future<void> saveAccent(String id) async {
    accent.value = id;
    await _prefs.setString(_keyAccent, id);
  }

  Future<void> clearServer() async {
    baseUrl = null;
    await _prefs.remove(_keyBaseUrl);
  }
}

/// 把用户随手输入的地址规整成可用的根地址。
/// 支持 `192.168.1.10:6681`、`http://nas.local`、带反代子路径的 `https://x.com/nowen`。
/// 返回 null 表示这个地址无法解析。
String? normalizeBaseUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'http://$s';

  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) return null;

  final scheme = uri.scheme == 'https' ? 'https' : 'http';
  // Uri.port 在未显式指定时会填默认端口，所以必须用 hasPort 判断，
  // 否则 http://nas.local 会被写成 http://nas.local:80
  final port = uri.hasPort ? ':${uri.port}' : '';

  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }

  return '$scheme://${uri.host}$port$path';
}

/// 默认端口：服务端默认监听 6681
const String kDefaultServerPort = '6681';

/// 已保存的根地址 → 拆成「地址」「端口」两个输入框的值
({String host, String port}) splitServerAddress(String? baseUrl) {
  final raw = (baseUrl ?? '').trim();
  if (raw.isEmpty) return (host: '', port: kDefaultServerPort);
  final keepScheme = raw.contains('://');
  final uri = Uri.tryParse(keepScheme ? raw : 'http://$raw');
  if (uri == null || uri.host.isEmpty) {
    return (host: raw, port: kDefaultServerPort);
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final host = keepScheme
      ? '${uri.scheme}://${uri.host}$path'
      : '${uri.host}$path';
  final port = uri.hasPort ? '${uri.port}' : '';
  return (host: host, port: port);
}

/// 「地址」+「端口」两个输入框 → 完整根地址；无法解析返回 null。
/// 端口留空表示不带端口；地址里若误粘贴了 `host:port`，以端口输入框为准。
String? composeServerAddress(String hostInput, String portInput) {
  var host = hostInput.trim();
  if (host.isEmpty) return null;
  final portText = portInput.trim();
  if (portText.isNotEmpty) {
    final p = int.tryParse(portText);
    if (p == null || p < 1 || p > 65535) return null;
  }
  if (!host.contains('://')) host = 'http://$host';
  final uri = Uri.tryParse(host);
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = uri.scheme == 'https' ? 'https' : 'http';
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final port = portText.isEmpty ? '' : ':$portText';
  return '$scheme://${uri.host}$port$path';
}

/// 0 = 跟随系统，1 = 浅色，2 = 深色（对应 ThemeMode 的声明顺序）
ThemeMode _parseThemeMode(int? raw) => switch (raw) {
  1 => ThemeMode.light,
  2 => ThemeMode.dark,
  _ => ThemeMode.system,
};
