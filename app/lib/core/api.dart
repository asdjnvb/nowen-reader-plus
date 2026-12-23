import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:path_provider/path_provider.dart';

import 'app_config.dart';
import 'models.dart';
import 'offline_library.dart';

export 'models.dart';

enum ApiErrorKind {
  /// 连不上：地址错、没网、服务没起来、被防火墙拦
  offline,
  unauthorized,
  forbidden,
  notFound,
  badRequest,
  server,
  unknown,
}

class ApiException implements Exception {
  ApiException(this.kind, this.message, {this.statusCode});

  final ApiErrorKind kind;
  final String message;
  final int? statusCode;

  bool get isUnauthorized => kind == ApiErrorKind.unauthorized;

  @override
  String toString() => message;
}

/// 统一的后端访问入口。
///
/// 两个关键点：
/// 1. 服务端鉴权只认 Cookie（`nowen_session`），没有 Bearer Token，
///    所以必须用持久化 CookieJar，否则每次启动都要重新登录。
/// 2. `CachedNetworkImage` 这类图片组件不会自动带 Cookie，
///    封面和漫画页必须用 [cookieHeaders] 手动塞进请求头，否则全是 401 裂图。
class ApiClient {
  ApiClient._(this._dio, this._jar, this.baseUrl);

  final Dio _dio;
  final CookieJar _jar;

  /// 当前生效的根地址。P12 的「自动回退」会在运行时把它切到备用地址，
  /// 所以这里不能是 final；切完之后缩略图 / 章节请求会立刻跟着走新地址。
  String baseUrl;

  /// 备用地址（域名 / 内网穿透），空表示没配
  String? altBaseUrl;

  /// 已下载到本地的书 ID 缓存。命中时阅读相关的几个方法直接走本地仓库，
  /// 断网也能读；没命中的书保持原来的网络流程不变。
  final Set<String> localComicIds = <String>{};

  Future<void> refreshLocalIds() async {
    localComicIds
      ..clear()
      ..addAll((await OfflineLibrary.instance.all()).map((m) => m.comicId));
  }

  bool isLocal(String comicId) => localComicIds.contains(comicId);

  /// 主地址连不上时自动换备用地址重试一次
  bool autoFallback = true;

  /// 切换成功后回调（Session 用它把「上次可用」写进本地配置）
  void Function(String url)? onBaseSwitched;

  static Future<ApiClient> create(
    String baseUrl, {
    String? altBaseUrl,
    bool autoFallback = true,
    bool trustSelfSigned = false,
  }) async {
    final supportDir = await getApplicationSupportDirectory();
    final cookieDir = Directory('${supportDir.path}/cookies');
    if (!cookieDir.existsSync()) {
      await cookieDir.create(recursive: true);
    }

    final jar = PersistCookieJar(storage: FileStorage(cookieDir.path));
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
        headers: const {'Accept': 'application/json'},
        validateStatus: (_) => true,
        responseType: ResponseType.json,
      ),
    );
    if (trustSelfSigned) {
      // 只对自己部署的服务器有意义，默认关
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient();
          client.badCertificateCallback = (_, _, _) => true;
          return client;
        },
      );
    }
    dio.interceptors.add(CookieManager(jar));
    final client = ApiClient._(dio, jar, baseUrl)
      ..altBaseUrl = altBaseUrl
      ..autoFallback = autoFallback;
    await client.refreshLocalIds();
    return client;
  }

  /// 换根地址：Cookie 跟着搬到新域，不然切过去立刻变未登录。
  Future<void> switchBase(String url) async {
    if (url == baseUrl) return;
    final previous = Uri.parse('$baseUrl/');
    final next = Uri.parse('$url/');
    final cookies = await _jar.loadForRequest(previous);
    baseUrl = url;
    _dio.options.baseUrl = url;
    if (cookies.isNotEmpty) {
      await _jar.saveFromResponse(next, cookies);
    }
  }

  Future<void> configure({
    String? altBaseUrl,
    bool? autoFallback,
    bool? trustSelfSigned,
  }) async {
    if (altBaseUrl != null) this.altBaseUrl = altBaseUrl;
    if (autoFallback != null) this.autoFallback = autoFallback;
    if (trustSelfSigned != null) {
      _dio.httpClientAdapter = trustSelfSigned
          ? IOHttpClientAdapter(
              createHttpClient: () {
                final client = HttpClient();
                client.badCertificateCallback = (_, _, _) => true;
                return client;
              },
            )
          : IOHttpClientAdapter();
    }
  }

  /// 测一个地址的延迟（毫秒）。连不上返回 null。  /// 用一个临时 Dio，不影响当前会话和 Cookie。
  static Future<int?> probe(String rawUrl) async {
    final url = normalizeBaseUrl(rawUrl);
    if (url == null) return null;
    final sw = Stopwatch()..start();
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 4),
        validateStatus: (_) => true,
      ),
    );
    try {
      final res = await dio.get<dynamic>('$url/api/health');
      if ((res.statusCode ?? 0) >= 400) return null;
      sw.stop();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  /// 清掉本地保存的会话 Cookie（「清除登录状态」用）
  Future<void> clearCookies() => _jar.deleteAll();

  /// 图片控件用的请求头（自动带会话 Cookie）
  Future<Map<String, String>> cookieHeaders() async {
    final cookies = await _jar.loadForRequest(Uri.parse('$baseUrl/'));
    if (cookies.isEmpty) return const <String, String>{};
    return <String, String>{
      'Cookie': cookies.map((c) => '${c.name}=${c.value}').join('; '),
    };
  }

  String thumbnailUrl(String comicId) =>
      '$baseUrl/api/comics/${Uri.encodeComponent(comicId)}/thumbnail';

  /// 后端返回的图片字段多是 `/api/...` 相对路径，拼成可直接请求的完整地址
  String absolute(String url) {
    if (url.isEmpty || url.startsWith('http')) return url;
    if (OfflineLibrary.instance.isLocalUri(url)) return url;
    return '$baseUrl$url';
  }

  /// 取二进制（EPUB 正文插图等）。
  ///
  /// 走 Dio 而不是 `Image.network`，一是自动带会话 Cookie，
  /// 二是能自己解码、自己 dispose，不受全局 ImageCache 淘汰影响
  /// （被淘汰后拿着的 `ui.Image` 再绘制会直接崩）。
  Future<Uint8List> fetchBytes(String url) async {
    final local = await OfflineLibrary.instance.bytesOf(url);
    if (local != null) return local;
    final res = await _dio.get<List<int>>(
      absolute(url),
      options: Options(responseType: ResponseType.bytes),
    );
    final code = res.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      throw ApiException(_kindOf(code), '图片取不回来（$code）', statusCode: code);
    }
    return Uint8List.fromList(res.data ?? const <int>[]);
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    Duration? timeout,
  }) async {
    Response<dynamic> res;
    try {
      res = await _request(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
      );
    } on DioException catch (e) {
      // 主地址连不上（换网、回家/出门）时自动换备用地址重试一次
      final retried = await _retryOnAlternate(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
        error: e,
      );
      if (retried == null) throw _mapDioException(e);
      res = retried;
    }

    final code = res.statusCode ?? 0;
    if (code >= 200 && code < 300) return res.data;
    throw ApiException(
      _kindOf(code),
      _messageFrom(res.data, code),
      statusCode: code,
    );
  }

  /// [timeout] 用于少数「后端要跑几十秒」的接口（刮削、批量任务），
  /// 不传就沿用 Dio 默认的 20 秒。
  Future<Response<dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    Duration? timeout,
  }) {
    return _dio.request<dynamic>(
      path,
      data: body,
      queryParameters: query,
      options: Options(
        method: method,
        contentType: body == null || body is FormData
            ? null
            : Headers.jsonContentType,
        receiveTimeout: timeout,
        sendTimeout: timeout,
      ),
    );
  }

  /// 连不上才回退：拿到 HTTP 状态码的一律原样抛，不做地址切换。
  Future<Response<dynamic>?> _retryOnAlternate(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    Duration? timeout,
    required DioException error,
  }) async {
    final alt = altBaseUrl;
    if (!autoFallback || alt == null || alt.isEmpty || alt == baseUrl)
      return null;
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        break;
      default:
        return null;
    }

    final previous = baseUrl;
    await switchBase(alt);
    try {
      final res = await _request(
        method,
        path,
        query: query,
        body: body,
        timeout: timeout,
      );
      onBaseSwitched?.call(baseUrl);
      return res;
    } on DioException {
      // 备用也不行，退回原地址，把原始错误抛出去
      await switchBase(previous);
      return null;
    }
  }

  ApiException _mapDioException(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return ApiException(ApiErrorKind.offline, '连接超时，检查手机和服务器是否在同一网络');
      case DioExceptionType.transformTimeout:
        return ApiException(ApiErrorKind.server, '服务器返回的数据解析超时');
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return ApiException(ApiErrorKind.offline, '连不上服务器，检查地址、端口和 WiFi');
      case DioExceptionType.badCertificate:
        return ApiException(ApiErrorKind.offline, '证书校验失败');
      case DioExceptionType.cancel:
        return ApiException(ApiErrorKind.unknown, '请求已取消');
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        return ApiException(
          _kindOf(code),
          _messageFrom(e.response?.data, code),
          statusCode: code,
        );
    }
  }

  ApiErrorKind _kindOf(int code) {
    switch (code) {
      case 401:
        return ApiErrorKind.unauthorized;
      case 403:
        return ApiErrorKind.forbidden;
      case 404:
        return ApiErrorKind.notFound;
      default:
        if (code >= 500) return ApiErrorKind.server;
        if (code >= 400) return ApiErrorKind.badRequest;
        return ApiErrorKind.unknown;
    }
  }

  String _messageFrom(Object? data, int code) {
    if (data is Map) {
      for (final key in const ['error', 'message', 'detail']) {
        final v = data[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    if (code == 401) return '登录已过期，请重新登录';
    if (code == 403) return '没有权限访问这个内容';
    if (code == 404) return '接口不存在，服务器版本可能太旧';
    if (code >= 500) return '服务器出错了（$code）';
    return '请求失败（$code）';
  }

  Future<Map<String, dynamic>> health() async {
    final data = await _send('GET', '/api/health');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 同时承担两件事：验证地址可用 + 判断当前登录状态
  Future<MeResult> me() async {
    final data = await _send('GET', '/api/auth/me');
    final map = data is Map<String, dynamic> ? data : <String, dynamic>{};
    final userJson = map['user'];
    return MeResult(
      user: userJson is Map<String, dynamic>
          ? AuthUser.fromJson(userJson)
          : null,
      needsSetup: map['needsSetup'] == true,
    );
  }

  Future<AuthUser> login(String username, String password) async {
    await _send(
      'POST',
      '/api/auth/login',
      body: <String, dynamic>{'username': username, 'password': password},
    );
    final result = await me();
    final user = result.user;
    if (user == null) {
      throw ApiException(ApiErrorKind.unauthorized, '登录成功但读取用户信息失败');
    }
    return user;
  }

  Future<void> logout() async {
    await _send('POST', '/api/auth/logout');
  }

  Future<List<LibraryInfo>> libraries() async {
    final data = await _send('GET', '/api/libraries/accessible');
    final list = data is Map ? data['libraries'] : data;
    if (list is! List) return const <LibraryInfo>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(LibraryInfo.fromJson)
        .toList(growable: false);
  }

  // ── 书库管理（P11c，admin）─────────────────────────────────────

  /// 全部书库（含停用），仅 admin。`GET /api/admin/libraries`
  Future<List<LibraryInfo>> adminLibraries() async {
    final data = await _send('GET', '/api/admin/libraries');
    final list = data is Map ? data['libraries'] : data;
    if (list is! List) return const <LibraryInfo>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(
          (m) => LibraryInfo.fromJson(<String, dynamic>{
            ...m,
            // admin 接口不回 canManage，但 admin 一定能管
            'canManage': true,
          }),
        )
        .toList(growable: false);
  }

  /// 浏览服务器目录（新建书库选路径用）。`GET /api/browse-dirs?path=`
  Future<Map<String, dynamic>> browseDirs(String path) async {
    final q = path.isEmpty ? '' : '?path=${Uri.encodeComponent(path)}';
    final data = await _send('GET', '/api/browse-dirs$q');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 新建书库。`POST /api/admin/libraries`
  ///
  /// 后端除 name/type/rootPath 外还认 layout、seriesDepth、editionMergeScope、
  /// locked、scanEnabled、defaultAccess，这里一并透传，省得建完再改一遍。
  Future<dynamic> createLibrary({
    required String name,
    required String type,
    required String rootPath,
    String? layout,
    List<String>? rootPaths,
    int? seriesDepth,
    String? editionMergeScope,
    bool? locked,
    bool? scanEnabled,
    String? defaultAccess,
  }) async {
    final body = <String, dynamic>{
      'name': name,
      'type': type,
      'rootPath': rootPath,
    };
    if (layout != null) body['layout'] = layout;
    if (rootPaths != null && rootPaths.isNotEmpty)
      body['rootPaths'] = rootPaths;
    if (seriesDepth != null) body['seriesDepth'] = seriesDepth;
    if (editionMergeScope != null) {
      body['editionMergeScope'] = editionMergeScope;
    }
    if (locked != null) body['locked'] = locked;
    if (scanEnabled != null) body['scanEnabled'] = scanEnabled;
    if (defaultAccess != null) body['defaultAccess'] = defaultAccess;
    return _send('POST', '/api/admin/libraries', body: body);
  }

  /// 更新书库（启停 / 改名 / 排序值）。`PUT /api/admin/libraries/:id`
  Future<dynamic> updateLibrary(String id, Map<String, dynamic> fields) =>
      _send(
        'PUT',
        '/api/admin/libraries/${Uri.encodeComponent(id)}',
        body: fields,
      );

  /// 删除书库。`DELETE /api/admin/libraries/:id`
  Future<dynamic> deleteLibrary(String id) =>
      _send('DELETE', '/api/admin/libraries/${Uri.encodeComponent(id)}');

  /// 保存书库顺序。`PUT /api/admin/library-order` body `{ids:[...]}`
  Future<dynamic> reorderLibraries(List<String> ids) => _send(
    'PUT',
    '/api/admin/library-order',
    body: <String, dynamic>{'ids': ids},
  );

  // ── P11b 上传到书库 ────────────────────────────────────────────

  /// 上传本地文件到书库。`POST /api/upload`（multipart/form-data）。
  ///
  /// 后端字段是 `files`（复数），不是 `file`；`libraryId` / `category` 是普通表单字段。
  /// 这里直接走 [_dio] 让 CookieManager 拦截器自动带上 `nowen_session`，
  /// 不经过 [_send]（它写死了 JSON contentType，会把 multipart 边界冲掉）。
  /// [onProgress] 的 `sent/total` 是 Dio 在请求体发送阶段的真实字节数。
  Future<UploadSummary> uploadFiles({
    required List<String> paths,
    required String libraryId,
    String category = 'comic',
    CancelToken? cancelToken,
    void Function(int sent, int total)? onProgress,
  }) async {
    final form = FormData();
    for (final path in paths) {
      form.files.add(MapEntry('files', await MultipartFile.fromFile(path)));
    }
    form.fields.add(MapEntry('libraryId', libraryId));
    form.fields.add(MapEntry('category', category));

    Response<dynamic> res;
    try {
      res = await _dio.post<dynamic>(
        '/api/upload',
        data: form,
        cancelToken: cancelToken,
        onSendProgress: onProgress,
        options: Options(
          contentType: 'multipart/form-data',
          sendTimeout: const Duration(minutes: 10),
          receiveTimeout: const Duration(minutes: 2),
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      throw _mapDioException(e);
    }

    final code = res.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      throw ApiException(
        _kindOf(code),
        _messageFrom(res.data, code),
        statusCode: code,
      );
    }
    final data = res.data;
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '上传返回格式不对');
    }
    return UploadSummary.fromJson(data);
  }

  /// 扫描书库把刚上传的文件索引入库。`POST /api/libraries/:id/scan`。
  /// 普通登录用户也能扫自己可管理的库，不必是 admin。
  Future<dynamic> scanLibrary(String libraryId) =>
      _send('POST', '/api/libraries/${Uri.encodeComponent(libraryId)}/scan');

  /// P10 阅读统计：总时长 / 总次数 / 读过多少本 + 最近会话
  Future<ReadingStats> readingStats() async {
    final data = await _send('GET', '/api/stats');
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '统计返回格式不对');
    }
    return ReadingStats.fromJson(data);
  }

  /// P10 增强统计：在总览之外还带按天 / 按月 / 连续天数 / 今日 / 本周。
  Future<EnhancedReadingStats> enhancedStats() async {
    final data = await _send('GET', '/api/stats/enhanced');
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '统计返回格式不对');
    }
    return EnhancedReadingStats.fromJson(data);
  }

  /// 年度报告：P10 的「今年」与去年同期对比用。
  Future<YearlyReadingReport> yearlyReport(int year) async {
    final data = await _send(
      'GET',
      '/api/stats/yearly',
      query: <String, dynamic>{'year': year},
    );
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '年度统计返回格式不对');
    }
    return YearlyReadingReport.fromJson(data);
  }

  /// 在线书阅读历史。后端已经去重并优先挑可用书源，这里只取数量。
  Future<List<OnlineHistoryItem>> onlineReadingHistory({
    int limit = 200,
  }) async {
    final data = await _send(
      'GET',
      '/api/reading/online-history',
      query: <String, dynamic>{'limit': limit},
    );
    final list = data is Map ? data['items'] : null;
    if (list is! List) return const <OnlineHistoryItem>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(OnlineHistoryItem.fromJson)
        .where((item) => item.id.isNotEmpty)
        .toList(growable: false);
  }

  /// P3 筛选分面：标签 / 分类 / 原作（后端叫 publishers）。
  ///
  /// 三个接口都是「全库全量表 + count」，标签可能上千条，
  /// 界面自己截断 + 提供搜索框，不要在这里做过滤。
  /// 个性化推荐。`shuffle=true` + `seed` 可换一批；`contentType` 传
  /// `comic` / `novel`（空 = 全部）。
  Future<List<RecommendationItem>> recommendations({
    int limit = 24,
    bool excludeRead = false,
    String contentType = '',
    bool shuffle = false,
    int seed = 0,
  }) async {
    final query = <String, String>{'limit': '$limit'};
    if (excludeRead) query['excludeRead'] = 'true';
    if (contentType.isNotEmpty) query['contentType'] = contentType;
    if (shuffle) {
      query['shuffle'] = 'true';
      if (seed > 0) query['seed'] = '$seed';
    }
    final data = await _send('GET', '/api/recommendations', query: query);
    final list =
        (data['recommendations'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .map(RecommendationItem.fromJson)
            .toList();
    return list;
  }

  Future<List<FacetItem>> tags() => _facets('/api/tags', 'tags', 'name');

  Future<List<FacetItem>> categories() =>
      _facets('/api/categories', 'categories', 'slug');

  Future<List<FacetItem>> publishers() =>
      _facets('/api/publishers', 'publishers', 'name');

  List<FacetItem>? _categoryCache;

  /// 详情页只拿到分类的中文名，但列表接口的 `category` 只认 slug
  /// （`custom-1796…`），直接拿名字去筛会返回 0 条。这里做一次名称反查，
  /// 分面结果缓存住，同一本书反复点不会重复请求。
  Future<String?> categorySlug(String name) async {
    _categoryCache ??= await categories();
    for (final f in _categoryCache!) {
      if (f.name == name) return f.key;
    }
    return null;
  }

  Future<List<FacetItem>> _facets(
    String path,
    String field,
    String keyField,
  ) async {
    final data = await _send('GET', path);
    final list = data is Map ? data[field] : data;
    if (list is! List) return FacetItem.empty;
    final items = list
        .whereType<Map<String, dynamic>>()
        .map((m) => FacetItem.fromJson(m, keyField: keyField))
        .where((f) => f.name.isNotEmpty)
        .toList(growable: false);
    items.sort((a, b) => b.count.compareTo(a.count));
    return items;
  }

  // ------------------------------------------------------------ P11d 词条管理

  Future<void> renameTag(String oldName, String newName) => _send(
    'PUT',
    '/api/tags/rename',
    body: <String, dynamic>{'oldName': oldName, 'newName': newName},
  );

  Future<void> deleteTag(String name) =>
      _send('DELETE', '/api/tags', body: <String, dynamic>{'name': name});

  Future<void> setTagColor(String name, String color) => _send(
    'PUT',
    '/api/tags/color',
    body: <String, dynamic>{'name': name, 'color': color},
  );

  Future<void> mergeTags(List<String> sourceNames, String targetName) => _send(
    'POST',
    '/api/tags/merge',
    body: <String, dynamic>{
      'sourceNames': sourceNames,
      'targetName': targetName,
    },
  );

  /// 繁简统一。mode 传 t2s / s2t 等；后端未启用时返回 400。
  Future<dynamic> convertTagScript(String mode) => _send(
    'POST',
    '/api/tags/convert-script',
    body: <String, dynamic>{'mode': mode},
  );

  /// 新建分类。slug 留空由后端按名字生成，返回项的 `key` 就是可用的 slug。
  Future<FacetItem> createCategory(
    String name, {
    String? slug,
    String? icon,
  }) async {
    final data = await _send(
      'POST',
      '/api/categories/create',
      body: <String, dynamic>{
        'name': name,
        if (slug != null && slug.isNotEmpty) 'slug': slug,
        if (icon != null && icon.isNotEmpty) 'icon': icon,
      },
    );
    final map = (data is Map && data['category'] is Map)
        ? Map<String, dynamic>.from(data['category'] as Map)
        : <String, dynamic>{'name': name, 'slug': ?slug};
    return FacetItem.fromJson(map, keyField: 'slug');
  }

  Future<void> updateCategory(String slug, {String? name, String? icon}) =>
      _send(
        'PUT',
        '/api/categories/${Uri.encodeComponent(slug)}',
        body: <String, dynamic>{'name': ?name, 'icon': ?icon},
      );

  Future<void> deleteCategory(String slug) =>
      _send('DELETE', '/api/categories/${Uri.encodeComponent(slug)}');

  Future<void> renamePublisher(String oldName, String newName) => _send(
    'PUT',
    '/api/publishers/rename',
    body: <String, dynamic>{'oldName': oldName, 'newName': newName},
  );

  Future<void> deletePublisher(String name) =>
      _send('DELETE', '/api/publishers', body: <String, dynamic>{'name': name});

  Future<void> mergePublishers(List<String> sourceNames, String targetName) =>
      _send(
        'POST',
        '/api/publishers/merge',
        body: <String, dynamic>{
          'sourceNames': sourceNames,
          'targetName': targetName,
        },
      );

  /// 标签由书的元数据生成，没有独立的 create 接口：给一本书挂上即创建。
  Future<void> addComicTags(String comicId, List<String> names) => _send(
    'POST',
    '/api/comics/${Uri.encodeComponent(comicId)}/tags',
    body: <String, dynamic>{'tags': names},
  );

  /// 原作同理，写在 Comic.publisher 上。
  Future<void> setComicPublisher(String comicId, String publisher) => _send(
    'PUT',
    '/api/comics/${Uri.encodeComponent(comicId)}/metadata',
    body: <String, dynamic>{'publisher': publisher},
  );

  // ------------------------------------------------------------ P6b 编辑元数据

  /// 字段级更新单本元数据。只传发生变化的字段，后端按传入键合并。
  /// 后端 `UpdateMetadata` 会强制把 metadataSource 标成 manual 并记同步日志。
  Future<void> updateComicMetadata(
    String comicId, {
    String? title,
    String? author,
    String? publisher,
    int? year,
    String? description,
    String? language,
    String? genre,
  }) => _send(
    'PUT',
    '/api/comics/${Uri.encodeComponent(comicId)}/metadata',
    body: <String, dynamic>{
      'title': ?title,
      'author': ?author,
      'publisher': ?publisher,
      'year': ?year,
      'description': ?description,
      'language': ?language,
      'genre': ?genre,
    },
  );

  /// 修改本地漫画/小说在磁盘上的文件名（服务端会同时迁移数据库身份）。
  ///
  /// 只传文件名本体：文件漫画必须保留原扩展名，图片文件夹传整个目录名。
  /// 成功后漫画 ID 会变化，进度/书签/标签/分享等由服务端事务迁移。
  Future<ComicRenameResult> renameComicFile(
    String comicId,
    String filename,
  ) async {
    final data = await _send(
      'POST',
      '/api/comics/${Uri.encodeComponent(comicId)}/rename-file',
      body: <String, dynamic>{'filename': filename},
    );
    final raw = data is Map ? data : null;
    if (raw == null) {
      throw ApiException(ApiErrorKind.server, '改名返回格式不对');
    }
    return ComicRenameResult.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 把单本漫画/小说转移到目标书库（物理移动文件 + 迁移数据库身份）。
  /// 转移后 ID 会变化，进度/书签/标签/分享/偏好由服务端事务迁移。
  /// 冲突策略 fail（默认）/ rename。系列内单卷会被后端拒绝（需整部系列转移）。
  Future<ComicMoveResult> moveComicToLibrary(
    String comicId,
    String targetLibraryId, {
    String conflictStrategy = 'fail',
  }) async {
    final data = await _send(
      'POST',
      '/api/comics/${Uri.encodeComponent(comicId)}/move-to-library',
      body: <String, dynamic>{
        'targetLibraryId': targetLibraryId,
        'conflictStrategy': conflictStrategy,
      },
    );
    final raw = data is Map ? data : null;
    if (raw == null) {
      throw ApiException(ApiErrorKind.server, '转移书库返回格式不对');
    }
    return ComicMoveResult.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 批量转移书库。整批原子：任一项失败全部回滚。
  /// comicIds 可含书架系列虚拟 ID `series-xxx`，后端自动展开为全部卷。
  /// 冲突策略 fail / skip / rename。
  Future<BatchMoveResult> moveComicsToLibrary(
    List<String> comicIds,
    String targetLibraryId, {
    String conflictStrategy = 'fail',
  }) async {
    final data = await _send(
      'POST',
      '/api/comics/move-to-library',
      body: <String, dynamic>{
        'comicIds': comicIds,
        'targetLibraryId': targetLibraryId,
        'conflictStrategy': conflictStrategy,
      },
    );
    final raw = data is Map ? data : null;
    if (raw == null) {
      throw ApiException(ApiErrorKind.server, '批量转移返回格式不对');
    }
    return BatchMoveResult.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 整部系列转移书库（全部卷 + 系列记录同一事务）。seriesId 不变，各卷 ID 变化。
  Future<SeriesMoveResult> moveSeriesToLibrary(
    String seriesId,
    String targetLibraryId,
  ) async {
    final data = await _send(
      'POST',
      '/api/series/${Uri.encodeComponent(seriesId)}/move-to-library',
      body: <String, dynamic>{'targetLibraryId': targetLibraryId},
    );
    final raw = data is Map ? data : null;
    if (raw == null) {
      throw ApiException(ApiErrorKind.server, '系列转移返回格式不对');
    }
    return SeriesMoveResult.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 把库里的元数据反向写回原文件（cbz 的 ComicInfo.xml / epub 的 OPF）。
  Future<dynamic> writeMetadataBack(String comicId) => _send(
    'POST',
    '/api/comics/${Uri.encodeComponent(comicId)}/metadata/write-back',
  );

  /// 移除单本的一个标签（标签不存在于全局表时不影响其它书）。
  Future<void> removeComicTag(String comicId, String tag) => _send(
    'DELETE',
    '/api/comics/${Uri.encodeComponent(comicId)}/tags',
    body: <String, dynamic>{'tag': tag},
  );

  /// 分类按 slug 关联；分类名要先经 [categorySlug] 反查。
  Future<void> setComicCategories(String comicId, List<String> slugs) => _send(
    'PUT',
    '/api/comics/${Uri.encodeComponent(comicId)}/categories',
    body: <String, dynamic>{'categorySlugs': slugs},
  );

  /// 给单本追加分类（同样是 slug，且分类必须已存在）。
  Future<void> addComicCategories(String comicId, List<String> slugs) => _send(
    'POST',
    '/api/comics/${Uri.encodeComponent(comicId)}/categories',
    body: <String, dynamic>{'categorySlugs': slugs},
  );

  /// 从单本移除一个分类。
  Future<void> removeComicCategory(String comicId, String slug) => _send(
    'DELETE',
    '/api/comics/${Uri.encodeComponent(comicId)}/categories',
    body: <String, dynamic>{'categorySlug': slug},
  );

  /// 批量删除。`comicIds` 里可以是单本 id，也可以是系列折叠卡的 `series-xxx`，
  /// 后端会把系列展开成全部卷。返回真正删掉的条数。
  /// `deleteFiles` 打开时连磁盘文件一起删，不可恢复。
  Future<int> batchDelete(
    List<String> comicIds, {
    bool deleteFiles = false,
  }) async {
    final data = await _send(
      'POST',
      '/api/comics/batch',
      body: <String, dynamic>{
        'action': 'delete',
        'comicIds': comicIds,
        'deleteFiles': deleteFiles,
      },
    );
    final map = data is Map ? data : const <String, dynamic>{};
    return (map['deletedCount'] as num?)?.toInt() ?? comicIds.length;
  }

  /// 批量收藏 / 取消收藏，系列卡会被展开到全部卷。
  Future<void> batchFavorite(List<String> comicIds, bool favorite) => _send(
    'POST',
    '/api/comics/batch',
    body: <String, dynamic>{
      'action': favorite ? 'favorite' : 'unfavorite',
      'comicIds': comicIds,
    },
  );

  // ------------------------------------------------------------ 刮削（P13）

  /// 可用的刮削数据源，后端返回 `{providers: [{id, displayName, contentType, enabled, adult}]}`。
  /// 这个接口挂在 admin + scraper 双中间件下，非管理员会 403。
  Future<List<Map<String, dynamic>>> metadataProviders() async {
    final data = await _send('GET', '/api/metadata/providers');
    final list = data is Map ? data['providers'] : null;
    if (list is! List) return const <Map<String, dynamic>>[];
    return list.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  /// 在线搜元数据，返回按匹配度排好序的结果（每项平铺 ComicMetadata + `score`）。
  /// [proxy] 为 true 时这一次请求临时走站点已保存的代理地址。
  ///
  /// 多源并发时 Bangumi 一家就可能要 10 秒以上，所以这里单独放宽到 150 秒，
  /// 不然默认的 20 秒会在慢源上直接报「连接超时」。
  Future<List<Map<String, dynamic>>> searchMetadata(
    String query, {
    List<String> sources = const <String>[],
    bool proxy = false,
    String contentType = '',
  }) async {
    final data = await _send(
      'POST',
      '/api/metadata/search',
      body: <String, dynamic>{
        'query': query,
        'sources': sources,
        'proxy': proxy,
        if (contentType.isNotEmpty) 'contentType': contentType,
      },
      timeout: const Duration(seconds: 150),
    );
    final list = data is Map ? data['results'] : null;
    if (list is! List) return const <Map<String, dynamic>>[];
    return list.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  /// 把一条刮削结果写到书上。[fields] 为空表示全写，否则只写列出的字段。
  Future<void> applyMetadata(
    String comicId,
    Map<String, dynamic> metadata, {
    List<String> fields = const <String>[],
    bool overwrite = true,
    bool skipCover = true,
  }) => _send(
    'POST',
    '/api/metadata/apply',
    body: <String, dynamic>{
      'comicId': comicId,
      'metadata': metadata,
      'fields': fields,
      'overwrite': overwrite,
      'skipCover': skipCover,
    },
  );

  /// 在线搜索系列元数据（`POST /api/series/:id/scrape-metadata`）。
  /// 后端按系列内容的实际类型（漫画 / 小说）自行筛选数据源，要求管理员且已开启刮削。
  /// 和单本搜索一样给足 150 秒，慢源（Bangumi 等）别被默认 20 秒掐断。
  Future<List<Map<String, dynamic>>> searchSeriesMetadata(
    String seriesId,
    String query, {
    List<String> sources = const <String>[],
    String lang = 'zh',
  }) async {
    final data = await _send(
      'POST',
      '/api/series/${Uri.encodeComponent(seriesId)}/scrape-metadata',
      body: <String, dynamic>{'query': query, 'sources': sources, 'lang': lang},
      timeout: const Duration(seconds: 150),
    );
    final list = data is Map ? data['results'] : null;
    if (list is! List) return const <Map<String, dynamic>>[];
    return list.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  /// 把一条刮削结果写到系列上（`POST /api/series/:id/apply-metadata`）。
  /// [fields] 为空表示全写，否则只写列出的字段；[syncTags] 同步标签到全部卷，
  /// [syncToVolumes] 把已勾选的元数据字段同步到全部卷（[syncRating] 一并同步评分）。
  Future<Map<String, dynamic>> applySeriesMetadata(
    String seriesId,
    Map<String, dynamic> metadata, {
    List<String> fields = const <String>[],
    bool overwrite = true,
    bool syncTags = false,
    bool syncToVolumes = false,
    bool syncRating = false,
  }) async {
    final data = await _send(
      'POST',
      '/api/series/${Uri.encodeComponent(seriesId)}/apply-metadata',
      body: <String, dynamic>{
        'metadata': metadata,
        'fields': fields,
        'overwrite': overwrite,
        'syncTags': syncTags,
        'syncToVolumes': syncToVolumes,
        'syncRating': syncRating,
      },
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 站点设置。刮削开关、代理地址与开关都在这里。
  Future<Map<String, dynamic>> siteSettings() async {
    final data = await _send('GET', '/api/site-settings');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 局部更新站点设置，只传要改的键（后端按指针字段合并）。
  Future<void> updateSiteSettings(Map<String, dynamic> body) =>
      _send('PUT', '/api/site-settings', body: body);

  /// 上传站点图标 `POST /api/site-settings/icon`（multipart，字段名 file）。
  /// 后端只收 PNG / JPG / JPEG / WebP，且 ≤ 2MB，和网页端保持一致。
  /// 走 [_dio] 让 CookieManager 自动带会话，不能经过 [_send] 的 JSON contentType。
  Future<void> uploadSiteIcon(String path) async {
    final form = FormData();
    form.files.add(MapEntry('file', await MultipartFile.fromFile(path)));
    Response<dynamic> res;
    try {
      res = await _dio.post<dynamic>(
        '/api/site-settings/icon',
        data: form,
        options: Options(
          contentType: 'multipart/form-data',
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
    } on DioException catch (e) {
      throw _mapDioException(e);
    }
    final code = res.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      throw ApiException(
        _kindOf(code),
        _messageFrom(res.data, code),
        statusCode: code,
      );
    }
  }

  /// 删除站点图标 `DELETE /api/site-settings/icon`。
  Future<void> deleteSiteIcon() => _send('DELETE', '/api/site-settings/icon');

  // ------------------------------------------------------------ 在线书源（P5）

  /// 当前启用中的书源实例。`GET /api/sources` 只返回 enabled 的，所以这里
  /// 拿到的就是「这次搜索会问到多少个源」。
  Future<List<SourceInstance>> sourceInstances() async {
    final data = await _send('GET', '/api/sources');
    final list = data is Map ? data['instances'] : null;
    if (list is! List) return const <SourceInstance>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(SourceInstance.fromJson)
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 跨源聚合搜索（SSE 流式）。
  ///
  /// 用流式而不是 `GET /api/sources/search`：38 个源里有几个要十几秒才回，
  /// 一次性接口得等到最慢的那个，界面会一直白着；流式则是谁先答谁先上屏，
  /// 顺便还能显示「正在搜索 N 个源」的进度。
  ///
  /// [onGroup] 每命中一本书回调一次（后端已把同作品跨源合并），
  /// [onFailure] 报一个答不上来的源。取消用 [cancelToken]。
  Future<void> onlineSearchStream(
    String query, {
    void Function(OnlineGroup group)? onGroup,
    void Function(String instanceId, String source, String message)? onFailure,
    CancelToken? cancelToken,
  }) async {
    final Response<ResponseBody> res;
    try {
      res = await _dio.get<ResponseBody>(
        '/api/sources/search/stream',
        queryParameters: <String, dynamic>{'q': query, 'page': 1},
        options: Options(
          responseType: ResponseType.stream,
          headers: const <String, String>{'Accept': 'text/event-stream'},
          // 冷门书名要等源站慢慢回，别用全局那 20 秒
          receiveTimeout: const Duration(seconds: 120),
        ),
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      throw _mapDioException(e);
    }

    final code = res.statusCode ?? 0;
    final body = res.data;
    if (code < 200 || code >= 300) {
      throw ApiException(_kindOf(code), '在线搜索失败（$code）', statusCode: code);
    }
    if (body == null) return;

    var event = '';
    final data = StringBuffer();
    try {
      await for (final line
          in body.stream
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (line.isNotEmpty) {
          if (line.startsWith('event:')) {
            event = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            data.write(line.substring(5).trimLeft());
          }
          continue;
        }
        // 空行 = 一个事件结束
        final payload = data.toString();
        data.clear();
        if (payload.isEmpty) {
          event = '';
          continue;
        }
        try {
          final decoded = jsonDecode(payload);
          if (decoded is Map<String, dynamic>) {
            if (event == 'group') {
              onGroup?.call(OnlineGroup.fromJson(decoded));
            } else if (event == 'failure') {
              onFailure?.call(
                (decoded['instanceId'] as String?)?.trim() ?? '',
                (decoded['instanceName'] as String?)?.trim() ?? '未知书源',
                (decoded['message'] as String?)?.trim() ?? '',
              );
            }
          }
        } catch (_) {
          // 单条坏 JSON 不该打断整个流
        }
        event = '';
      }
    } on DioException catch (e) {
      if (!CancelToken.isCancel(e)) rethrow;
    }
  }

  /// 在线书架里已加入多少本（P5 入口卡用）
  Future<int> onlineLibraryCount() async {
    final data = await _send('GET', '/api/sources/library/count');
    return data is Map ? (_asIntLocal(data['count']) ?? 0) : 0;
  }

  /// 加入 / 移出在线书架。
  ///
  /// 后端会顺手把书名、简介、目录缓存一份，所以要把列表页已经知道的字段带上，
  /// 免得它再去站点抓一遍。返回 `warning`（抓详情失败时的提示），成功为空串。
  Future<String> setOnlineLibrary(
    String virtualId, {
    required bool inLibrary,
    OnlineBook? book,
  }) async {
    final data = await _send(
      'PUT',
      '/api/sources/library/$virtualId',
      body: <String, dynamic>{
        'inLibrary': inLibrary,
        if (book != null) ...<String, dynamic>{
          'title': book.title,
          'author': book.author,
          'description': book.description,
          'coverUrl': book.coverUrl,
          'type': book.type,
        },
      },
    );
    if (data is Map) {
      final warning = data['warning'];
      if (warning is String) return warning;
    }
    return '';
  }

  /// 在线书缓存状态：已缓存章数 + 当前后台任务进度。
  /// 返回 (cachedCount, job)；没发起过任务时 job 为 null。
  Future<(int, OnlineCacheJob?)> onlineCacheStatus(String virtualId) async {
    final data = await _send(
      'GET',
      '/api/sources/chapters/cache/${Uri.encodeComponent(virtualId)}',
    );
    if (data is! Map) return (0, null);
    final count = _asIntLocal(data['cachedCount']) ?? 0;
    final jobRaw = data['job'];
    final job = jobRaw is Map
        ? OnlineCacheJob.fromJson(jobRaw.cast<String, dynamic>())
        : null;
    return (count, job);
  }

  /// 发起「缓存全本」后台任务，返回任务进度。
  Future<OnlineCacheJob> startOnlineCacheAll(String virtualId) async {
    final data = await _send(
      'POST',
      '/api/sources/chapters/cache/${Uri.encodeComponent(virtualId)}',
      body: <String, dynamic>{'mode': 'all'},
    );
    final job = data is Map ? data['job'] : null;
    return job is Map
        ? OnlineCacheJob.fromJson(job.cast<String, dynamic>())
        : const OnlineCacheJob();
  }

  /// 取消缓存任务（不删已缓存章节）。
  Future<void> cancelOnlineCache(String virtualId) async {
    await _send(
      'DELETE',
      '/api/sources/chapters/cache/${Uri.encodeComponent(virtualId)}',
    );
  }

  /// 发起「导出到书库」：把在线书的缓存章节合并成 TXT/EPUB 写入目标书库再扫描入库。
  /// 写文件是管理动作，后端会对目标书库校验 manage 权限。
  Future<OnlineImportJob> startOnlineImport(
    String virtualId, {
    required String libraryId,
    required String format,
  }) async {
    final data = await _send(
      'POST',
      '/api/sources/import/${Uri.encodeComponent(virtualId)}',
      body: <String, dynamic>{'libraryId': libraryId, 'format': format},
    );
    final job = data is Map ? data['job'] : null;
    return job is Map
        ? OnlineImportJob.fromJson(job.cast<String, dynamic>())
        : const OnlineImportJob();
  }

  /// 导出到书库的任务进度；没发起过返回 null。
  Future<OnlineImportJob?> onlineImportStatus(String virtualId) async {
    final data = await _send(
      'GET',
      '/api/sources/import/${Uri.encodeComponent(virtualId)}',
    );
    final job = data is Map ? data['job'] : null;
    return job is Map
        ? OnlineImportJob.fromJson(job.cast<String, dynamic>())
        : null;
  }

  /// 取消导出到书库任务。
  Future<void> cancelOnlineImport(String virtualId) async {
    await _send(
      'DELETE',
      '/api/sources/import/${Uri.encodeComponent(virtualId)}',
    );
  }

  /// 换源候选：按响应速度排好序，最快的在前
  Future<List<OnlineHit>> onlineAlternatives(String virtualId) async {
    final data = await _send(
      'GET',
      '/api/sources/alternatives/$virtualId',
      query: <String, dynamic>{'limit': 10},
    );
    final list = data is Map ? data['alternatives'] : null;
    if (list is! List) return const <OnlineHit>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(OnlineHit.fromJson)
        .toList(growable: false);
  }

  /// 在线封面走服务端代理：源站图片基本都校验 Referer，直连必 403。
  String onlineCoverUrl(
    String instanceId,
    String rawUrl, {
    String referer = '',
  }) {
    if (rawUrl.isEmpty) return '';
    final buf = StringBuffer('$baseUrl/api/sources/instances/$instanceId/image')
      ..write('?url=${Uri.encodeQueryComponent(rawUrl)}');
    if (referer.isNotEmpty)
      buf.write('&referer=${Uri.encodeQueryComponent(referer)}');
    return buf.toString();
  }

  // ------------------------------------------------------------ 书源管理（admin）

  /// 全部书源实例（含停用），管理页用。`/api/sources` 只给启用的。
  Future<List<SourceInstance>> allSourceInstances() async {
    final data = await _send('GET', '/api/sources/instances');
    final list = data is Map ? data['instances'] : null;
    if (list is! List) return const <SourceInstance>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(SourceInstance.fromJson)
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 书源分组（含每组启用数 / 总数 / 停用数）。
  Future<List<SourceGroupInfo>> sourceGroups() async {
    final data = await _send('GET', '/api/sources/groups');
    final list = data is Map ? data['groups'] : null;
    if (list is! List) return const <SourceGroupInfo>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(SourceGroupInfo.fromJson)
        .toList(growable: false);
  }

  /// 启停单个书源。
  Future<void> setSourceEnabled(String id, bool enabled) async {
    await _send(
      'PUT',
      '/api/sources/instances/${Uri.encodeComponent(id)}/enabled',
      body: <String, dynamic>{'enabled': enabled},
    );
  }

  /// 改书源分组。
  Future<void> setSourceGroup(String id, String group) async {
    await _send(
      'PUT',
      '/api/sources/instances/${Uri.encodeComponent(id)}/group',
      body: <String, dynamic>{'group': group},
    );
  }

  /// 删除书源。
  Future<void> deleteSource(String id) async {
    await _send('DELETE', '/api/sources/instances/${Uri.encodeComponent(id)}');
  }

  /// 导入书源：粘贴 legado JSON（数组）。返回导入条数等结果。
  Future<Map<String, dynamic>> importSourcesText(String text) async {
    final data = await _send(
      'POST',
      '/api/sources/import',
      body: <String, dynamic>{'content': text, 'withGroup': true},
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 校验单个书源。
  Future<Map<String, dynamic>> verifySource(String id) async {
    final data = await _send(
      'POST',
      '/api/sources/instances/${Uri.encodeComponent(id)}/verify',
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 书源健康列表（搜索失败次数 / 最后错误）。
  Future<List<SourceInstance>> sourceHealth() async {
    final data = await _send('GET', '/api/sources/health');
    final list = data is Map ? data['health'] : null;
    if (list is! List) return const <SourceInstance>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map((h) {
          return SourceInstance(
            id: '${h['instanceId'] ?? ''}',
            name: '${h['name'] ?? ''}',
            group: '${h['group'] ?? ''}',
            enabled: h['enabled'] != false,
            adult: false,
            capabilities: const <String>[],
            failures: _intOf(h['consecutiveFailures']) ?? 0,
            lastError: '${h['lastError'] ?? ''}',
          );
        })
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 缓存统计：contents/details/images/manifests 各 {bytes, entries}。
  Future<Map<String, dynamic>> sourceCacheStats() async {
    final data = await _send('GET', '/api/sources/cache/stats');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// 清空在线缓存。
  Future<void> clearSourceCache() async {
    await _send('DELETE', '/api/sources/cache');
  }

  // ------------------------------------------------------------ 发现页

  /// 某个书源支持的发现分类（`ruleExplore`），不支持的源会返回 error。
  Future<List<ExploreCategory>> exploreCategories(String instanceId) async {
    try {
      final data = await _send(
        'GET',
        '/api/sources/instances/${Uri.encodeComponent(instanceId)}/explore',
      );
      final list = data is Map ? data['categories'] : null;
      if (list is! List) return const <ExploreCategory>[];
      return list
          .whereType<Map<String, dynamic>>()
          .map(ExploreCategory.fromJson)
          .toList(growable: false);
    } on ApiException {
      return const <ExploreCategory>[];
    }
  }

  /// 发现分类榜单（第 index 个分类，分页）。
  Future<List<OnlineBook>> exploreBooks(
    String instanceId,
    int index, {
    int page = 1,
  }) async {
    final data = await _send(
      'GET',
      '/api/sources/instances/${Uri.encodeComponent(instanceId)}/explore/$index',
      query: <String, dynamic>{'page': page},
    );
    final list = data is Map ? data['books'] : null;
    if (list is! List) return const <OnlineBook>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(OnlineBook.fromJson)
        .toList(growable: false);
  }

  /// 合集列表（后端 `/api/groups`）。
  ///
  /// 注意这不是「系列」：系列走 [seriesList]（`/api/series`，按目录自动聚合）；
  /// 合集是网页端手动建的书单，能混装漫画 / 小说 / 系列，两者互不相干。
  ///
  /// [contentType] 传 `comic` / `novel` 可按类型筛，空串表示全部。
  /// 后端这个接口不分页，一次返回全部。
  Future<List<ComicGroup>> groups({String contentType = ''}) async {
    final data = await _send(
      'GET',
      '/api/groups',
      query: contentType.isEmpty
          ? null
          : <String, dynamic>{'contentType': contentType},
    );
    final map = data is Map ? data : <String, dynamic>{};
    final raw = map['groups'] ?? const <dynamic>[];
    if (raw is! List) return const <ComicGroup>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ComicGroup.fromJson)
        .where((g) => g.id > 0)
        .toList(growable: false);
  }

  /// 合集详情：合集信息 + 里面的单本（`comics`）+ 里面的系列（`seriesList`）
  Future<ComicGroupDetail> groupDetail(int id) async {
    final data = await _send('GET', '/api/groups/$id');
    final map = data is Map<String, dynamic> ? data : <String, dynamic>{};
    return ComicGroupDetail.fromJson(map);
  }

  /// P15 系列列表。后端 `page` 从 1 开始，`pageSize` 上限 200。
  Future<SeriesPage> seriesList({
    int page = 1,
    int pageSize = 24,
    String search = '',
    List<String> libraryIds = const <String>[],
  }) async {
    final query = <String, dynamic>{'page': page, 'pageSize': pageSize};
    if (search.trim().isNotEmpty) query['search'] = search.trim();
    if (libraryIds.isNotEmpty) query['libraryIds'] = libraryIds.join(',');

    final data = await _send('GET', '/api/series', query: query);
    final map = data is Map ? data : <String, dynamic>{};
    final raw = map['series'] ?? const <dynamic>[];
    final items = raw is List
        ? raw
              .whereType<Map<String, dynamic>>()
              .map(SeriesSummary.fromJson)
              .toList(growable: false)
        : const <SeriesSummary>[];
    final total = _intOf(map['total']) ?? items.length;
    return SeriesPage(
      items: items,
      total: total,
      page: page,
      hasMore: items.isNotEmpty && page * pageSize < total,
    );
  }

  /// P15 系列详情：系列信息 + 全部卷（后端已按卷序排好，客户端再兜一层）
  Future<SeriesDetail> seriesDetail(String id) async {
    final data = await _send('GET', '/api/series/${Uri.encodeComponent(id)}');
    final map = data is Map<String, dynamic> ? data : <String, dynamic>{};
    return SeriesDetail.fromJson(map);
  }

  /// 保存系列分类（整组覆盖）。`categorySlugs` 是完整的 slug 列表。
  Future<void> setSeriesCategories(
    String seriesId,
    List<String> categorySlugs,
  ) => _send(
    'PUT',
    '/api/series/${Uri.encodeComponent(seriesId)}/categories',
    body: <String, dynamic>{'categorySlugs': categorySlugs},
  );

  /// 保存系列标签（整组覆盖）。
  Future<void> setSeriesTags(String seriesId, List<String> tags) => _send(
    'PUT',
    '/api/series/${Uri.encodeComponent(seriesId)}/tags',
    body: <String, dynamic>{'tags': tags},
  );

  /// 反查「这本书属于哪个系列、在系列里排第几卷」（P8 工具栏的上一话/下一话）。
  ///
  /// 后端单本详情**没有 seriesId**，只能客户端反查：
  /// 1. 拿这本书的 `relativePath`（形如 `目录/子目录/文件.cbz`）
  /// 2. 拉系列列表，用系列的 `rootRelativePath` 做目录前缀匹配定位所属系列
  /// 3. 拉系列详情拿到按 `sortIndex` 排好的卷列表，定位当前卷下标
  ///
  /// 单本漫画（不在任何系列里）返回 [SeriesNav.empty]。
  Future<SeriesNav> seriesNavOf(String comicId, {String? relativePath}) async {
    try {
      // 优先用调用方已知的路径，省掉一次详情请求
      var path = relativePath ?? '';
      if (path.isEmpty) {
        final detail = await _send(
          'GET',
          '/api/comics/${Uri.encodeComponent(comicId)}',
        );
        if (detail is Map) path = '${detail['relativePath'] ?? ''}';
      }
      if (path.isEmpty) return SeriesNav.empty;

      // 目录前缀匹配：书的路径以系列的 rootRelativePath 开头
      final hit = await _findSeriesByPath(path);
      if (hit == null) return SeriesNav.empty;

      final detail = await seriesDetail(hit.id);
      final volumes = detail.volumes;
      var index = -1;
      for (var i = 0; i < volumes.length; i++) {
        if (volumes[i].comic.id == comicId) {
          index = i;
          break;
        }
      }
      return SeriesNav(
        seriesId: hit.id,
        seriesTitle: hit.title,
        volumes: volumes,
        currentIndex: index,
      );
    } on ApiException {
      // 反查失败不该影响阅读，退化成单本模式
      return SeriesNav.empty;
    }
  }

  /// 按目录路径找系列：用 `rootRelativePath` 做前缀匹配。
  ///
  /// 后端上限 pageSize=200，系列上万条时顺序翻页可能要 40~50 页（每页 ~0.6s，
  /// 中文标题按拼音排在后面，实测「校花的双面生活」要翻到 40 页以后）。
  /// 先试快速路径：系列标题通常就是顶层目录名，用 `search` 直接命中；
  /// 搜不到再回退分页扫描（最多 50 页，5 页一批并发）。
  Future<SeriesSummary?> _findSeriesByPath(String path) async {
    SeriesSummary? match(SeriesPage list) {
      for (final s in list.items) {
        final root = s.rootRelativePath;
        if (root.isEmpty) continue;
        if (path == root || path.startsWith('$root/')) return s;
      }
      return null;
    }

    final seg = path.split('/').first;
    if (seg.isNotEmpty) {
      try {
        final hit = match(
          await seriesList(page: 1, pageSize: 200, search: seg),
        );
        if (hit != null) return hit;
      } catch (_) {
        // 搜索失败不影响，继续走分页扫描
      }
    }

    const pageSize = 200;
    const maxPages = 50;
    const concurrency = 5;
    final first = await seriesList(page: 1, pageSize: pageSize);
    final firstHit = match(first);
    if (firstHit != null) return firstHit;
    if (!first.hasMore) return null;
    final totalPages = ((first.total + pageSize - 1) ~/ pageSize).clamp(
      1,
      maxPages,
    );
    var next = 2;
    while (next <= totalPages) {
      final batch = <Future<SeriesPage>>[
        for (var p = next; p < next + concurrency && p <= totalPages; p++)
          seriesList(page: p, pageSize: pageSize),
      ];
      next += batch.length;
      final lists = await Future.wait(batch);
      for (final list in lists) {
        final hit = match(list);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  /// 书架列表。后端 page 从 1 开始（offset = (page-1) * pageSize）。
  /// 书库「目录分类」导航（`GET /api/libraries/:id/directories`）。
  ///
  /// 后端把书库前 `seriesDepth - 1` 层目录当虚拟分类返回，带精确作品数和
  /// 代表封面；`parent` 传上一级的 `path` 往下钻。不创建任何分类记录。
  Future<LibraryDirectoryPage> libraryDirectories(
    String libraryId, {
    String parent = '',
    int page = 1,
    int pageSize = 200,
    String q = '',
    String sort = 'name',
  }) async {
    final query = <String, dynamic>{'page': page, 'pageSize': pageSize};
    if (parent.isNotEmpty) query['parent'] = parent;
    if (q.trim().isNotEmpty) query['q'] = q.trim();
    if (sort != 'name') query['sort'] = sort;
    final data = await _send(
      'GET',
      '/api/libraries/${Uri.encodeComponent(libraryId)}/directories',
      query: query,
    );
    final map = data is Map<String, dynamic> ? data : <String, dynamic>{};
    return LibraryDirectoryPage.fromJson(map);
  }

  Future<ComicPage> comics({
    int page = 1,
    int pageSize = 24,
    String search = '',
    ComicFilter filter = const ComicFilter(),
    bool seriesView = false,

    /// 覆盖筛选器算出的 contentType。书架的「在线小说」是一个虚拟书库，
    /// 不走 libraryIds，而是直接按 `contentType=online` 列出已加入的在线书。
    String? contentTypeOverride,

    /// 目录分类下钻到最底层后，按书库相对目录列书。
    /// 后端要求此时 `libraryIds` 只能有一个书库。
    String? directoryPath,
  }) async {
    final query = <String, dynamic>{
      'page': page,
      'pageSize': pageSize,
      'sortBy': filter.sort.field,
      'sortOrder': filter.sort.order,
    };
    if (search.trim().isNotEmpty) query['search'] = search.trim();
    final kind = contentTypeOverride ?? filter.contentType;
    if (kind != null) query['contentType'] = kind;
    if (filter.favoritesOnly) query['favorites'] = 'true';
    if (filter.status != null) query['readingStatus'] = filter.status!.value;
    // 详情页点标签/分类/作者跳过来的收窄条件，后端原生支持
    // 多选标签：后端 `tags=a,b` 是「全部命中」（AND）语义，名字里有逗号的情况极少
    if (filter.tags.isNotEmpty) query['tags'] = filter.tags.join(',');
    if (filter.category != null) query['category'] = filter.category;
    if (filter.author != null) query['author'] = filter.author;
    if (filter.publisher != null) query['publisher'] = filter.publisher;
    // P2 书库筛选：后端收逗号分隔的 id 列表
    if (filter.libraryIds.isNotEmpty)
      query['libraryIds'] = filter.libraryIds.join(',');
    // 书架走「按系列折叠」：同系列合成一条，id 形如 `series-ser_xxx`，pageCount 变成卷数
    if (seriesView) query['seriesView'] = 'true';
    if (directoryPath != null && directoryPath.trim().isNotEmpty) {
      query['directoryPath'] = directoryPath.trim();
    }

    final data = await _send('GET', '/api/comics', query: query);
    final map = data is Map ? data : <String, dynamic>{};
    // 兼容返回裸数组的老版本
    if (data is List) {
      final items = data
          .whereType<Map<String, dynamic>>()
          .map(ComicBrief.fromJson)
          .toList(growable: false);
      return ComicPage(
        items: items,
        total: items.length,
        page: page,
        hasMore: false,
      );
    }

    final raw =
        map['comics'] ?? map['items'] ?? map['items'] ?? const <dynamic>[];
    final items = raw is List
        ? raw
              .whereType<Map<String, dynamic>>()
              .map(ComicBrief.fromJson)
              .toList(growable: false)
        : const <ComicBrief>[];
    final total = _intOf(map['total']) ?? items.length;
    final hasMoreField = map['hasMore'];
    final nextCursor = map['nextCursor'];
    return ComicPage(
      items: items,
      total: total,
      page: _intOf(map['page']) ?? page,
      hasMore: hasMoreField is bool
          ? hasMoreField
          : items.isNotEmpty && page * pageSize < total,
      nextCursor: nextCursor is String && nextCursor.isNotEmpty
          ? nextCursor
          : null,
    );
  }

  Future<ComicDetail> comic(String id) async {
    final data = await _send('GET', '/api/comics/${Uri.encodeComponent(id)}');
    final map = data is Map<String, dynamic> ? data : <String, dynamic>{};
    return ComicDetail.fromJson(map);
  }

  /// 返回切换后的收藏状态
  Future<bool> toggleFavorite(String id) async {
    final data = await _send(
      'PUT',
      '/api/comics/${Uri.encodeComponent(id)}/favorite',
    );
    final map = data is Map ? data : const <String, dynamic>{};
    return map['isFavorite'] == true;
  }

  /// 系列收藏：后端把新状态批量写到该系列的全部卷（任一卷已收藏 => 全部取消），
  /// 返回切换后的状态和受影响的卷数。系列在书架上是折叠条目（`series-xxx`），
  /// 不能走单本的 [toggleFavorite]。
  Future<({bool favorite, int count})> toggleSeriesFavorite(
    String seriesId,
  ) async {
    final data = await _send(
      'PUT',
      '/api/series/${Uri.encodeComponent(seriesId)}/favorite',
    );
    final map = data is Map ? data : const <String, dynamic>{};
    return (
      favorite: map['isFavorite'] == true,
      count: (map['count'] as num?)?.toInt() ?? 0,
    );
  }

  /// 标记阅读状态：want / reading / finished / shelved / ''（清空）
  Future<void> setReadingStatus(String id, String status) async {
    await _send(
      'PUT',
      '/api/comics/${Uri.encodeComponent(id)}/reading-status',
      body: <String, dynamic>{'status': status},
    );
  }

  /// 阅读进度回写。positionRatio 是跨格式通用的字段：
  /// 漫画按页码算，小说按章节算，服务端只存比例。
  Future<void> updateProgress(
    String id, {
    required int page,
    int? totalPages,
    double? positionRatio,
  }) async {
    await _send(
      'PUT',
      '/api/comics/${Uri.encodeComponent(id)}/progress',
      body: <String, dynamic>{
        'page': page,
        if (totalPages != null && totalPages > 0) 'totalPages': totalPages,
        if (positionRatio != null)
          'positionRatio': positionRatio.clamp(0.0, 1.0),
      },
    );
  }

  /// 「继续阅读」不用单独的接口：直接按最近阅读排序取一页，
  /// 再在本地筛出有进度的。服务端没有 /api/history 这个路由，
  /// 用 /api/comics + sortBy=lastReadAt 是最稳的做法。
  Future<List<ComicBrief>> continueReading({int limit = 10}) async {
    // 走 seriesView：同系列的各卷合并成一条（series-ser_xxx），
    // 否则「继续阅读」里一个系列会占好几格。折叠卡的 progress 取各卷均值。
    final page = await comics(
      page: 1,
      pageSize: limit * 3,
      filter: const ComicFilter(sort: ComicSort.lastReadAt),
      seriesView: true,
    );
    return page.items
        .where((c) => c.hasProgress)
        .take(limit)
        .toList(growable: false);
  }

  // ---------------------------------------------------------------
  // 阅读器
  // ---------------------------------------------------------------

  /// 目录 / 页清单。小说返回的是章节，漫画返回的是页。
  Future<ComicPages> pages(String comicId) async {
    if (isLocal(comicId)) {
      final local = await OfflineLibrary.instance.pages(comicId);
      if (local != null) return local;
    }
    final data = await _send(
      'GET',
      '/api/comics/${Uri.encodeComponent(comicId)}/pages',
    );
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '目录返回格式不对');
    }
    return ComicPages.fromJson(data);
  }

  /// 单章正文。小说专用；漫画格式会返回 400。
  Future<ChapterContent> chapter(String comicId, int index) async {
    if (isLocal(comicId)) {
      final local = await OfflineLibrary.instance.chapter(comicId, index);
      if (local != null) return local;
    }
    final data = await _send(
      'GET',
      '/api/comics/${Uri.encodeComponent(comicId)}/chapter/$index',
    );
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '章节返回格式不对');
    }
    return ChapterContent.fromJson(data);
  }

  /// 全书搜索：服务端逐章扫一遍正文，按章聚合命中。
  ///
  /// 只有小说能用（后端对纯漫画会返回 400）。limit 是「最多返回多少章」，
  /// 不是命中次数，后端上限 500。
  Future<NovelBookSearch> searchNovel(
    String comicId,
    String query, {
    int limit = 200,
  }) async {
    final data = await _send(
      'GET',
      '/api/comics/${Uri.encodeComponent(comicId)}/search',
      query: <String, dynamic>{'q': query, 'limit': limit},
    );
    if (data is! Map<String, dynamic>) {
      throw ApiException(ApiErrorKind.server, '搜索结果格式不对');
    }
    return NovelBookSearch.fromJson(data);
  }

  /// 阅读页取图地址。
  ///
  /// 画质参数与网页端一致：带显式 `cz/cw/cq/ct` 时后端按参数压缩，
  /// 是否生效统一由站点总开关 `pageCompressEnabled` 决定。
  ///
  /// 四档预设（与后端 `GetCompressQualityPreset` 一致）：
  /// `cth`=触发阈值 KB、`cw`=最大宽度、`cq`=JPEG 质量、`ct`=目标体积 KB。
  /// 原图档不传压缩参数，改传 `orig=1`。
  String pageUrl(
    String comicId,
    int pageIndex, {
    int? thresholdKB,
    int? maxWidth,
    int? quality,
    int? targetKB,
  }) {
    if (isLocal(comicId)) {
      return OfflineLibrary.instance.pageUri(comicId, pageIndex);
    }
    final b = StringBuffer(
      '$baseUrl/api/comics/${Uri.encodeComponent(comicId)}'
      '/page/$pageIndex?',
    );
    if (thresholdKB != null &&
        thresholdKB > 0 &&
        maxWidth != null &&
        maxWidth > 0 &&
        quality != null &&
        quality > 0) {
      b.write('&cz=1&cth=$thresholdKB&cw=$maxWidth&cq=$quality');
      if (targetKB != null && targetKB >= 0) b.write('&ct=$targetKB');
    } else {
      // 原图档：显式 orig=1，避免站点默认压缩把「看原图」也压了
      b.write('&orig=1');
    }
    return b.toString();
  }

  /// 保存进度。`page` 是 0 基下标（后端 `lastReadPage` 同为 0 基）。
  Future<void> saveProgress(
    String comicId,
    int page, {
    int? totalPages,
    double? ratio,
  }) async {
    await _send(
      'PUT',
      '/api/comics/${Uri.encodeComponent(comicId)}/progress',
      body: <String, dynamic>{
        'page': page,
        if (totalPages != null && totalPages > 0) 'totalPages': totalPages,
        if (ratio != null) 'positionRatio': ratio.clamp(0.0, 1.0),
      },
    );
  }

  /// 删除一本的阅读记录（清最近阅读时间与进度）。后端 `DELETE /api/reading/history?id=`。
  Future<void> deleteReadingHistory(String comicId) async {
    await _send(
      'DELETE',
      '/api/reading/history',
      query: <String, dynamic>{'id': comicId},
    );
  }

  Future<List<ReadingBookmark>> bookmarks(String comicId) async {
    final data = await _send(
      'GET',
      '/api/comics/${Uri.encodeComponent(comicId)}/bookmarks',
    );
    final list = data is Map ? (data['bookmarks'] ?? data['items']) : data;
    if (list is! List) return const <ReadingBookmark>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ReadingBookmark.fromJson)
        .toList(growable: false);
  }

  /// 新增或覆盖书签。`id` 传已有书签的 id 即为更新。
  Future<ReadingBookmark?> upsertBookmark(
    String comicId, {
    String? id,
    int? pageIndex,
    int? chapterIndex,
    double positionRatio = 0,
    String chapterTitle = '',
    String name = '',
    String note = '',
  }) async {
    final data = await _send(
      'POST',
      '/api/comics/${Uri.encodeComponent(comicId)}/bookmarks',
      body: <String, dynamic>{
        if (id != null && id.isNotEmpty) 'id': id,
        'pageIndex': ?pageIndex,
        'chapterIndex': ?chapterIndex,
        'positionRatio': positionRatio.clamp(0.0, 1.0),
        if (chapterTitle.isNotEmpty) 'chapterTitle': chapterTitle,
        if (name.isNotEmpty) 'name': name,
        if (note.isNotEmpty) 'note': note,
      },
    );
    if (data is Map<String, dynamic>) return ReadingBookmark.fromJson(data);
    return null;
  }

  Future<void> deleteBookmark(String comicId, String bookmarkId) async {
    await _send(
      'DELETE',
      '/api/comics/${Uri.encodeComponent(comicId)}'
          '/bookmarks/${Uri.encodeComponent(bookmarkId)}',
    );
  }

  // ── 自动化扫描规则 ────────────────────────────────────────────

  /// 读取扫描规则配置。`rules` 是完整的 ScanRulesConfig（PUT 时须整体回传）。
  Future<Map<String, dynamic>> scanRules() async {
    final data = await _send('GET', '/api/scan-rules');
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 保存扫描规则（整体替换）。保存前请保留 GET 回来的其它字段。
  Future<Map<String, dynamic>> updateScanRules(
    Map<String, dynamic> rules,
  ) async {
    final data = await _send('PUT', '/api/scan-rules', body: rules);
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 试运行命名规则：返回会命中的条目预览，不写库。
  Future<dynamic> previewScanRules({List<String>? comicIds}) => _send(
    'POST',
    '/api/scan-rules/preview',
    body: <String, dynamic>{if (comicIds != null) 'comicIds': comicIds},
  );

  /// 手动触发规则引擎（写库）。
  Future<dynamic> applyScanRules({
    List<String>? comicIds,
    bool dryRun = false,
  }) => _send(
    'POST',
    '/api/scan-rules/apply',
    body: <String, dynamic>{
      if (comicIds != null) 'comicIds': comicIds,
      'dryRun': dryRun,
    },
  );

  /// 规则运行记录。
  Future<Map<String, dynamic>> scanRuleLogs({int limit = 50}) async {
    final data = await _send(
      'GET',
      '/api/scan-rules/logs',
      query: <String, dynamic>{'limit': limit},
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  // ── 元数据批量翻译 / 翻译记录 ────────────────────────────────

  /// 批量翻译元数据。后端返回 SSE 流（`data: {...}\n\n`），
  /// 这里直接把原始字节流交给调用方逐块解析，进度/取消都靠它。
  ///
  /// 请求体：`targetLang` 必填，`fields` / `libraryIds` / `engine` 可选。
  Future<Stream<List<int>>> translateBatch({
    required String targetLang,
    List<String>? fields,
    List<String>? libraryIds,
    String? engine,
  }) async {
    final body = <String, dynamic>{
      'targetLang': targetLang,
      if (fields != null) 'fields': fields,
      if (libraryIds != null && libraryIds.isNotEmpty) 'libraryIds': libraryIds,
      if (engine != null && engine.isNotEmpty) 'engine': engine,
    };
    final res = await _dio.post<dynamic>(
      '/api/metadata/translate-batch',
      data: body,
      options: Options(
        method: 'POST',
        contentType: Headers.jsonContentType,
        responseType: ResponseType.stream,
        sendTimeout: const Duration(seconds: 30),
        // 翻译可能跑很久，别让 receiveTimeout 把它掐断
        receiveTimeout: null,
      ),
    );
    final data = res.data;
    if (data is Stream<List<int>>) return data;
    // Dio 5 的 ResponseType.stream 返回 ResponseBody，字节流在 .stream
    if (data is ResponseBody) return data.stream;
    throw ApiException(ApiErrorKind.server, '服务端未返回进度流');
  }

  /// 翻译记录。query 支持 batchId/status/kind/failedOnly/limit/offset。
  /// 返回 `{logs:[...], total:int, stats:{total,translated,failed,skipped}}`。
  Future<Map<String, dynamic>> translateLogs({
    String? batchId,
    String? status,
    String? kind,
    bool failedOnly = false,
    int limit = 50,
    int offset = 0,
  }) async {
    final query = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      if (batchId != null && batchId.isNotEmpty) 'batchId': batchId,
      if (status != null && status.isNotEmpty) 'status': status,
      if (kind != null && kind.isNotEmpty) 'kind': kind,
      if (failedOnly) 'failedOnly': '1',
    };
    final data = await _send(
      'GET',
      '/api/metadata/translate-logs',
      query: query,
    );
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 清空翻译记录；batchId 非空时只清该批次。
  Future<void> clearTranslateLogs({String? batchId}) => _send(
    'DELETE',
    '/api/metadata/translate-logs',
    query: {if (batchId != null && batchId.isNotEmpty) 'batchId': batchId},
  );

  // ------------------------------------------------------------ 导出原文件

  /// 打开导出原文件流（`GET /api/comics/:id/export?format=original`）。
  ///
  /// 返回响应头里的文件名和 MIME，以及尚未消费的字节流；调用方负责消费完。
  /// 4xx/5xx 时后端回 JSON `{error}`，这里读出来转成 [ApiException]。
  Future<ExportStream> openExport(
    String comicId, {
    String format = 'original',
    String fallbackExt = 'cbz',
  }) async {
    final Response<ResponseBody> res;
    try {
      res = await _dio.get<ResponseBody>(
        '/api/comics/${Uri.encodeComponent(comicId)}/export',
        queryParameters: <String, dynamic>{'format': format},
        options: Options(
          responseType: ResponseType.stream,
          // 漫画目录现场打包可能很慢，别用默认的 20 秒
          receiveTimeout: const Duration(minutes: 30),
          sendTimeout: const Duration(seconds: 20),
        ),
      );
    } on DioException catch (e) {
      throw _mapDioException(e);
    }
    final code = res.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      final detail = await _readErrorText(res.data);
      throw ApiException(
        _kindOf(code),
        detail.isNotEmpty ? detail : '导出失败（$code）',
        statusCode: code,
      );
    }
    final body = res.data;
    if (body == null) {
      throw ApiException(ApiErrorKind.server, '导出返回为空');
    }
    final fileName = _exportFileName(
      res.headers.value('content-disposition'),
      'export.$fallbackExt',
    );
    final headerMime = res.headers
        .value('content-type')
        ?.split(';')
        .first
        .trim();
    return ExportStream(
      stream: body.stream.cast<Uint8List>(),
      fileName: fileName,
      mimeType:
          (headerMime == null ||
              headerMime.isEmpty ||
              headerMime == 'application/octet-stream')
          ? _mimeForName(fileName)
          : headerMime,
    );
  }

  Future<String> _readErrorText(ResponseBody? body) async {
    if (body == null) return '';
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in body.stream) {
        builder.add(chunk);
        if (builder.length >= 64 * 1024) break;
      }
    } catch (_) {
      // 错误体读不出来就退回通用提示
    }
    if (builder.length == 0) return '';
    try {
      final decoded = jsonDecode(
        utf8.decode(builder.takeBytes(), allowMalformed: true),
      );
      if (decoded is Map) {
        for (final key in const ['error', 'message']) {
          final v = decoded[key];
          if (v is String && v.trim().isNotEmpty) return v.trim();
        }
      }
    } catch (_) {
      // 非 JSON 错误体
    }
    return '';
  }

  static String _exportFileName(String? disposition, String fallback) {
    if (disposition != null && disposition.isNotEmpty) {
      final star = RegExp(
        r"filename\*\s*=\s*UTF-8''([^;]+)",
        caseSensitive: false,
      ).firstMatch(disposition);
      if (star != null) {
        try {
          final name = Uri.decodeComponent(star.group(1)!.trim());
          if (name.isNotEmpty) return name;
        } catch (_) {
          // 编码坏了就退回普通 filename
        }
      }
      final plain =
          RegExp(
            r'filename\s*=\s*"([^"]+)"',
            caseSensitive: false,
          ).firstMatch(disposition) ??
          RegExp(
            r'filename\s*=\s*([^;]+)',
            caseSensitive: false,
          ).firstMatch(disposition);
      if (plain != null) {
        final name = plain.group(1)!.trim().replaceAll('"', '');
        if (name.isNotEmpty) return name;
      }
    }
    return fallback;
  }

  static String _mimeForName(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    switch (ext) {
      case 'cbz':
        return 'application/vnd.comicbook+zip';
      case 'epub':
        return 'application/epub+zip';
      case 'txt':
        return 'text/plain';
      case 'zip':
        return 'application/zip';
      case 'pdf':
        return 'application/pdf';
      default:
        return 'application/octet-stream';
    }
  }

  // ------------------------------------------------------------ 只读分享

  /// 某本作品已有的分享列表。`GET /api/comics/:id/share`
  Future<List<ComicShare>> comicShares(String comicId) async {
    final data = await _send(
      'GET',
      '/api/comics/${Uri.encodeComponent(comicId)}/share',
    );
    final list = data is Map ? data['shares'] : null;
    if (list is! List) return const <ComicShare>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ComicShare.fromJson)
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 创建单本分享链接。`POST /api/comics/:id/share`
  /// [expiresInDays] 0 = 永久有效，1~3650 = 从此刻起 N 天。
  Future<ComicShare> createComicShare(
    String comicId, {
    int expiresInDays = 7,
    bool allowDownload = false,
  }) async {
    final data = await _send(
      'POST',
      '/api/comics/${Uri.encodeComponent(comicId)}/share',
      body: <String, dynamic>{
        'expiresInDays': expiresInDays,
        'allowDownload': allowDownload,
      },
    );
    final raw = data is Map ? data['share'] : null;
    if (raw is! Map) {
      throw ApiException(ApiErrorKind.server, '创建分享返回格式不对');
    }
    return ComicShare.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 撤销分享。不传 [shareId] 时撤销这本书的全部分享。
  Future<int> revokeComicShare(String comicId, {String? shareId}) async {
    final suffix = shareId == null || shareId.isEmpty
        ? ''
        : '/${Uri.encodeComponent(shareId)}';
    final data = await _send(
      'DELETE',
      '/api/comics/${Uri.encodeComponent(comicId)}/share$suffix',
    );
    return data is Map ? (_asIntLocal(data['deleted']) ?? 0) : 0;
  }

  /// 某个系列已有的分享列表。`GET /api/series/:id/share`
  Future<List<ComicShare>> seriesShares(String seriesId) async {
    final data = await _send(
      'GET',
      '/api/series/${Uri.encodeComponent(seriesId)}/share',
    );
    final list = data is Map ? data['shares'] : null;
    if (list is! List) return const <ComicShare>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ComicShare.fromJson)
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 创建整个系列的分享链接。`POST /api/series/:id/share`
  Future<ComicShare> createSeriesShare(
    String seriesId, {
    int expiresInDays = 7,
    bool allowDownload = false,
  }) async {
    final data = await _send(
      'POST',
      '/api/series/${Uri.encodeComponent(seriesId)}/share',
      body: <String, dynamic>{
        'expiresInDays': expiresInDays,
        'allowDownload': allowDownload,
      },
    );
    final raw = data is Map ? data['share'] : null;
    if (raw is! Map) {
      throw ApiException(ApiErrorKind.server, '创建分享返回格式不对');
    }
    return ComicShare.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 撤销系列分享。不传 [shareId] 时撤销整个系列的全部分享。
  Future<int> revokeSeriesShare(String seriesId, {String? shareId}) async {
    final suffix = shareId == null || shareId.isEmpty
        ? ''
        : '/${Uri.encodeComponent(shareId)}';
    final data = await _send(
      'DELETE',
      '/api/series/${Uri.encodeComponent(seriesId)}/share$suffix',
    );
    return data is Map ? (_asIntLocal(data['deleted']) ?? 0) : 0;
  }

  // ------------------------------------------------------------ 分享管理（管理员）

  /// 全站分享列表。`GET /api/shares?limit=`
  ///
  /// 管理员在「分享管理」页用；普通用户调用会被后端 403。
  Future<List<ComicShare>> adminShares({int limit = 500}) async {
    final data = await _send(
      'GET',
      '/api/shares',
      query: <String, dynamic>{'limit': limit},
    );
    final list = data is Map ? data['shares'] : null;
    if (list is! List) return const <ComicShare>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ComicShare.fromJson)
        .where((s) => s.id.isNotEmpty)
        .toList(growable: false);
  }

  /// 管理员更新分享：启用/停用、允许下载、有效期。
  ///
  /// `PUT /api/shares/:shareId`，只传要改的字段；
  /// [expiresInDays] 0 = 永久有效，1~3650 = 从当前时间起 N 天。
  Future<ComicShare> updateShare(
    String shareId, {
    bool? enabled,
    bool? allowDownload,
    int? expiresInDays,
  }) async {
    final body = <String, dynamic>{
      'enabled': ?enabled,
      'allowDownload': ?allowDownload,
      'expiresInDays': ?expiresInDays,
    };
    final data = await _send(
      'PUT',
      '/api/shares/${Uri.encodeComponent(shareId)}',
      body: body,
    );
    final raw = data is Map ? data['share'] : null;
    if (raw is! Map) {
      throw ApiException(ApiErrorKind.server, '更新分享返回格式不对');
    }
    return ComicShare.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 管理员删除单条分享。`DELETE /api/shares/:shareId`
  Future<void> deleteShare(String shareId) =>
      _send('DELETE', '/api/shares/${Uri.encodeComponent(shareId)}');

  /// 重新识别系列（`POST /api/series/:id/re-detect`）：按目录重扫卷和顺序。
  Future<void> redetectSeries(String seriesId) =>
      _send('POST', '/api/series/${Uri.encodeComponent(seriesId)}/re-detect');

  // ---------------------------------------------------------------
  // 内置漫画源（哔咔 / 禁漫）：独立搜索 + 下载到本地书库
  // ---------------------------------------------------------------

  /// 搜索内置漫画源。`source` 取 all / bika / jm。
  ///
  /// 源站慢，后端对该前缀放行 30s 全局超时；这里把 Dio 的 20s 也放宽，
  /// 但界面仍由调用方自己处理加载状态，不阻塞书页阅读。
  Future<ComicSourceSearchResult> comicSourceSearch(
    String query, {
    String source = 'all',
    int page = 1,
  }) async {
    final data = await _send(
      'GET',
      '/api/comic-sources/search',
      query: <String, dynamic>{'q': query, 'source': source, 'page': page},
      timeout: const Duration(seconds: 120),
    );
    if (data is! Map) {
      throw ApiException(ApiErrorKind.server, '漫画源搜索返回格式不对');
    }
    return ComicSourceSearchResult.fromJson(Map<String, dynamic>.from(data));
  }

  /// 单本详情（作者 / 简介 / 话数等）。搜索结果已够用，按需调用。
  Future<ComicSourceItem?> comicSourceDetail(String source, String id) async {
    final data = await _send(
      'GET',
      '/api/comic-sources/detail',
      query: <String, dynamic>{'source': source, 'id': id},
      timeout: const Duration(seconds: 120),
    );
    final raw = data is Map ? data['comic'] : null;
    if (raw is! Map) return null;
    return ComicSourceItem.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 封面/页图由后端代取，返回站内地址；图片控件仍需带 Cookie。
  String comicSourceImageUrl(String ref) =>
      '$baseUrl/api/comic-sources/image?ref=${Uri.encodeComponent(ref)}';

  /// 创建下载任务，目标必须是可管理的漫画书库。
  Future<ComicDownloadJob> startComicSourceDownload({
    required String source,
    required String id,
    required String libraryId,
  }) async {
    final data = await _send(
      'POST',
      '/api/comic-sources/download',
      body: <String, dynamic>{
        'source': source,
        'id': id,
        'libraryId': libraryId,
      },
    );
    final raw = data is Map ? data['job'] : null;
    if (raw is! Map) {
      throw ApiException(ApiErrorKind.server, '创建下载任务返回格式不对');
    }
    return ComicDownloadJob.fromJson(Map<String, dynamic>.from(raw));
  }

  /// 任务列表（内存快照覆盖进行中任务的实时进度）。
  Future<List<ComicDownloadJob>> comicDownloadJobs({int limit = 50}) async {
    final data = await _send(
      'GET',
      '/api/comic-sources/jobs',
      query: <String, dynamic>{'limit': limit},
    );
    final list = data is Map ? data['jobs'] : null;
    if (list is! List) return const <ComicDownloadJob>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ComicDownloadJob.fromJson)
        .toList(growable: false);
  }

  Future<ComicDownloadJob?> comicDownloadJob(String id) async {
    final data = await _send(
      'GET',
      '/api/comic-sources/jobs/${Uri.encodeComponent(id)}',
    );
    final raw = data is Map ? data['job'] : null;
    if (raw is! Map) return null;
    return ComicDownloadJob.fromJson(Map<String, dynamic>.from(raw));
  }

  Future<void> cancelComicDownload(String id) => _send(
    'POST',
    '/api/comic-sources/jobs/${Uri.encodeComponent(id)}/cancel',
  );

  Future<void> retryComicDownload(String id) =>
      _send('POST', '/api/comic-sources/jobs/${Uri.encodeComponent(id)}/retry');

  Future<void> deleteComicDownload(String id) =>
      _send('DELETE', '/api/comic-sources/jobs/${Uri.encodeComponent(id)}');

  // ── 管理工具：服务端错误日志 ─────────────────────────────────

  /// GET /api/logs — 服务端请求异常记录（分页 + 状态码/方法过滤）
  Future<Map<String, dynamic>> serverLogs({
    int page = 1,
    int pageSize = 50,
    int? status,
    String? method,
  }) async {
    final data = await _send(
      'GET',
      '/api/logs',
      query: <String, dynamic>{
        'page': '$page',
        'pageSize': '$pageSize',
        if (status != null) 'status': '$status',
        if (method != null && method.isNotEmpty) 'method': method,
      },
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// GET /api/logs/stats — 状态码 / 方法 / Top 路径计数
  Future<Map<String, dynamic>> serverLogStats() async {
    final data = await _send('GET', '/api/logs/stats');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// DELETE /api/logs — 清空服务端错误日志
  Future<void> clearServerLogs() => _send('DELETE', '/api/logs');

  /// GET /api/logs/export — 导出为 JSON / CSV 文本
  Future<String> exportServerLogs({
    int? status,
    String? method,
    String format = 'json',
  }) async {
    final data = await _send(
      'GET',
      '/api/logs/export',
      query: <String, dynamic>{
        'format': format,
        if (status != null) 'status': '$status',
        if (method != null && method.isNotEmpty) 'method': method,
      },
    );
    if (data is String) return data;
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  // ── 管理工具：文件统计 ───────────────────────────────────────

  /// GET /api/stats/files — 格式 / 大小 / 页数 / 时间线 / Top 列表
  Future<Map<String, dynamic>> fileStats() async {
    final data = await _send('GET', '/api/stats/files');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// GET /api/stats/folder-tree — 文件夹层级统计树
  Future<List<dynamic>> folderTreeStats() async {
    final data = await _send('GET', '/api/stats/folder-tree');
    return data is List ? data : <dynamic>[];
  }

  // ── 管理工具：数据管理（存储 / 缓存 / 数据库） ───────────────

  /// GET /api/admin/storage — 缓存 / 数据库 / 磁盘总览
  Future<Map<String, dynamic>> storageOverview({bool fresh = false}) async {
    final data = await _send(
      'GET',
      '/api/admin/storage',
      query: fresh ? <String, dynamic>{'fresh': '1'} : null,
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// GET /api/admin/storage/history?days=N — 存储占用趋势
  Future<Map<String, dynamic>> storageHistory({int days = 30}) async {
    final data = await _send(
      'GET',
      '/api/admin/storage/history',
      query: <String, dynamic>{'days': '$days'},
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// POST /api/admin/storage/cache/clear — 按桶或条件清理缓存
  Future<Map<String, dynamic>> clearStorageCache({
    required String target,
    int? olderThanDays,
    int? largerThanMB,
    bool? orphanOnly,
  }) async {
    final data = await _send(
      'POST',
      '/api/admin/storage/cache/clear',
      body: <String, dynamic>{
        'target': target,
        if (olderThanDays != null && olderThanDays > 0)
          'olderThanDays': olderThanDays,
        if (largerThanMB != null && largerThanMB > 0)
          'largerThanMB': largerThanMB,
        if (orphanOnly == true) 'orphanOnly': true,
      },
      timeout: const Duration(minutes: 3),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// POST /api/admin/storage/db/:action — checkpoint / analyze / vacuum / integrity
  Future<Map<String, dynamic>> storageDbAction(String action) async {
    final data = await _send(
      'POST',
      '/api/admin/storage/db/$action',
      timeout: const Duration(minutes: 10),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// PUT /api/admin/storage/threshold — 保存存储预警阈值
  Future<Map<String, dynamic>> updateStorageThreshold({
    required int cacheMaxMB,
    required int dbMaxMB,
    required int diskFreeMinMB,
  }) async {
    final data = await _send(
      'PUT',
      '/api/admin/storage/threshold',
      body: <String, dynamic>{
        'cacheMaxMB': cacheMaxMB,
        'dbMaxMB': dbMaxMB,
        'diskFreeMinMB': diskFreeMinMB,
      },
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// POST /api/thumbnails/manage — stats / generate-missing / regenerate-all
  Future<Map<String, dynamic>> manageThumbnails(String action) async {
    final data = await _send(
      'POST',
      '/api/thumbnails/manage',
      body: <String, dynamic>{'action': action},
      timeout: const Duration(minutes: 30),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// POST /api/cache — clear-thumbnails / clear-pages / clear-search / clear-all
  Future<Map<String, dynamic>> clearServerCache(String action) async {
    final data = await _send(
      'POST',
      '/api/cache',
      body: <String, dynamic>{'action': action},
      timeout: const Duration(minutes: 5),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  // ── 管理工具：数据巡检（Data QA） ───────────────────────────

  /// GET /api/admin/data-qa/summary
  Future<Map<String, dynamic>> dataQaSummary() async {
    final data = await _send('GET', '/api/admin/data-qa/summary');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// GET /api/admin/data-qa/issues
  Future<List<dynamic>> dataQaIssues() async {
    final data = await _send('GET', '/api/admin/data-qa/issues');
    if (data is Map && data['issues'] is List) {
      return data['issues'] as List<dynamic>;
    }
    return data is List ? data : <dynamic>[];
  }

  /// POST /api/admin/data-qa/fix-preview — 干跑修复计划
  Future<Map<String, dynamic>> dataQaFixPreview(
    Map<String, dynamic> body,
  ) async {
    final data = await _send(
      'POST',
      '/api/admin/data-qa/fix-preview',
      body: body,
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// POST /api/admin/data-qa/fix — 执行修复
  Future<Map<String, dynamic>> dataQaFix(Map<String, dynamic> body) async {
    final data = await _send(
      'POST',
      '/api/admin/data-qa/fix',
      body: body,
      timeout: const Duration(minutes: 5),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  // ── 更换封面 ────────────────────────────────────────────────

  /// 单本封面：url / useFirstPage / reset（三选一）
  Future<void> updateComicCover(
    String comicId, {
    String? url,
    bool reset = false,
    bool useFirstPage = false,
  }) => _send(
    'POST',
    '/api/comics/${Uri.encodeComponent(comicId)}/cover',
    body: <String, dynamic>{
      if (url != null && url.isNotEmpty) 'url': url,
      if (reset) 'reset': true,
      if (useFirstPage) 'useFirstPage': true,
    },
    timeout: const Duration(minutes: 2),
  );

  /// 单本封面上传（multipart：file）
  Future<void> uploadComicCover(String comicId, String filePath) async {
    final name = filePath.split(RegExp(r'[/\\]')).last;
    final form = FormData.fromMap(<String, dynamic>{
      'file': await MultipartFile.fromFile(
        filePath,
        filename: name.isEmpty ? 'cover.jpg' : name,
      ),
    });
    await _send(
      'POST',
      '/api/comics/${Uri.encodeComponent(comicId)}/cover',
      body: form,
      timeout: const Duration(minutes: 2),
    );
  }

  /// 系列封面：url / useFirstPage / reset；useFirstPage 需传卷 comicId
  Future<void> updateSeriesCover(
    String seriesId, {
    String? url,
    bool reset = false,
    bool useFirstPage = false,
    String? comicId,
  }) => _send(
    'POST',
    '/api/series/${Uri.encodeComponent(seriesId)}/cover',
    body: <String, dynamic>{
      if (url != null && url.isNotEmpty) 'url': url,
      if (reset) 'reset': true,
      if (useFirstPage) 'useFirstPage': true,
      if (comicId != null && comicId.isNotEmpty) 'comicId': comicId,
    },
    timeout: const Duration(minutes: 2),
  );

  /// 系列封面上传（multipart：file）
  Future<void> uploadSeriesCover(String seriesId, String filePath) async {
    final name = filePath.split(RegExp(r'[/\\]')).last;
    final form = FormData.fromMap(<String, dynamic>{
      'file': await MultipartFile.fromFile(
        filePath,
        filename: name.isEmpty ? 'cover.jpg' : name,
      ),
    });
    await _send(
      'POST',
      '/api/series/${Uri.encodeComponent(seriesId)}/cover',
      body: form,
      timeout: const Duration(minutes: 2),
    );
  }

  /// POST /api/admin/data-qa/pagecount-rescan — 重新统计页数
  Future<Map<String, dynamic>> dataQaPageCountRescan(
    Map<String, dynamic> body,
  ) async {
    final data = await _send(
      'POST',
      '/api/admin/data-qa/pagecount-rescan',
      body: body,
      timeout: const Duration(minutes: 5),
    );
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }
}

int? _intOf(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

int? _asIntLocal(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}
