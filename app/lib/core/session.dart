import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'app_config.dart';
import 'download_service.dart';
import 'progress_sync.dart';

enum SessionStatus {
  /// 正在读本地配置 / 正在探测服务器
  booting,

  /// 还没配置过服务器地址
  needsServer,

  /// 服务器可用，但上面一个用户都没有（要先去网页端建管理员）
  needsSetup,

  /// 服务器可用，但当前未登录
  needsLogin,

  /// 已登录，可以用
  ready,
}

/// 全局会话状态机。路由的跳转完全由它驱动：
/// 没地址 → 连接页；没登录 → 登录页；已登录 → 书架。
class SessionController extends ChangeNotifier {
  SessionController(this.config);

  final AppConfig config;

  ApiClient? _api;
  SessionStatus _status = SessionStatus.booting;
  String? _error;
  AuthUser? _user;

  SessionStatus get status => _status;
  String? get error => _error;
  AuthUser? get user => _user;
  String? get serverUrl => _api?.baseUrl ?? config.baseUrl;

  ApiClient get api {
    final client = _api;
    if (client == null) {
      throw StateError('ApiClient 尚未初始化，应该先连接服务器');
    }
    return client;
  }

  /// 给「可能比启动握手更早渲染」的页面用：没就绪时返回 null，
  /// 页面等 SessionScope 通知后再取，而不是直接抛异常把整屏打白。
  ApiClient? get apiOrNull => _api;

  void _set(SessionStatus status, {String? error}) {
    _status = status;
    _error = error;
    notifyListeners();
  }

  /// 冷启动：有地址就直接探一次，省掉用户重新登录的步骤
  Future<void> bootstrap() async {
    final saved = config.baseUrl;
    if (saved == null || saved.isEmpty) {
      _set(SessionStatus.needsServer);
      return;
    }
    await connect(saved, remember: false);
  }

  /// 连接并探测登录状态。[remember] 为 true 时写回本地配置。
  Future<void> connect(String rawUrl, {bool remember = true}) async {
    final url = normalizeBaseUrl(rawUrl);
    if (url == null) {
      _set(
        SessionStatus.needsServer,
        error: '地址格式不对，应形如 http://192.168.1.10:6681',
      );
      return;
    }

    _set(SessionStatus.booting);
    ApiClient? client;
    try {
      client = await ApiClient.create(
        url,
        altBaseUrl: config.altUrl,
        autoFallback: config.autoFallback,
        trustSelfSigned: config.trustSelfSigned,
      );
      // 自动回退真的切过去之后，把「上次可用」记下来，下次优先连它
      client.onBaseSwitched = (used) async {
        await config.saveLastGoodSlot(used == config.altUrl ? 'remote' : 'lan');
      };
      final me = await client.me();

      _api = client;
      _user = me.user;
      // 下载队列与登录会话绑定：Cookie 和根地址都从这里的 client 取
      await DownloadService.instance.init(client);
      if (remember) {
        await config.saveServer(url);
      }

      if (me.needsSetup) {
        _set(SessionStatus.needsSetup);
      } else if (me.user == null) {
        _set(SessionStatus.needsLogin);
      } else {
        _set(SessionStatus.ready);
        unawaited(ProgressSync.instance.syncAll(client));
      }
    } on ApiException catch (e) {
      // 连不上书库也保留 client：本地离线书通过 nowenoffline:// 读取，
      // 不走网络，靠它就能在离线书架里正常打开。
      _api = client ?? _api;
      _user = null;
      _set(SessionStatus.needsServer, error: e.message);
    }
  }

  /// 离线阅读前确保有一个可用的 ApiClient：即使从未连上过服务器，
  /// 也建一个只用于本地 URI 的客户端（不会发网络请求）。
  Future<void> ensureOfflineClient() async {
    if (_api != null) return;
    final saved = config.baseUrl;
    final raw = (saved == null || saved.isEmpty)
        ? 'http://127.0.0.1:6681'
        : saved;
    final url = normalizeBaseUrl(raw);
    if (url == null) return;
    try {
      final client = await ApiClient.create(
        url,
        altBaseUrl: config.altUrl,
        autoFallback: config.autoFallback,
        trustSelfSigned: config.trustSelfSigned,
      );
      _api = client;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> login(String username, String password) async {
    final client = api;
    final user = await client.login(username, password);
    _user = user;
    await config.saveLastUser(username);
    _set(SessionStatus.ready);
    unawaited(ProgressSync.instance.syncAll(client));
  }

  /// 重新探测一次（用于网页端建完管理员后回来刷新）
  Future<void> refresh() async {
    final client = _api;
    if (client == null) return;
    try {
      final me = await client.me();
      _user = me.user;
      if (me.needsSetup) {
        _set(SessionStatus.needsSetup);
      } else if (me.user == null) {
        _set(SessionStatus.needsLogin);
      } else {
        _set(SessionStatus.ready);
        unawaited(ProgressSync.instance.syncAll(client));
      }
    } on ApiException catch (e) {
      _set(SessionStatus.needsServer, error: e.message);
    }
  }

  /// 任意页面收到 401 都调这里：丢掉用户态，路由会自动弹回登录页。
  /// 比在每个请求处各写一遍可靠，也不会出现「停在空白书架」。
  void handleUnauthorized() {
    if (_status == SessionStatus.needsLogin) return;
    _user = null;
    _set(SessionStatus.needsLogin, error: '登录已过期，请重新登录');
  }

  Future<void> logout() async {
    try {
      await api.logout();
    } on ApiException {
      // 服务端登出失败不影响本地清空
    }
    _user = null;
    _set(SessionStatus.needsLogin);
  }

  /// 换服务器：清掉地址，回到连接页
  Future<void> changeServer() async {
    await config.clearServer();
    _api = null;
    _user = null;
    _set(SessionStatus.needsServer);
  }

  /// P12 保存双地址与策略。
  ///
  /// 主地址没变就只热更新备用地址/开关；主地址变了意味着换了台服务器，
  /// 直接重新连一次（Cookie 是跟着域走的，旧登录态不作数）。
  Future<void> applyServers({
    required String primary,
    String? alternate,
    required bool autoFallback,
    required bool trustSelfSigned,
  }) async {
    await config.saveServers(
      primary: primary,
      alternate: alternate,
      autoFallback: autoFallback,
      trustSelfSigned: trustSelfSigned,
    );

    final client = _api;
    if (client == null || client.baseUrl != primary) {
      await connect(primary, remember: false);
      return;
    }
    await client.configure(
      altBaseUrl: alternate,
      autoFallback: autoFallback,
      trustSelfSigned: trustSelfSigned,
    );
    notifyListeners();
  }

  /// 「清除登录状态」：服务端登出 + 清本地 Cookie，回到登录页
  Future<void> clearLoginState() async {
    final client = _api;
    if (client != null) {
      try {
        await client.logout();
      } on ApiException {
        // 服务端不可达也要能清本地
      }
      await client.clearCookies();
    }
    _user = null;
    _set(SessionStatus.needsLogin);
  }
}
