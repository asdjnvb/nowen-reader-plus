import 'dart:convert';
import 'dart:typed_data';

// 后端 DTO 映射层。
//
// 后端字段命名以 internal/store/comic_query.go 的 json tag 为准，
// 这里只做「宽松解析」：字段缺失或类型不符都不抛异常，退化成默认值，
// 免得某天后端加字段就把客户端搞崩。

class AuthUser {
  const AuthUser({
    required this.id,
    required this.username,
    required this.nickname,
    required this.role,
  });

  final String id;
  final String username;
  final String nickname;
  final String role;

  bool get isAdmin => role == 'admin';

  String get displayName => nickname.isNotEmpty ? nickname : username;

  factory AuthUser.fromJson(Map<String, dynamic> json) => AuthUser(
    id: '${json['id'] ?? ''}',
    username: '${json['username'] ?? ''}',
    nickname: '${json['nickname'] ?? ''}',
    role: '${json['role'] ?? 'user'}',
  );
}

class MeResult {
  const MeResult({this.user, this.needsSetup = false});

  final AuthUser? user;

  /// 服务端还没有任何用户，需要先在网页端创建管理员
  final bool needsSetup;
}

/// 一个可访问的书库（`GET /api/libraries/accessible`）。
///
/// 「全部书库」不是后端返回的一项，而是客户端虚拟出来的「不加 libraryIds」状态。
class LibraryInfo {
  const LibraryInfo({
    required this.id,
    required this.name,
    this.type = '',
    this.comicCount,
    this.shelfCount = 0,
    this.locked = false,
    this.canManage = false,
    this.enabled = true,
    this.sortOrder = 0,
    this.rootPath = '',
    this.layout = '',
    this.scanEnabled = true,
    this.rootPaths = const <String>[],
    this.seriesDepth = 1,
    this.editionMergeScope = 'directory',
    this.defaultAccess = 'private',
    this.lastScanAt,
    this.lastScanAdded = 0,
    this.lastScanTotal = 0,
    this.skipScrape = false,
    this.namingRule,
  });

  final String id;
  final String name;

  /// comic / novel / mixed
  final String type;
  final int? comicCount;

  /// 逻辑作品数（系列折叠后），和 comicCount 不是一回事
  final int shelfCount;
  final bool locked;
  final bool canManage;

  /// 书库管理页字段
  final bool enabled;
  final int sortOrder;
  final String rootPath;
  final String layout;
  final bool scanEnabled;

  /// 多目录（含主路径）。后端 `rootPaths`，空数组时退回 [rootPath]
  final List<String> rootPaths;

  /// 作品深度 1–8：目录往下几层算一部作品
  final int seriesDepth;

  /// 同作品合并范围 directory / library / global
  final String editionMergeScope;

  /// 默认可见性 public / private
  final String defaultAccess;

  /// 书库级「跳过元数据刮削」：批量/自动刮削跳过该库，手动单本不受影响
  final bool skipScrape;

  /// 书库级「本子名字命名规则」；null = 未配置
  final LibraryNamingRule? namingRule;

  /// 上次扫描时间与结果
  final DateTime? lastScanAt;
  final int lastScanAdded;
  final int lastScanTotal;

  bool get isNovel => type.contains('novel');
  bool get isCalibre => layout == 'calibre';

  /// 实际参与扫描/展示的目录列表
  List<String> get allPaths {
    if (rootPaths.isNotEmpty) return rootPaths;
    return rootPath.isEmpty ? const <String>[] : <String>[rootPath];
  }

  /// 芯片上的类型说明，对应原型 `data-sub`
  String get typeLabel =>
      type.isEmpty ? '' : (isNovel ? '小说库' : (type == 'mixed' ? '混合库' : '漫画库'));

  /// 结构说明：标准 / Calibre，附带作品深度
  String get layoutLabel {
    if (isCalibre) return 'Calibre 库';
    return seriesDepth <= 1 ? '标准库 · 单层' : '标准库 · $seriesDepth 层';
  }

  String get mergeScopeLabel => switch (editionMergeScope) {
    'library' => '库内合并',
    'global' => '全站合并',
    _ => '按目录合并',
  };

  LibraryInfo copyWith({
    String? name,
    String? type,
    int? comicCount,
    int? shelfCount,
    bool? locked,
    bool? canManage,
    bool? enabled,
    int? sortOrder,
    String? rootPath,
    String? layout,
    bool? scanEnabled,
    List<String>? rootPaths,
    int? seriesDepth,
    String? editionMergeScope,
    String? defaultAccess,
    DateTime? lastScanAt,
    int? lastScanAdded,
    int? lastScanTotal,
    bool? skipScrape,
    LibraryNamingRule? namingRule,
  }) => LibraryInfo(
    id: id,
    name: name ?? this.name,
    type: type ?? this.type,
    comicCount: comicCount ?? this.comicCount,
    shelfCount: shelfCount ?? this.shelfCount,
    locked: locked ?? this.locked,
    canManage: canManage ?? this.canManage,
    enabled: enabled ?? this.enabled,
    sortOrder: sortOrder ?? this.sortOrder,
    rootPath: rootPath ?? this.rootPath,
    layout: layout ?? this.layout,
    scanEnabled: scanEnabled ?? this.scanEnabled,
    rootPaths: rootPaths ?? this.rootPaths,
    seriesDepth: seriesDepth ?? this.seriesDepth,
    editionMergeScope: editionMergeScope ?? this.editionMergeScope,
    defaultAccess: defaultAccess ?? this.defaultAccess,
    lastScanAt: lastScanAt ?? this.lastScanAt,
    lastScanAdded: lastScanAdded ?? this.lastScanAdded,
    lastScanTotal: lastScanTotal ?? this.lastScanTotal,
    skipScrape: skipScrape ?? this.skipScrape,
    namingRule: namingRule ?? this.namingRule,
  );

  factory LibraryInfo.fromJson(Map<String, dynamic> json) => LibraryInfo(
    id: '${json['id'] ?? ''}',
    name: _firstString(json, const ['name', 'title']) ?? '未命名书库',
    type: '${json['type'] ?? ''}'.toLowerCase(),
    comicCount: _asInt(json['comicCount'] ?? json['count']),
    shelfCount: _asInt(json['shelfCount']) ?? 0,
    locked: json['locked'] == true,
    canManage: json['canManage'] == true,
    enabled: json['enabled'] != false,
    sortOrder: _asInt(json['sortOrder']) ?? 0,
    rootPath: '${json['rootPath'] ?? ''}',
    layout: '${json['layout'] ?? ''}',
    scanEnabled: json['scanEnabled'] != false,
    rootPaths: json['rootPaths'] is List
        ? (json['rootPaths'] as List)
              .map((e) => '$e'.trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
        : const <String>[],
    seriesDepth: _asInt(json['seriesDepth']) ?? 1,
    editionMergeScope: '${json['editionMergeScope'] ?? 'directory'}',
    defaultAccess: '${json['defaultAccess'] ?? 'private'}',
    lastScanAt: DateTime.tryParse('${json['lastScanAt'] ?? ''}')?.toLocal(),
    lastScanAdded: _asInt(json['lastScanAdded']) ?? 0,
    lastScanTotal: _asInt(json['lastScanTotal']) ?? 0,
    skipScrape: json['skipScrape'] == true,
    namingRule: json['namingRule'] is Map
        ? LibraryNamingRule.fromJson(json['namingRule'] as Map<String, dynamic>)
        : null,
  );
}

/// 书库级「本子名字命名规则」（后端 model.LibraryNamingRule）。
/// 具体规则集中配置在服务端「自动化扫描规则」，书库这里只保留启用开关与回退正则。
class LibraryNamingRule {
  const LibraryNamingRule({
    this.enabled = false,
    this.stripPrefixRegex = '',
    this.stripSuffixRegex = '',
    this.translateTitle = false,
  });

  final bool enabled;
  final String stripPrefixRegex;
  final String stripSuffixRegex;
  final bool translateTitle;

  factory LibraryNamingRule.fromJson(Map<String, dynamic> json) =>
      LibraryNamingRule(
        enabled: json['enabled'] == true,
        stripPrefixRegex: '${json['stripPrefixRegex'] ?? ''}',
        stripSuffixRegex: '${json['stripSuffixRegex'] ?? ''}',
        translateTitle: json['translateTitle'] == true,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'stripPrefixRegex': stripPrefixRegex,
    'stripSuffixRegex': stripSuffixRegex,
    'translateTitle': translateTitle,
  };
}

/// 书库「目录分类」的一个节点（`GET /api/libraries/:id/directories`）。
///
/// 后端把书库里前 `seriesDepth - 1` 层目录当作**虚拟分类**返回，
/// 不创建真实的分类记录 —— 和网页端的「目录分类」是同一套数据。
class LibraryDirectoryNode {
  const LibraryDirectoryNode({
    required this.name,
    required this.path,
    this.depth = 1,
    this.workCount = 0,
    this.hasChildren = false,
    this.coverUrl = '',
  });

  final String name;

  /// 书库相对路径，下钻时当 `parent` 传回去
  final String path;
  final int depth;

  /// 这个目录下有多少部作品（后端精确统计，不是本数）
  final int workCount;

  /// 还有下一层目录可下钻
  final bool hasChildren;

  /// 代表封面（该目录下第一本），可能为空
  final String coverUrl;

  factory LibraryDirectoryNode.fromJson(Map<String, dynamic> json) =>
      LibraryDirectoryNode(
        name: '${json['name'] ?? ''}',
        path: '${json['path'] ?? ''}',
        depth: _asInt(json['depth']) ?? 1,
        workCount: _asInt(json['workCount']) ?? 0,
        hasChildren: json['hasChildren'] == true,
        coverUrl: '${json['coverUrl'] ?? ''}',
      );
}

/// 面包屑的一节（根节点不在里面，父级从第一层开始）
class LibraryBreadcrumb {
  const LibraryBreadcrumb({required this.name, required this.path});

  final String name;
  final String path;

  factory LibraryBreadcrumb.fromJson(Map<String, dynamic> json) =>
      LibraryBreadcrumb(
        name: '${json['name'] ?? ''}',
        path: '${json['path'] ?? ''}',
      );
}

/// `GET /api/libraries/:id/directories` 的一页结果
class LibraryDirectoryPage {
  const LibraryDirectoryPage({
    this.libraryId = '',
    this.seriesDepth = 1,
    this.maxDirectoryDepth = 0,
    this.parent = '',
    this.breadcrumbs = const <LibraryBreadcrumb>[],
    this.directories = const <LibraryDirectoryNode>[],
    this.total = 0,
    this.page = 1,
    this.pageSize = 100,
    this.totalPages = 1,
  });

  final String libraryId;
  final int seriesDepth;

  /// 分类层数上限 = `seriesDepth - 1`；0 表示这个库没有目录分类
  final int maxDirectoryDepth;
  final String parent;
  final List<LibraryBreadcrumb> breadcrumbs;
  final List<LibraryDirectoryNode> directories;
  final int total;
  final int page;
  final int pageSize;
  final int totalPages;

  /// 已经下钻到最深一层：这一层目录就是「作品」，不再往下
  bool get atLeaf =>
      maxDirectoryDepth > 0 && breadcrumbs.length >= maxDirectoryDepth;

  bool get hasMore => page < totalPages;

  static const empty = LibraryDirectoryPage();

  factory LibraryDirectoryPage.fromJson(Map<String, dynamic> json) {
    final dirs = json['directories'];
    final crumbs = json['breadcrumbs'];
    return LibraryDirectoryPage(
      libraryId: '${json['libraryId'] ?? ''}',
      seriesDepth: _asInt(json['seriesDepth']) ?? 1,
      maxDirectoryDepth: _asInt(json['maxDirectoryDepth']) ?? 0,
      parent: '${json['parent'] ?? ''}',
      breadcrumbs: crumbs is List
          ? crumbs
                .whereType<Map<String, dynamic>>()
                .map(LibraryBreadcrumb.fromJson)
                .toList(growable: false)
          : const <LibraryBreadcrumb>[],
      directories: dirs is List
          ? dirs
                .whereType<Map<String, dynamic>>()
                .map(LibraryDirectoryNode.fromJson)
                .toList(growable: false)
          : const <LibraryDirectoryNode>[],
      total: _asInt(json['total']) ?? 0,
      page: _asInt(json['page']) ?? 1,
      pageSize: _asInt(json['pageSize']) ?? 100,
      totalPages: _asInt(json['totalPages']) ?? 1,
    );
  }
}

/// P10 的一次阅读会话（`GET /api/stats` 的 recentSessions）。
class ReadingSession {
  const ReadingSession({
    required this.id,
    required this.comicId,
    required this.comicTitle,
    this.startedAt,
    this.duration = 0,
    this.startPage = 0,
    this.endPage = 0,
  });

  final int id;
  final String comicId;
  final String comicTitle;
  final String? startedAt;

  /// 秒
  final int duration;
  final int startPage;
  final int endPage;

  /// 这次读了几页（后端给的 endPage 是 0 基页号，同一页时不加）
  int get pages => (endPage - startPage).abs() + 1;

  DateTime? get startedTime =>
      startedAt == null ? null : DateTime.tryParse(startedAt!)?.toLocal();

  factory ReadingSession.fromJson(Map<String, dynamic> json) => ReadingSession(
    id: _asInt(json['id']) ?? 0,
    comicId: '${json['comicId'] ?? ''}',
    comicTitle: _firstString(json, const ['comicTitle', 'title']) ?? '未知作品',
    startedAt: _firstString(json, const ['startedAt', 'endedAt']),
    duration: _asInt(json['duration']) ?? 0,
    startPage: _asInt(json['startPage']) ?? 0,
    endPage: _asInt(json['endPage']) ?? 0,
  );
}

/// P10 阅读统计总览。
class ReadingStats {
  const ReadingStats({
    this.totalReadTime = 0,
    this.totalSessions = 0,
    this.totalComicsRead = 0,
    this.recentSessions = const <ReadingSession>[],
  });

  /// 秒
  final int totalReadTime;
  final int totalSessions;
  final int totalComicsRead;
  final List<ReadingSession> recentSessions;

  bool get isEmpty => totalSessions == 0 && recentSessions.isEmpty;

  factory ReadingStats.fromJson(Map<String, dynamic> json) {
    final raw = json['recentSessions'] ?? json['sessions'];
    return ReadingStats(
      totalReadTime: _asInt(json['totalReadTime']) ?? 0,
      totalSessions: _asInt(json['totalSessions']) ?? 0,
      totalComicsRead: _asInt(json['totalComicsRead']) ?? 0,
      recentSessions: raw is List
          ? raw
                .whereType<Map<String, dynamic>>()
                .map(ReadingSession.fromJson)
                .toList(growable: false)
          : const <ReadingSession>[],
    );
  }
}

/// P10 增强统计：后端 `GET /api/stats/enhanced`。
///
/// 比 `/api/stats` 多出「按天 / 按月 / 连续天数 / 今日 / 本周」，
/// P10 的柱状图和环比都从这里取，不再脑补假数据。
class EnhancedReadingStats {
  const EnhancedReadingStats({
    this.totalReadTime = 0,
    this.totalSessions = 0,
    this.totalComicsRead = 0,
    this.todayReadTime = 0,
    this.weekReadTime = 0,
    this.currentStreak = 0,
    this.longestStreak = 0,
    this.avgPagesPerHour = 0,
    this.daily = const <DailyReadingStat>[],
    this.monthly = const <MonthlyReadingStat>[],
    this.genres = const <GenreReadingStat>[],
    this.recentSessions = const <ReadingSession>[],
  });

  final int totalReadTime;
  final int totalSessions;
  final int totalComicsRead;
  final int todayReadTime;
  final int weekReadTime;
  final int currentStreak;
  final int longestStreak;
  final double avgPagesPerHour;
  final List<DailyReadingStat> daily;
  final List<MonthlyReadingStat> monthly;
  final List<GenreReadingStat> genres;
  final List<ReadingSession> recentSessions;

  factory EnhancedReadingStats.fromJson(Map<String, dynamic> json) {
    List<T> list<T>(String key, T Function(Map<String, dynamic>) build) {
      final raw = json[key];
      if (raw is! List) return List<T>.empty(growable: false);
      return raw
          .whereType<Map<String, dynamic>>()
          .map(build)
          .toList(growable: false);
    }

    final sessions = list<ReadingSession>(
      'recentSessions',
      ReadingSession.fromJson,
    );
    return EnhancedReadingStats(
      totalReadTime: _asInt(json['totalReadTime']) ?? 0,
      totalSessions: _asInt(json['totalSessions']) ?? 0,
      totalComicsRead: _asInt(json['totalComicsRead']) ?? 0,
      todayReadTime: _asInt(json['todayReadTime']) ?? 0,
      weekReadTime: _asInt(json['weekReadTime']) ?? 0,
      currentStreak: _asInt(json['currentStreak']) ?? 0,
      longestStreak: _asInt(json['longestStreak']) ?? 0,
      avgPagesPerHour: _asDouble(json['avgPagesPerHour']) ?? 0,
      daily: list<DailyReadingStat>('dailyStats', DailyReadingStat.fromJson),
      monthly: list<MonthlyReadingStat>(
        'monthlyStats',
        MonthlyReadingStat.fromJson,
      ),
      genres: list<GenreReadingStat>('genreStats', GenreReadingStat.fromJson),
      recentSessions: sessions,
    );
  }

  /// 本地日期字符串 `YYYY-MM-DD` → `date` 的 Map，前端按周/月取数用。
  Map<String, DailyReadingStat> get dailyByDate => <String, DailyReadingStat>{
    for (final d in daily) d.date: d,
  };
}

class DailyReadingStat {
  const DailyReadingStat({
    required this.date,
    this.duration = 0,
    this.sessions = 0,
  });

  final String date;
  final int duration;
  final int sessions;

  factory DailyReadingStat.fromJson(Map<String, dynamic> json) =>
      DailyReadingStat(
        date: '${json['date'] ?? ''}',
        duration: _asInt(json['duration']) ?? 0,
        sessions: _asInt(json['sessions']) ?? 0,
      );

  DateTime? get day => DateTime.tryParse(date);
}

class MonthlyReadingStat {
  const MonthlyReadingStat({
    required this.month,
    this.duration = 0,
    this.sessions = 0,
    this.comics = 0,
  });

  final String month;
  final int duration;
  final int sessions;
  final int comics;

  factory MonthlyReadingStat.fromJson(Map<String, dynamic> json) =>
      MonthlyReadingStat(
        month: '${json['month'] ?? ''}',
        duration: _asInt(json['duration']) ?? 0,
        sessions: _asInt(json['sessions']) ?? 0,
        comics: _asInt(json['comics']) ?? 0,
      );
}

class GenreReadingStat {
  const GenreReadingStat({
    required this.genre,
    this.totalTime = 0,
    this.comicCount = 0,
  });

  final String genre;
  final int totalTime;
  final int comicCount;

  factory GenreReadingStat.fromJson(Map<String, dynamic> json) =>
      GenreReadingStat(
        genre: '${json['genre'] ?? ''}',
        totalTime: _asInt(json['totalTime']) ?? 0,
        comicCount: _asInt(json['comicCount']) ?? 0,
      );
}

/// 年度阅读报告（`GET /api/stats/yearly?year=xxxx`），用来算今年的统计和去年对比。
class YearlyReadingReport {
  const YearlyReadingReport({
    required this.year,
    this.totalReadTime = 0,
    this.totalSessions = 0,
    this.totalComicsRead = 0,
    this.totalPagesRead = 0,
    this.monthly = const <YearlyMonthStat>[],
  });

  final int year;
  final int totalReadTime;
  final int totalSessions;
  final int totalComicsRead;
  final int totalPagesRead;
  final List<YearlyMonthStat> monthly;

  factory YearlyReadingReport.fromJson(Map<String, dynamic> json) {
    final raw = json['monthlyStats'];
    final months = raw is List
        ? raw
              .whereType<Map<String, dynamic>>()
              .map(YearlyMonthStat.fromJson)
              .toList(growable: false)
        : const <YearlyMonthStat>[];
    return YearlyReadingReport(
      year: _asInt(json['year']) ?? DateTime.now().year,
      totalReadTime: _asInt(json['totalReadTime']) ?? 0,
      totalSessions: _asInt(json['totalSessions']) ?? 0,
      totalComicsRead: _asInt(json['totalComicsRead']) ?? 0,
      totalPagesRead: _asInt(json['totalPagesRead']) ?? 0,
      monthly: months,
    );
  }
}

class YearlyMonthStat {
  const YearlyMonthStat({
    required this.month,
    this.duration = 0,
    this.sessions = 0,
    this.comics = 0,
  });

  final int month;
  final int duration;
  final int sessions;
  final int comics;

  factory YearlyMonthStat.fromJson(Map<String, dynamic> json) =>
      YearlyMonthStat(
        month: _asInt(json['month']) ?? 0,
        duration: _asInt(json['duration']) ?? 0,
        sessions: _asInt(json['sessions']) ?? 0,
        comics: _asInt(json['comics']) ?? 0,
      );
}

/// P11b 单文件上传结果（`POST /api/upload` 的 `results[]`）。
class UploadResult {
  const UploadResult({
    required this.filename,
    required this.success,
    this.recovered = false,
    this.error = '',
  });

  final String filename;
  final bool success;
  final bool recovered;
  final String error;

  factory UploadResult.fromJson(Map<String, dynamic> json) => UploadResult(
    filename: '${json['filename'] ?? ''}',
    success: json['success'] == true,
    recovered: json['recovered'] == true,
    error: '${json['error'] ?? ''}',
  );
}

/// 一次批量上传的汇总。
class UploadSummary {
  const UploadSummary({
    required this.message,
    required this.results,
    required this.successCount,
    required this.totalCount,
    this.libraryId,
  });

  final String message;
  final List<UploadResult> results;
  final int successCount;
  final int totalCount;
  final String? libraryId;

  factory UploadSummary.fromJson(Map<String, dynamic> json) {
    final list = json['results'];
    return UploadSummary(
      message: '${json['message'] ?? ''}',
      results: list is List
          ? list
                .whereType<Map<String, dynamic>>()
                .map(UploadResult.fromJson)
                .toList(growable: false)
          : const <UploadResult>[],
      successCount: json['successCount'] is int
          ? json['successCount'] as int
          : 0,
      totalCount: json['totalCount'] is int ? json['totalCount'] as int : 0,
      libraryId: json['libraryId']?.toString(),
    );
  }
}

/// 在线书阅读历史（`GET /api/reading/online-history`）。
///
/// 后端已按「标题 + 类型」去重、优先挑可用书源，客户端只管展示。
class OnlineHistoryItem {
  const OnlineHistoryItem({
    required this.id,
    required this.title,
    this.author = '',
    this.type = '',
    this.coverUrl = '',
    this.pageCount = 0,
    this.lastReadPage = 0,
    this.lastReadAt,
    this.totalReadTime = 0,
    this.readingStatus = '',
    this.sourceName = '',
    this.inLibrary = false,
  });

  final String id;
  final String title;
  final String author;
  final String type;
  final String coverUrl;
  final int pageCount;
  final int lastReadPage;
  final String? lastReadAt;
  final int totalReadTime;
  final String readingStatus;
  final String sourceName;
  final bool inLibrary;

  bool get isNovel =>
      type.toLowerCase().contains('novel') ||
      type.toLowerCase().contains('text');

  DateTime? get lastReadTime =>
      lastReadAt == null ? null : DateTime.tryParse(lastReadAt!)?.toLocal();

  factory OnlineHistoryItem.fromJson(Map<String, dynamic> json) =>
      OnlineHistoryItem(
        id: '${json['id'] ?? ''}',
        title: _firstString(json, const ['title', 'name']) ?? '未命名',
        author: '${json['author'] ?? ''}',
        type: '${json['type'] ?? ''}',
        coverUrl: '${json['coverUrl'] ?? ''}',
        pageCount: _asInt(json['pageCount']) ?? 0,
        lastReadPage: _asInt(json['lastReadPage']) ?? 0,
        lastReadAt: _firstString(json, const ['lastReadAt']),
        totalReadTime: _asInt(json['totalReadTime']) ?? 0,
        readingStatus: '${json['readingStatus'] ?? ''}',
        sourceName: '${json['sourceName'] ?? ''}',
        inLibrary: json['inLibrary'] == true,
      );
}

/// P10b 阅读记录：本地书、在线书、会话时长合并后的展示模型。
class ReadingRecord {
  const ReadingRecord({
    required this.id,
    required this.title,
    required this.coverUrl,
    this.author = '',
    this.isNovel = false,
    this.isOnline = false,
    this.finished = false,
    this.total = 0,
    this.position = 0,
    this.progress = 0,
    this.duration = 0,
    this.lastReadAt,
    this.sourceName = '',
    this.relativePath = '',
    this.volumeCount = 0,
  });

  final String id;
  final String title;
  final String coverUrl;
  final String author;
  final bool isNovel;
  final bool isOnline;
  final bool finished;
  final int total;
  final int position;
  final double progress;
  final int duration;
  final DateTime? lastReadAt;
  final String sourceName;

  /// 书在书库里的相对路径（`目录/子目录/文件.cbz`）。
  /// 记录页要按系列合并，只能靠它和系列的 `rootRelativePath` 做前缀匹配，
  /// 因为后端单本接口不返回 seriesId。
  final String relativePath;

  /// 系列合并行的总卷数；普通单本记录为 0。
  final int volumeCount;

  /// 这条是不是「整个系列」而不是单卷
  bool get isSeries => id.startsWith('series-');

  /// 去掉 `series-` 前缀的系列 id
  String get seriesId => isSeries ? id.substring(7) : '';

  ReadingRecord copyWith({int? duration}) => ReadingRecord(
    id: id,
    title: title,
    coverUrl: coverUrl,
    author: author,
    isNovel: isNovel,
    isOnline: isOnline,
    finished: finished,
    total: total,
    position: position,
    progress: progress,
    duration: duration ?? this.duration,
    lastReadAt: lastReadAt,
    sourceName: sourceName,
    relativePath: relativePath,
    volumeCount: volumeCount,
  );
}

/// 书架条目。列表和详情共用同一份解析逻辑，详情多出来的字段放在 [ComicDetail]。
class ComicBrief {
  const ComicBrief({
    required this.id,
    required this.title,
    this.author,
    this.pageCount,
    this.chapterCount,
    this.lastReadPage,
    this.positionRatio,
    this.isNovel = false,
    this.isFavorite = false,
    this.readingStatus = '',
    this.lastReadAt,
    this.totalReadTime = 0,
    this.coverAspectRatio,
    this.tags = const <String>[],
    this.comicCount,
    this.coverUrl = '',
    this.relativePath = '',
    this.libraryId = '',
    this.description = '',
    this.genre = '',
    this.publisher = '',
    this.sourceName = '',
  });

  /// 所属书库 ID（详情接口 ComicListItem 带；列表接口可能没有）。
  final String libraryId;

  final String id;
  final String title;
  final String? author;
  final int? pageCount;
  final int? chapterCount;
  final int? lastReadPage;
  final double? positionRatio;
  final bool isNovel;
  final bool isFavorite;
  final String readingStatus;
  final String? lastReadAt;

  /// 后端 `/api/comics` 带的总阅读时长（秒），记录页用它兜底会话聚合。
  final int totalReadTime;
  final double? coverAspectRatio;
  final List<String> tags;

  /// 系列折叠视图（`seriesView=true`）里，同系列会合成一条，
  /// 这条的 [pageCount] 其实是**卷数**，真实卷数在 `comicCount`。
  final int? comicCount;

  /// 这条是不是「系列」而不是单本
  bool get isSeries => id.startsWith('series-');

  /// 去掉 `series-` 前缀后的系列 id，用来跳 P15
  String get seriesId => isSeries ? id.substring(7) : '';

  /// 系列卡角标用；单本卡不用。
  ///
  /// 注意口径：这个数是**卷数**，不是话数。
  /// 后端 `chapterCount` 一直是 null，cbz 漫画的 pages 是纯图片没有章节，
  /// 所以「话」只对 epub 小说有意义（entries 即章节）。
  int get volumeCount => comicCount ?? pageCount ?? 0;

  /// 后端给的封面相对路径。系列条目的封面是系列里第一本的缩略图，
  /// 此时不能再拿 `series-xxx` 去拼缩略图地址。
  final String coverUrl;

  /// 相对书库根的文件路径，系列里的书形如 `目录/目录/文件.cbz`。
  /// 后端单本详情**没有 seriesId**，只能靠它和系列的 `rootRelativePath`
  /// 做前缀匹配来反查「这本书属于哪个系列」。
  final String relativePath;

  /// 单本的简介 / 分类串。系列详情里系列层这两个字段常常是空的
  /// （后端只扫到目录一级），拿首卷的来兜底。
  final String description;
  final String genre;

  /// 原作（出版方）。列表/系列卷接口也会带，用于系列层缺省时退回首卷。
  final String publisher;

  /// 在线书的来源书源名（后端 `metadataSource`，如「笔趣阁」），封面角标用。
  /// 本地书为空串。
  final String sourceName;

  /// 在线书架的书，id 形如 `online:<instanceId>:<base64>`。
  /// 用于封面显示来源角标、点开走在线详情。
  bool get isOnline => id.startsWith('online:');

  int get total => pageCount ?? chapterCount ?? 0;

  /// 进度优先用后端给的比例（小说按章节算，不能拿页数除），
  /// 没有比例再退回 pageCount 相除。
  double get progress {
    final ratio = positionRatio;
    if (ratio != null && ratio > 0) return ratio.clamp(0.0, 1.0);
    if (total <= 0) return 0;
    return ((lastReadPage ?? 0) / total).clamp(0.0, 1.0);
  }

  bool get hasProgress => progress > 0.001;

  bool get isReading => readingStatus == 'reading' || hasProgress;

  /// 收藏这类轻操作用乐观更新时会用到
  ComicBrief copyWith({
    bool? isFavorite,
    double? positionRatio,
    int? lastReadPage,
  }) => ComicBrief(
    id: id,
    title: title,
    author: author,
    pageCount: pageCount,
    chapterCount: chapterCount,
    lastReadPage: lastReadPage ?? this.lastReadPage,
    positionRatio: positionRatio ?? this.positionRatio,
    isNovel: isNovel,
    isFavorite: isFavorite ?? this.isFavorite,
    readingStatus: readingStatus,
    lastReadAt: lastReadAt,
    totalReadTime: totalReadTime,
    coverAspectRatio: coverAspectRatio,
    tags: tags,
    comicCount: comicCount,
    coverUrl: coverUrl,
    relativePath: relativePath,
    libraryId: libraryId,
    description: description,
    genre: genre,
    publisher: publisher,
    sourceName: sourceName,
  );

  factory ComicBrief.fromJson(Map<String, dynamic> json) {
    final type = '${json['type'] ?? json['comicType'] ?? ''}'.toLowerCase();
    return ComicBrief(
      id: '${json['id'] ?? ''}',
      title:
          _firstString(json, const [
            'title',
            'displayLabel',
            'name',
            'filename',
          ]) ??
          '未命名',
      author: _firstString(json, const ['author', 'writer']),
      pageCount: _asInt(json['pageCount']),
      chapterCount: _asInt(json['chapterCount']),
      lastReadPage: _asInt(json['lastReadPage']),
      positionRatio: _asDouble(json['lastReadPositionRatio']),
      isNovel: type.contains('novel') || type.contains('text'),
      isFavorite: json['isFavorite'] == true,
      readingStatus: '${json['readingStatus'] ?? ''}',
      lastReadAt: _firstString(json, const ['lastReadAt']),
      totalReadTime: _asInt(json['totalReadTime']) ?? 0,
      coverAspectRatio: _asDouble(json['coverAspectRatio']),
      tags: _tagNames(json['tags']),
      comicCount: _asInt(json['comicCount']),
      coverUrl: '${json['coverUrl'] ?? ''}',
      relativePath: '${json['relativePath'] ?? ''}',
      libraryId: '${json['libraryId'] ?? ''}',
      description: '${json['description'] ?? ''}',
      genre: '${json['genre'] ?? ''}',
      publisher: '${json['publisher'] ?? ''}',
      sourceName: '${json['metadataSource'] ?? ''}',
    );
  }
}

/// 详情页专用：在 [brief] 之上带简介、分类、文件信息。
class ComicDetail {
  const ComicDetail({
    required this.brief,
    this.description = '',
    this.categories = const <String>[],
    this.year,
    this.publisher,
    this.fileSize,
    this.addedAt,
    this.metadataSource = '',
    this.canManage = false,
    this.canDownload = false,
  });

  final ComicBrief brief;
  final String description;
  final List<String> categories;
  final int? year;
  final String? publisher;
  final int? fileSize;
  final String? addedAt;
  final String metadataSource;
  final bool canManage;
  final bool canDownload;

  factory ComicDetail.fromJson(Map<String, dynamic> json) => ComicDetail(
    brief: ComicBrief.fromJson(json),
    description: _firstString(json, const ['description', 'summary']) ?? '',
    categories: _tagNames(json['categories']),
    year: _asInt(json['year']),
    publisher: _firstString(json, const ['publisher']),
    fileSize: _asInt(json['fileSize']),
    addedAt: _firstString(json, const ['addedAt']),
    metadataSource: _firstString(json, const ['metadataSource']) ?? '',
    canManage: json['canManage'] == true,
    canDownload: json['canDownload'] == true,
  );
}

/// 一页书架数据。后端返回 `{comics, total, page, pageSize, totalPages, hasMore, nextCursor}`。
/// P15 系列摘要，来自 `GET /api/series`。
///
/// 注意：这是**系列**（后端按目录自动识别），不是**合集**（用户手动编排的 group）。
///
/// 后端按「同目录多本」聚成系列，所以 [itemCount] 就是卷数。
/// 封面不用自己拼：后端已经给出 [coverComicId]，用它取缩略图即可。
class SeriesSummary {
  const SeriesSummary({
    required this.id,
    required this.title,
    this.libraryId = '',
    this.coverComicId = '',
    this.rootRelativePath = '',
    this.author = '',
    this.publisher = '',
    this.description = '',
    this.genre = '',
    this.status = '',
    this.itemCount = 0,
    this.completedItemCount = 0,
    this.progressRatio = 0,
    this.totalReadTime = 0,
    this.lastReadAt,
    this.isFavorite = false,
    this.tags = const <String>[],
    this.categories = const <String>[],
    this.fileSize = 0,
  });

  final String id;
  final String title;
  final String libraryId;
  final String coverComicId;

  /// 系列在书库里的根目录路径。反查「某本书属于哪个系列」时，
  /// 拿书的 `relativePath` 和它做前缀匹配即可。
  final String rootRelativePath;
  final String author;
  final String publisher;
  final String description;
  final String genre;

  /// 连载 / 完结，可能为空
  final String status;
  final int itemCount;

  /// 后端统计的「已读完卷数」，不做客户端推算
  final int completedItemCount;

  /// 后端给的「各卷 positionRatio 均值」，即系列整体阅读进度（含读到一半的卷）
  final double progressRatio;

  /// 秒
  final int totalReadTime;
  final String? lastReadAt;
  final bool isFavorite;
  final List<String> tags;

  /// 后端给的分类数组（跟 [genre] 的逗号串二选一用，P6「分类」区块）
  final List<String> categories;

  /// 系列总字节数；0 表示后端没给
  final int fileSize;

  bool get hasProgress =>
      completedItemCount > 0 || progressRatio > 0 || totalReadTime > 0;

  /// 已读话数的整体进度：各卷 positionRatio 之和 / 卷数，读到一半也算。
  /// 书架系列卡与系列详情页共用这一口径；老后端不给这个字段时退回
  /// 「已读完卷数 / 总卷数」。
  double get progress {
    if (progressRatio > 0) return progressRatio.clamp(0.0, 1.0);
    return itemCount <= 0
        ? 0
        : (completedItemCount / itemCount).clamp(0.0, 1.0);
  }

  /// 副标题：`共 12 卷 · 作者 · 出版商`，空项自动省略
  String get subtitle {
    final parts = <String>['共 $itemCount 卷'];
    if (author.isNotEmpty) parts.add(author);
    if (publisher.isNotEmpty) parts.add(publisher);
    return parts.join(' · ');
  }

  factory SeriesSummary.fromJson(Map<String, dynamic> json) => SeriesSummary(
    id: '${json['id'] ?? ''}',
    title: _firstString(json, const ['title', 'name']) ?? '未命名系列',
    libraryId: '${json['libraryId'] ?? ''}',
    coverComicId: '${json['coverComicId'] ?? ''}',
    rootRelativePath: '${json['rootRelativePath'] ?? ''}',
    author: '${json['author'] ?? ''}',
    publisher: '${json['publisher'] ?? ''}',
    description: '${json['description'] ?? ''}',
    genre: '${json['genre'] ?? ''}',
    status: '${json['status'] ?? ''}',
    itemCount: _asInt(json['itemCount']) ?? 0,
    completedItemCount: _asInt(json['completedItemCount']) ?? 0,
    progressRatio: _asDouble(json['progressRatio']) ?? 0,
    totalReadTime: _asInt(json['totalReadTime']) ?? 0,
    lastReadAt: _firstString(json, const ['lastReadAt']),
    isFavorite: json['isFavorite'] == true,
    tags: _tagNames(json['tags']),
    categories: _tagNames(json['categories']),
    fileSize: _asInt(json['fileSize']) ?? 0,
  );
}

/// 系列里的一卷。`comic` 就是普通的书架条目，复用 [ComicBrief] 的解析和进度算法。
class SeriesVolume {
  const SeriesVolume({
    required this.comic,
    this.label = '',
    this.format = '',
    this.sortIndex = 0,
  });

  final ComicBrief comic;

  /// 后端给的显示名（通常带卷号），为空时退回书名
  final String label;
  final String format;
  final int sortIndex;

  String get title => comic.title;

  factory SeriesVolume.fromJson(Map<String, dynamic> json) {
    final raw = json['comic'];
    return SeriesVolume(
      comic: ComicBrief.fromJson(
        raw is Map<String, dynamic> ? raw : const <String, dynamic>{},
      ),
      label: '${json['displayLabel'] ?? ''}',
      format: '${json['format'] ?? ''}',
      sortIndex: _asInt(json['sortIndex']) ?? 0,
    );
  }
}

/// `GET /api/series/:id`：系列信息 + 全部卷。
///
/// 后端会按 section 分组返回，这里摊平成一条卷列表 —— 客户端目前只按卷序展示，
/// 分组信息（[sectionCount]）留在 [SeriesSummary] 里，将来要做分章再展开。
class SeriesDetail {
  const SeriesDetail({
    required this.series,
    this.volumes = const <SeriesVolume>[],
  });

  final SeriesSummary series;
  final List<SeriesVolume> volumes;

  /// 下一本该读的：第一本没读完的，全读完就是最后一本
  SeriesVolume? get nextUp {
    for (final v in volumes) {
      if (v.comic.progress < 0.999) return v;
    }
    return volumes.isEmpty ? null : volumes.last;
  }

  static const empty = SeriesDetail(
    series: SeriesSummary(id: '', title: ''),
  );

  factory SeriesDetail.fromJson(Map<String, dynamic> json) {
    final rawSeries = json['series'];
    final series = SeriesSummary.fromJson(
      rawSeries is Map<String, dynamic> ? rawSeries : const <String, dynamic>{},
    );
    final volumes = <SeriesVolume>[];
    final sections = json['sections'];
    if (sections is List) {
      for (final sec in sections.whereType<Map<String, dynamic>>()) {
        final items = sec['items'];
        if (items is List) {
          volumes.addAll(
            items.whereType<Map<String, dynamic>>().map(SeriesVolume.fromJson),
          );
        }
      }
    }
    final loose = json['unsectioned'];
    if (loose is List) {
      volumes.addAll(
        loose.whereType<Map<String, dynamic>>().map(SeriesVolume.fromJson),
      );
    }
    volumes.sort((a, b) => a.sortIndex.compareTo(b.sortIndex));
    return SeriesDetail(series: series, volumes: volumes);
  }
}

/// 一本书在所属系列里的位置（P8 工具栏的「上一话 / 下一话」）。
///
/// 后端单本详情没有 seriesId，所以这个对象是客户端反查出来的：
/// 用书的 `relativePath` 和系列的 `rootRelativePath` 做前缀匹配定位系列，
/// 再拉系列详情拿到按 `sortIndex` 排好的卷列表。
///
/// [volumes] 为空表示这本书不属于任何系列（单本），
/// 此时工具栏不显示上下话按钮。
class SeriesNav {
  const SeriesNav({
    required this.seriesId,
    required this.seriesTitle,
    required this.volumes,
    this.currentIndex = -1,
  });

  final String seriesId;
  final String seriesTitle;

  /// 按卷序排好的全部卷
  final List<SeriesVolume> volumes;

  /// 当前书在 [volumes] 里的下标；-1 表示不在系列里
  final int currentIndex;

  /// 没有任何可导航的上下文
  bool get isEmpty => volumes.isEmpty || currentIndex < 0;

  /// 有上下话可跳
  bool get canNavigate => volumes.isNotEmpty && currentIndex >= 0;

  /// 是否系列漫画（属于某个系列）
  bool get hasSeries => seriesId.isNotEmpty && volumes.isNotEmpty;

  SeriesVolume? get current =>
      (currentIndex >= 0 && currentIndex < volumes.length)
      ? volumes[currentIndex]
      : null;

  /// 上一话（上一卷）；已经在第一卷或不属于系列时为 null
  SeriesVolume? get previous =>
      (currentIndex > 0 && currentIndex - 1 < volumes.length)
      ? volumes[currentIndex - 1]
      : null;

  /// 下一话（下一卷）；已经在最后一卷或不属于系列时为 null
  SeriesVolume? get next =>
      (currentIndex >= 0 && currentIndex + 1 < volumes.length)
      ? volumes[currentIndex + 1]
      : null;

  static const empty = SeriesNav(
    seriesId: '',
    seriesTitle: '',
    volumes: <SeriesVolume>[],
  );
}

class ComicPage {
  const ComicPage({
    required this.items,
    required this.total,
    required this.page,
    required this.hasMore,
    this.nextCursor,
  });

  final List<ComicBrief> items;
  final int total;
  final int page;
  final bool hasMore;
  final String? nextCursor;

  static const empty = ComicPage(
    items: <ComicBrief>[],
    total: 0,
    page: 1,
    hasMore: false,
  );
}

/// P3 筛选页的一个可选分面项（标签 / 分类 / 原作）。
///
/// [key] 是传给后端的值（标签名、分类 slug、原作名），[name] 是界面显示的文字。
class FacetItem {
  const FacetItem({
    required this.key,
    required this.name,
    this.count = 0,
    this.color = '',
    this.icon = '',
  });

  final String key;
  final String name;
  final int count;

  /// 标签颜色（后端 Tag 表），分类 emoji。
  final String color;
  final String icon;

  static const empty = <FacetItem>[];

  factory FacetItem.fromJson(
    Map<String, dynamic> json, {
    String keyField = 'name',
  }) {
    final name = '${json['name'] ?? json[keyField] ?? ''}';
    return FacetItem(
      key: '${json[keyField] ?? name}',
      name: name,
      count: _asInt(json['count']) ?? 0,
      color: '${json['color'] ?? ''}',
      icon: '${json['icon'] ?? ''}',
    );
  }
}

/// 系列列表的一页，字段与 [ComicPage] 对齐，方便两个页面共用翻页逻辑。
/// 一条推荐（`GET /api/recommendations` 的 recommendations 元素）。
class RecommendationItem {
  const RecommendationItem({
    required this.id,
    required this.title,
    this.author = '',
    this.genre = '',
    this.coverUrl = '',
    this.reasons = const <String>[],
    this.aiReason = '',
    this.score = 0,
  });

  factory RecommendationItem.fromJson(Map<String, dynamic> j) =>
      RecommendationItem(
        id: '${j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        author: '${j['author'] ?? ''}',
        genre: '${j['genre'] ?? ''}',
        coverUrl: '${j['coverUrl'] ?? ''}',
        reasons: (j['reasons'] as List<dynamic>? ?? const <dynamic>[])
            .map((e) => '$e')
            .toList(),
        aiReason: '${j['aiReason'] ?? ''}',
        score: (j['score'] as num?)?.toDouble() ?? 0,
      );

  final String id;
  final String title;
  final String author;
  final String genre;

  /// 相对路径（`/api/comics/.../thumbnail`），要拼成完整地址再取图
  final String coverUrl;

  /// 推荐理由的机器标识（tag_match / same_author…），展示名在 UI 层映射
  final List<String> reasons;

  /// AI 生成的自然语言推荐理由，可能为空
  final String aiReason;
  final double score;
}

class SeriesPage {
  const SeriesPage({
    required this.items,
    required this.total,
    required this.page,
    required this.hasMore,
  });

  final List<SeriesSummary> items;
  final int total;
  final int page;
  final bool hasMore;

  static const empty = SeriesPage(
    items: <SeriesSummary>[],
    total: 0,
    page: 1,
    hasMore: false,
  );
}

/// 合集（后端 `/api/groups`）。
///
/// **和「系列」是两套东西，别混**：
/// - 系列 `/api/series`：后端扫目录自动识别出来的「同一部作品的各卷」，
///   一部作品一个系列，卷是它的成员，不能跨作品。
/// - 合集 `/api/groups`：用户（网页端）手动建的集合，可以往里丢漫画、小说、
///   甚至整个系列，跨作品混装，就是个自定义书单。有名字、封面、简介、标签。
///
/// 网页端左侧菜单的「合集管理」就是后者，返回体在 `groups` 字段里。
class ComicGroup {
  const ComicGroup({
    required this.id,
    required this.name,
    this.coverUrl = '',
    this.comicCount = 0,
    this.contentType = '',
    this.description = '',
    this.author = '',
    this.tags = '',
    this.shelfSeries = false,
    this.sortOrder = 0,
  });

  final int id;
  final String name;

  /// 相对路径，前端自己拼 baseUrl 并带 Cookie 取图
  final String coverUrl;

  /// 合集里有多少本（系列的成员按卷计，后端已算好）
  final int comicCount;

  /// `comic` / `novel` / 空（混装或后端没判定）
  final String contentType;
  final String description;
  final String author;

  /// 后端给的是逗号串，不是数组
  final String tags;

  /// 网页端可把合集当作「书架上的一个系列」显示
  final bool shelfSeries;
  final int sortOrder;

  bool get hasCover => coverUrl.trim().isNotEmpty;

  /// 类型标签：漫画 / 小说 / 混装
  String get typeLabel {
    switch (contentType) {
      case 'comic':
        return '漫画';
      case 'novel':
        return '小说';
      default:
        return '混装';
    }
  }

  /// 卡片副标题：`3 本 · 漫画`
  String get subtitle => '$comicCount 本 · $typeLabel';

  factory ComicGroup.fromJson(Map<String, dynamic> json) => ComicGroup(
    id: _asInt(json['id']) ?? 0,
    name: _firstString(json, const ['name', 'title']) ?? '未命名合集',
    coverUrl: '${json['coverUrl'] ?? ''}',
    comicCount: _asInt(json['comicCount']) ?? 0,
    contentType: '${json['contentType'] ?? ''}',
    description: '${json['description'] ?? ''}',
    author: '${json['author'] ?? ''}',
    tags: '${json['tags'] ?? ''}',
    shelfSeries: json['shelfSeries'] == true,
    sortOrder: _asInt(json['sortOrder']) ?? 0,
  );
}

/// 合集详情：合集本身 + 里面装的单本 + 里面装的系列。
///
/// 后端一个合集可以同时放「单本」和「系列」，两者分开返回：
/// `comics` 是单本数组，`seriesList` 是系列数组。
class ComicGroupDetail {
  const ComicGroupDetail({
    required this.group,
    this.comics = const <ComicBrief>[],
    this.series = const <SeriesSummary>[],
  });

  final ComicGroup group;
  final List<ComicBrief> comics;
  final List<SeriesSummary> series;

  int get totalCount => comics.length + series.length;
  bool get isEmpty => totalCount == 0;

  /// 详情接口（`/api/groups/:id`）不返回 `contentType`，只能按里面的书推断，
  /// 否则标题会写成「混装」——列表页同一个合集却写「漫画」，两处打架。
  String get contentType {
    if (group.contentType.isNotEmpty) return group.contentType;
    if (comics.isEmpty) return '';
    final novels = comics.where((c) => c.isNovel).length;
    if (novels == 0) return 'comic';
    if (novels == comics.length) return 'novel';
    return '';
  }

  String get typeLabel => switch (contentType) {
    'comic' => '漫画',
    'novel' => '小说',
    _ => '混装',
  };

  factory ComicGroupDetail.fromJson(Map<String, dynamic> json) {
    final rawComics = json['comics'];
    final rawSeries = json['seriesList'] ?? json['series'];
    return ComicGroupDetail(
      group: ComicGroup.fromJson(json),
      comics: rawComics is List
          ? rawComics
                .whereType<Map<String, dynamic>>()
                .map(ComicBrief.fromJson)
                .where((c) => c.id.isNotEmpty)
                .toList(growable: false)
          : const <ComicBrief>[],
      series: rawSeries is List
          ? rawSeries
                .whereType<Map<String, dynamic>>()
                .map(SeriesSummary.fromJson)
                .where((s) => s.id.isNotEmpty)
                .toList(growable: false)
          : const <SeriesSummary>[],
    );
  }
}

const Object _unset = Object();

/// 书架筛选条件。做成不可变对象，方便当缓存 key 和「是否变化」的比较依据。
class ComicFilter {
  const ComicFilter({
    this.kind = ComicKind.all,
    this.favoritesOnly = false,
    this.status,
    this.sort = ComicSort.addedAt,
    this.tags = const <String>[],
    this.tagNames = const <String>[],
    this.category,
    this.author,
    this.publisher,
    this.scopeName,
    this.libraryIds = const <String>[],
  });

  final ComicKind kind;
  final bool favoritesOnly;

  /// 阅读状态（原型 P3 的「未读 / 在读 / 已读」），null = 不限
  final ReadingStatus? status;
  final ComicSort sort;

  /// 排序是否仍是默认（最近添加）。用于判断「是否额外应用了排序」。
  bool get isDefaultSort => sort == ComicSort.addedAt;

  /// 标签可以多选，后端 `tags=a,b` 是「同时拥有全部所选标签」（AND）语义，
  /// 传重复名字前会去重，所以这里只做简单的名字列表。
  final List<String> tags;

  /// 标签给人看的名字，和 [tags] 一一对应。标签的 key 就是名字，
  /// 分成两个字段只是为了和分类/原作（key 是 slug）保持同一套展示逻辑。
  final List<String> tagNames;

  /// 以下三个是「从详情页点分类/作者/原作跳过来」的收窄条件，
  /// 后端列表接口原生支持（category / author / publisher）。
  final String? category;
  final String? author;
  final String? publisher;

  /// 收窄条件给人看的名字。后端 `category` 要传 slug（`custom-1796…`）、
  /// `tags` 要传 tag 名，直接把原始值显示出来很难看，所以由调用方
  /// 从分面接口把 `name` 一起带过来。只影响展示，不参与查询、不参与 `==`。
  final String? scopeName;

  /// P2 的「浏览书库」：空表示全部书库，否则后端 `libraryIds=a,b`
  final List<String> libraryIds;

  bool get hasLibrary => libraryIds.isNotEmpty;

  bool get hasScope =>
      tags.isNotEmpty ||
      category != null ||
      author != null ||
      publisher != null;

  /// 标签的展示名（已选多个时只显示第一个 + 剩余数量）
  String? get tagLabel {
    if (tags.isEmpty) return null;
    final names = tagNames.isEmpty ? tags : tagNames;
    return names.length == 1
        ? '标签 · ${names.first}'
        : '标签 · ${names.first} +${names.length - 1}';
  }

  /// 收窄条件的中文描述，用在书架的筛选条上
  String? get scopeLabel {
    final String kindLabel;
    if (category != null) {
      kindLabel = '分类';
    } else if (author != null) {
      kindLabel = '作者';
    } else if (publisher != null) {
      kindLabel = '原作';
    } else {
      return null;
    }
    final raw = (category ?? author ?? publisher)!;
    final shown = (scopeName != null && scopeName!.isNotEmpty)
        ? scopeName!
        : raw;
    return '$kindLabel · $shown';
  }

  ComicFilter copyWith({
    ComicKind? kind,
    bool? favoritesOnly,
    Object? status = _unset,
    ComicSort? sort,
    List<String>? libraryIds,
  }) => ComicFilter(
    kind: kind ?? this.kind,
    favoritesOnly: favoritesOnly ?? this.favoritesOnly,
    status: status == _unset ? this.status : status as ReadingStatus?,
    sort: sort ?? this.sort,
    tags: tags,
    tagNames: tagNames,
    category: category,
    author: author,
    publisher: publisher,
    scopeName: scopeName,
    libraryIds: libraryIds ?? this.libraryIds,
  );

  /// 改分面条件。`null` 表示清空，所以不能直接用 `??` —— 用哨兵值区分
  /// 「没传」和「显式传 null」。
  ComicFilter withScope({
    Object? category = _unset,
    Object? author = _unset,
    Object? publisher = _unset,
    String? name,
  }) {
    final nextCategory = category == _unset
        ? this.category
        : category as String?;
    final nextAuthor = author == _unset ? this.author : author as String?;
    final nextPublisher = publisher == _unset
        ? this.publisher
        : publisher as String?;
    final stillScoped =
        nextCategory != null || nextAuthor != null || nextPublisher != null;
    return ComicFilter(
      kind: kind,
      favoritesOnly: favoritesOnly,
      status: status,
      sort: sort,
      tags: tags,
      tagNames: tagNames,
      category: nextCategory,
      author: nextAuthor,
      publisher: nextPublisher,
      // 条件被清空时把显示名一起丢掉，免得下次进来还挂着旧名字
      scopeName: stillScoped ? (name ?? scopeName) : null,
      libraryIds: libraryIds,
    );
  }

  /// 整组替换标签（多选）。传空列表就是「不限标签」。
  ComicFilter withTags(List<String> names) {
    final clean = <String>[];
    for (final n in names) {
      final t = n.trim();
      if (t.isNotEmpty && !clean.contains(t)) clean.add(t);
    }
    return ComicFilter(
      kind: kind,
      favoritesOnly: favoritesOnly,
      status: status,
      sort: sort,
      tags: clean,
      tagNames: clean,
      category: category,
      author: author,
      publisher: publisher,
      scopeName: scopeName,
      libraryIds: libraryIds,
    );
  }

  /// 只清掉收窄条件，其余筛选保留
  ComicFilter clearScope() => ComicFilter(
    kind: kind,
    favoritesOnly: favoritesOnly,
    status: status,
    sort: sort,
    libraryIds: libraryIds,
  );

  /// 切换某一个标签（多选开关用）
  ComicFilter toggleTag(String name) {
    final next = <String>[...tags];
    if (!next.remove(name)) next.add(name);
    return withTags(next);
  }

  /// 后端 `contentType` 取值：comic / novel / 空
  String? get contentType => switch (kind) {
    ComicKind.all => null,
    ComicKind.comic => 'comic',
    ComicKind.novel => 'novel',
  };

  @override
  bool operator ==(Object other) =>
      other is ComicFilter &&
      other.kind == kind &&
      other.favoritesOnly == favoritesOnly &&
      other.status == status &&
      other.sort == sort &&
      _sameIds(other.tags, tags) &&
      other.category == category &&
      other.author == author &&
      other.publisher == publisher &&
      _sameIds(other.libraryIds, libraryIds);

  static bool _sameIds(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    kind,
    favoritesOnly,
    status,
    sort,
    Object.hashAll(tags),
    category,
    author,
    publisher,
    Object.hashAll(libraryIds),
  );
}

enum ComicKind {
  all('全部'),
  comic('漫画'),
  novel('小说');

  const ComicKind(this.label);
  final String label;
}

/// 后端 `readingStatus` 的取值：`want | reading | finished`（另有 `shelved`）。
enum ReadingStatus {
  want('want', '未读'),
  reading('reading', '在读'),
  finished('finished', '已读');

  const ReadingStatus(this.value, this.label);

  /// 传给后端的原始值
  final String value;

  /// 界面上显示的中文
  final String label;

  static ReadingStatus? fromValue(String? raw) {
    for (final s in values) {
      if (s.value == raw) return s;
    }
    return null;
  }
}

enum ComicSort {
  title('标题', 'title', 'asc'),
  addedAt('最近添加', 'addedAt', 'desc'),
  lastReadAt('最近阅读', 'lastReadAt', 'desc'),
  pageCount('页数最多', 'pageCount', 'desc');

  const ComicSort(this.label, this.field, this.order);
  final String label;
  final String field;
  final String order;
}

/// 目录条目。漫画里一条 = 一页，小说里一条 = 一章。
///
/// 后端 `GET /api/comics/:id/pages` 返回的 `pages[]` 就是它，
/// `index` 是 0 基下标，也是 `/page/:pageIndex` 与进度接口用的值。
class PageEntry {
  const PageEntry({
    required this.index,
    required this.name,
    this.title = '',
    this.url,
    this.level = 0,
    this.hasChildren = false,
  });

  final int index;
  final String name;
  final String title;
  final String? url;
  final int level;
  final bool hasChildren;

  /// 优先用后端给的章节标题，没有就退化成文件名
  String get label => title.isNotEmpty ? title : name;

  factory PageEntry.fromJson(Map<String, dynamic> json) => PageEntry(
    index: _asInt(json['index']) ?? 0,
    name: _firstString(json, const ['name']) ?? '',
    title: _firstString(json, const ['title']) ?? '',
    url: _firstString(json, const ['url']),
    level: _asInt(json['level']) ?? 0,
    hasChildren: json['hasChildren'] == true,
  );
}

/// `GET /api/comics/:id/pages` 的完整结果。
class ComicPages {
  const ComicPages({
    required this.comicId,
    required this.title,
    required this.totalPages,
    required this.entries,
    this.isNovel = false,
    this.isPdf = false,
  });

  final String comicId;
  final String title;
  final int totalPages;
  final List<PageEntry> entries;
  final bool isNovel;
  final bool isPdf;

  static const empty = ComicPages(
    comicId: '',
    title: '',
    totalPages: 0,
    entries: <PageEntry>[],
  );

  factory ComicPages.fromJson(Map<String, dynamic> json) {
    final raw = json['pages'];
    final entries = <PageEntry>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map<String, dynamic>) entries.add(PageEntry.fromJson(e));
      }
    }
    return ComicPages(
      comicId: '${json['comicId'] ?? ''}',
      title: _firstString(json, const ['title']) ?? '',
      totalPages: _asInt(json['totalPages']) ?? entries.length,
      entries: entries,
      isNovel: json['isNovel'] == true,
      isPdf: json['isPdf'] == true,
    );
  }
}

/// 书签。后端 `pageIndex` / `chapterIndex` 二选一，都是 0 基。
class ReadingBookmark {
  const ReadingBookmark({
    required this.id,
    this.pageIndex,
    this.chapterIndex,
    this.positionRatio = 0,
    this.chapterTitle = '',
    this.name = '',
    this.note = '',
  });

  final String id;
  final int? pageIndex;
  final int? chapterIndex;
  final double positionRatio;
  final String chapterTitle;
  final String name;
  final String note;

  /// 书签落在哪一条目录项上
  int get index => pageIndex ?? chapterIndex ?? 0;

  factory ReadingBookmark.fromJson(Map<String, dynamic> json) =>
      ReadingBookmark(
        id: '${json['id'] ?? ''}',
        pageIndex: _asInt(json['pageIndex']),
        chapterIndex: _asInt(json['chapterIndex']),
        positionRatio: _asDouble(json['positionRatio']) ?? 0,
        chapterTitle: _firstString(json, const ['chapterTitle']) ?? '',
        name: _firstString(json, const ['name']) ?? '',
        note: _firstString(json, const ['note']) ?? '',
      );
}

/// 单章正文。`GET /api/comics/:id/chapter/:index` 的返回。
///
/// EPUB/MOBI/AZW3/HTML 回来的是 `text/html`（章节 body 片段），
/// TXT 是 `text/plain`。客户端统一过一次清洗再分页。
class ChapterContent {
  const ChapterContent({
    required this.content,
    this.title = '',
    this.mimeType = 'text/plain; charset=utf-8',
  });

  final String content;
  final String title;
  final String mimeType;

  bool get isHtml => mimeType.contains('html');

  factory ChapterContent.fromJson(Map<String, dynamic> json) => ChapterContent(
    content: '${json['content'] ?? ''}',
    title: _firstString(json, const ['title']) ?? '',
    mimeType:
        _firstString(json, const ['mimeType']) ?? 'text/plain; charset=utf-8',
  );
}

/// 全书搜索的一处命中（后端 `/api/comics/:id/search` 按「章」聚合）。
class NovelSearchHit {
  const NovelSearchHit({
    required this.chapterIndex,
    required this.chapterTitle,
    required this.matchText,
    required this.matchCount,
  });

  /// 0 基章节下标，和阅读器的 `_chapter` 对齐
  final int chapterIndex;
  final String chapterTitle;

  /// 命中位置前后的片段
  final String matchText;
  final int matchCount;

  factory NovelSearchHit.fromJson(Map<String, dynamic> json) => NovelSearchHit(
    chapterIndex: _asInt(json['chapterIndex']) ?? 0,
    chapterTitle: _firstString(json, const ['chapterTitle']) ?? '',
    matchText: _firstString(json, const ['matchText']) ?? '',
    matchCount: _asInt(json['matchCount']) ?? 1,
  );
}

/// 全书搜索结果。后端边扫边返回，一次最多 500 条章节命中。
class NovelBookSearch {
  const NovelBookSearch({
    required this.query,
    required this.totalChapters,
    required this.matchedChapters,
    required this.totalMatches,
    required this.truncated,
    required this.results,
  });

  final String query;
  final int totalChapters;
  final int matchedChapters;
  final int totalMatches;
  final bool truncated;
  final List<NovelSearchHit> results;

  static const empty = NovelBookSearch(
    query: '',
    totalChapters: 0,
    matchedChapters: 0,
    totalMatches: 0,
    truncated: false,
    results: <NovelSearchHit>[],
  );

  factory NovelBookSearch.fromJson(Map<String, dynamic> json) {
    final raw = json['results'];
    final list = <NovelSearchHit>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>)
          list.add(NovelSearchHit.fromJson(item));
      }
    }
    return NovelBookSearch(
      query: _firstString(json, const ['query']) ?? '',
      totalChapters: _asInt(json['totalChapters']) ?? 0,
      matchedChapters: _asInt(json['matchedChapters']) ?? 0,
      totalMatches: _asInt(json['totalMatches']) ?? 0,
      truncated: json['truncated'] == true,
      results: list,
    );
  }
}

// ---------------------------------------------------------------- 在线书源（P5）

/// `GET /api/sources/instances` 里的一条书源实例。
///
/// 只有启用中的实例会出现在 `/api/sources` 的返回里，所以这里的 [enabled]
/// 基本都是 true；留着是为了和网页端的书源管理对齐。
class SourceInstance {
  const SourceInstance({
    required this.id,
    required this.name,
    required this.group,
    required this.enabled,
    required this.adult,
    required this.capabilities,
    this.provider = '',
    this.baseUrl = '',
    this.failures = 0,
    this.lastError = '',
  });

  final String id;
  final String name;
  final String group;
  final bool enabled;
  final bool adult;
  final List<String> capabilities;
  final String provider;
  final String baseUrl;

  /// 搜索健康：连续失败次数（管理页展示，0 = 正常）
  final int failures;
  final String lastError;

  bool get canSearch => capabilities.contains('search');
  bool get canExplore => capabilities.contains('explore');

  factory SourceInstance.fromJson(Map<String, dynamic> json) {
    final caps = json['capabilities'];
    final health = json['health'];
    return SourceInstance(
      id: _firstString(json, const ['id']) ?? '',
      name: _firstString(json, const ['name']) ?? '未命名书源',
      group: _firstString(json, const ['group']) ?? '',
      enabled: json['enabled'] != false,
      adult: json['adult'] == true,
      capabilities: caps is List
          ? caps.whereType<String>().toList(growable: false)
          : const <String>[],
      provider: _firstString(json, const ['provider']) ?? '',
      baseUrl: _firstString(json, const ['baseUrl']) ?? '',
      failures: health is Map
          ? (_asInt(health['consecutiveFailures']) ?? 0)
          : 0,
      lastError: health is Map<String, dynamic>
          ? (_firstString(health, const ['lastError']) ?? '')
          : '',
    );
  }
}

/// 书源分组（管理页）。
class SourceGroupInfo {
  const SourceGroupInfo({
    required this.name,
    required this.count,
    required this.total,
    required this.disabled,
  });

  final String name;
  final int count; // 启用数
  final int total;
  final int disabled;

  factory SourceGroupInfo.fromJson(Map<String, dynamic> json) =>
      SourceGroupInfo(
        name: _firstString(json, const ['name']) ?? '',
        count: _asInt(json['count']) ?? 0,
        total: _asInt(json['total']) ?? 0,
        disabled: _asInt(json['disabled']) ?? 0,
      );
}

/// 发现页分类：`GET /api/sources/instances/:id/explore`
class ExploreCategory {
  const ExploreCategory({required this.title, required this.url});

  final String title;
  final String url;

  factory ExploreCategory.fromJson(Map<String, dynamic> json) =>
      ExploreCategory(
        title: _firstString(json, const ['title', 'name']) ?? '',
        url: _firstString(json, const ['url']) ?? '',
      );
}

/// 在线书。字段和后端 `source.Book` 一一对应，[id] 是**源站自己的**地址或编号，
/// 不是虚拟 ID —— 虚拟 ID 要由实例 ID + 这个 ref 拼出来（见 [virtualId]）。
class OnlineBook {
  const OnlineBook({
    required this.id,
    required this.title,
    required this.author,
    required this.description,
    required this.coverUrl,
    required this.type,
    required this.sourceId,
  });

  final String id;
  final String title;
  final String author;
  final String description;
  final String coverUrl;
  final String type; // novel | comic
  final String sourceId;

  bool get isNovel => type != 'comic';

  factory OnlineBook.fromJson(Map<String, dynamic> json) {
    return OnlineBook(
      id: _firstString(json, const ['id', 'ref']) ?? '',
      title: _firstString(json, const ['title', 'name']) ?? '未知书名',
      author: _firstString(json, const ['author']) ?? '',
      description: _firstString(json, const ['description', 'intro']) ?? '',
      coverUrl: _firstString(json, const ['coverUrl', 'cover']) ?? '',
      type: _firstString(json, const ['type']) ?? 'novel',
      sourceId: _firstString(json, const ['sourceId']) ?? '',
    );
  }
}

/// 一本书在某个书源里的命中记录（搜索结果、换源列表共用）。
class OnlineHit {
  const OnlineHit({
    required this.instanceId,
    required this.instanceName,
    required this.book,
    required this.inLibrary,
    required this.latencyMs,
    required this.latestChapter,
    required this.chapterCount,
  });

  final String instanceId;
  final String instanceName;
  final OnlineBook book;
  final bool inLibrary;

  /// 该源近期的平均响应时间，0 = 从没答过（排序时垫底）
  final int latencyMs;

  /// 换源面板才有的目录信息；搜索结果里是空的
  final String latestChapter;
  final int chapterCount;

  /// 后端 `/api/sources/*` 系列接口都吃这个 ID（`online:<实例>:<base64 ref>`）
  String get virtualId => onlineVirtualId(instanceId, book.id);

  factory OnlineHit.fromJson(Map<String, dynamic> json) {
    final rawBook = json['book'];
    return OnlineHit(
      instanceId: _firstString(json, const ['instanceId']) ?? '',
      instanceName: _firstString(json, const ['instanceName']) ?? '',
      book: rawBook is Map<String, dynamic>
          ? OnlineBook.fromJson(rawBook)
          : OnlineBook.fromJson(json),
      inLibrary: json['inLibrary'] == true,
      latencyMs: _asInt(json['latencyMs']) ?? 0,
      latestChapter: _firstString(json, const ['latestChapter']) ?? '',
      chapterCount: _asInt(json['chapterCount']) ?? 0,
    );
  }
}

/// 一本书 + 它在各源的命中。后端跨源搜索会把同一个作品合并成一条，
/// [sources] 就是「命中 N 个源」里的那 N 个。
class OnlineGroup {
  const OnlineGroup({
    required this.key,
    required this.title,
    required this.author,
    required this.description,
    required this.coverUrl,
    required this.type,
    required this.relevance,
    required this.sources,
  });

  final String key;
  final String title;
  final String author;
  final String description;
  final String coverUrl;
  final String type;

  /// `low` = 标题和作者都没提到关键词，是站点自己的模糊结果
  final String relevance;
  final List<OnlineHit> sources;

  bool get isLowRelevance => relevance == 'low';
  bool get isNovel => type != 'comic';

  /// 第一个源的封面；合集本身没封面时用它
  String get cover => coverUrl.isNotEmpty
      ? coverUrl
      : (sources.isEmpty ? '' : sources.first.book.coverUrl);

  bool get inLibrary => sources.any((h) => h.inLibrary);

  factory OnlineGroup.fromJson(Map<String, dynamic> json) {
    final rawSources = json['sources'];
    final sources = <OnlineHit>[];
    if (rawSources is List) {
      for (final item in rawSources) {
        if (item is Map<String, dynamic>) sources.add(OnlineHit.fromJson(item));
      }
    }
    return OnlineGroup(
      key: _firstString(json, const ['key']) ?? '',
      title: _firstString(json, const ['title']) ?? '未知书名',
      author: _firstString(json, const ['author']) ?? '',
      description: _firstString(json, const ['description']) ?? '',
      coverUrl: _firstString(json, const ['coverUrl']) ?? '',
      type: _firstString(json, const ['type']) ?? 'novel',
      relevance: _firstString(json, const ['relevance']) ?? '',
      sources: sources,
    );
  }
}

/// 后端虚拟 ID：`online:<实例ID>:<base64url(bookRef)>`（无 padding）。
///
/// 客户端只能在前端拼，因为搜索结果里的 `book.id` 是源站原始地址。
/// base64url 必须去掉 `=`，后端的 `ParseVirtualID` 用的是 RawURLEncoding。
String onlineVirtualId(String instanceId, String bookRef) {
  final encoded = base64Url.encode(utf8.encode(bookRef)).replaceAll('=', '');
  return 'online:$instanceId:$encoded';
}

/// 在线书「缓存全本」后台任务进度（`/api/sources/chapters/cache/:id`）。
class OnlineCacheJob {
  const OnlineCacheJob({
    this.status = '',
    this.total = 0,
    this.done = 0,
    this.failed = 0,
    this.message = '',
  });

  final String status; // running | done | failed | cancelled
  final int total;
  final int done;
  final int failed;
  final String message;

  bool get isRunning => status == 'running';

  factory OnlineCacheJob.fromJson(Map<String, dynamic> json) => OnlineCacheJob(
    status: '${json['status'] ?? ''}',
    total: _asInt(json['total']) ?? 0,
    done: _asInt(json['done']) ?? 0,
    failed: _asInt(json['failed']) ?? 0,
    message: '${json['message'] ?? ''}',
  );
}

/// 在线书「导出到书库」后台任务进度（`/api/sources/import/:id`）。
class OnlineImportJob {
  const OnlineImportJob({
    this.status = '',
    this.stage = '',
    this.total = 0,
    this.done = 0,
    this.failed = 0,
    this.format = '',
    this.libraryId = '',
    this.newComicId = '',
    this.targetPath = '',
    this.message = '',
  });

  final String status; // running | done | failed | cancelled
  final String stage; // fetching | merging | writing | scanning | finished
  final int total;
  final int done;
  final int failed;
  final String format;
  final String libraryId;
  final String newComicId;
  final String targetPath;
  final String message;

  bool get isRunning => status == 'running';

  factory OnlineImportJob.fromJson(Map<String, dynamic> json) =>
      OnlineImportJob(
        status: '${json['status'] ?? ''}',
        stage: '${json['stage'] ?? ''}',
        total: _asInt(json['total']) ?? 0,
        done: _asInt(json['done']) ?? 0,
        failed: _asInt(json['failed']) ?? 0,
        format: '${json['format'] ?? ''}',
        libraryId: '${json['libraryId'] ?? ''}',
        newComicId: '${json['newComicId'] ?? ''}',
        targetPath: '${json['targetPath'] ?? ''}',
        message: '${json['message'] ?? ''}',
      );
}

/// 一条只读分享链接（`GET /api/comics/:id/share` / `GET /api/series/:id/share`）。
///
/// `id` 本身就是 URL 里的 token（形如 `sh_...`），分享地址拼成
/// `{baseUrl}/share/{id}`；系列分享时 [seriesId] 有值，单本分享为空。
class ComicShare {
  const ComicShare({
    required this.id,
    this.comicId = '',
    this.seriesId = '',
    this.targetType = '',
    this.createdBy = '',
    this.createdByName = '',
    this.enabled = true,
    this.allowDownload = false,
    this.expiresAt,
    this.viewCount = 0,
    this.lastViewedAt,
    this.createdAt = '',
    this.comicTitle = '',
    this.comicAuthor = '',
    this.comicAvailable = true,
  });

  final String id;
  final String comicId;
  final String seriesId;
  final String targetType;
  final String createdBy;
  final String createdByName;
  final bool enabled;
  final bool allowDownload;
  final String? expiresAt;
  final int viewCount;
  final String? lastViewedAt;
  final String createdAt;
  final String comicTitle;
  final String comicAuthor;
  final bool comicAvailable;

  bool get isExpired {
    final raw = expiresAt;
    if (raw == null || raw.isEmpty) return false;
    final t = DateTime.tryParse(raw);
    return t != null && !t.toLocal().isAfter(DateTime.now());
  }

  /// 链接当前是否还能打开
  bool get usable => enabled && comicAvailable && !isExpired;

  /// 列表展示的状态文案
  String get stateLabel {
    if (!comicAvailable) return '内容已删除';
    if (!enabled) return '已停用';
    if (isExpired) return '已过期';
    return '有效';
  }

  factory ComicShare.fromJson(Map<String, dynamic> json) => ComicShare(
    id: '${json['id'] ?? ''}',
    comicId: '${json['comicId'] ?? ''}',
    seriesId: '${json['seriesId'] ?? ''}',
    targetType: '${json['targetType'] ?? ''}',
    createdBy: '${json['createdBy'] ?? ''}',
    createdByName: '${json['createdByName'] ?? ''}',
    enabled: json['enabled'] != false,
    allowDownload: json['allowDownload'] == true,
    expiresAt: _firstString(json, const ['expiresAt']),
    viewCount: _asInt(json['viewCount']) ?? 0,
    lastViewedAt: _firstString(json, const ['lastViewedAt']),
    createdAt: '${json['createdAt'] ?? ''}',
    comicTitle: '${json['comicTitle'] ?? ''}',
    comicAuthor: '${json['comicAuthor'] ?? ''}',
    comicAvailable: json['comicAvailable'] != false,
  );
}

/// 导出流：原始文件地址 + 响应头里解析出的文件名 / 类型。
class ExportStream {
  const ExportStream({
    required this.stream,
    required this.fileName,
    required this.mimeType,
  });

  final Stream<Uint8List> stream;
  final String fileName;
  final String mimeType;
}

/// 内置漫画源（哔咔 / 禁漫）搜索结果的一条作品。
///
/// 与 `/api/sources` 的在线小说书源完全独立：这里只做搜索 + 下载进本地书库，
/// 不支持在线阅读。[cover] 是后端代取的站内相对地址，[coverRef] 是原始图床引用。
class ComicSourceItem {
  const ComicSourceItem({
    required this.source,
    required this.id,
    required this.title,
    this.author = '',
    this.description = '',
    this.cover = '',
    this.coverRef = '',
    this.categories = const <String>[],
    this.tags = const <String>[],
    this.pageCount = 0,
    this.episodeCount = 0,
    this.finished = false,
  });

  final String source;
  final String id;
  final String title;
  final String author;
  final String description;
  final String cover;
  final String coverRef;
  final List<String> categories;
  final List<String> tags;
  final int pageCount;
  final int episodeCount;
  final bool finished;

  String get sourceLabel => switch (source) {
    'bika' => '哔咔',
    'jm' => '禁漫',
    _ => source.isEmpty ? '漫画源' : source,
  };

  /// 单话作品落一个 CBZ，多话作品拆成系列目录。
  bool get isSeries => episodeCount > 1;

  factory ComicSourceItem.fromJson(Map<String, dynamic> json) =>
      ComicSourceItem(
        source: '${json['source'] ?? ''}',
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? '未命名'}',
        author: '${json['author'] ?? ''}',
        description: '${json['description'] ?? ''}',
        cover: '${json['cover'] ?? ''}',
        coverRef: '${json['coverRef'] ?? ''}',
        categories: _tagNames(json['categories']),
        tags: _tagNames(json['tags']),
        pageCount: _asInt(json['pageCount']) ?? 0,
        episodeCount: _asInt(json['episodeCount']) ?? 0,
        finished: json['finished'] == true,
      );
}

/// 漫画源搜索响应：各源可以部分失败，[errors] 按源名给出原因。
class ComicSourceSearchResult {
  const ComicSourceSearchResult({
    this.results = const <ComicSourceItem>[],
    this.errors = const <String, String>{},
    this.source = 'all',
    this.page = 1,
  });

  final List<ComicSourceItem> results;
  final Map<String, String> errors;
  final String source;
  final int page;

  factory ComicSourceSearchResult.fromJson(Map<String, dynamic> json) {
    final list = json['results'];
    final errs = json['errors'];
    return ComicSourceSearchResult(
      results: list is List
          ? list
                .whereType<Map<String, dynamic>>()
                .map(ComicSourceItem.fromJson)
                .toList(growable: false)
          : const <ComicSourceItem>[],
      errors: errs is Map
          ? errs.map((k, v) => MapEntry<String, String>('$k', '$v'))
          : const <String, String>{},
      source: '${json['source'] ?? 'all'}',
      page: _asInt(json['page']) ?? 1,
    );
  }
}

/// 内置漫画源的下载任务（后端 `store.ComicDownloadJob`）。
///
/// 进度优先看页；旧任务没有页进度时退回话数。任务记录常驻后端，
/// 失败 / 取消时保留暂存目录，点「继续下载」走断点续传。
class ComicDownloadJob {
  const ComicDownloadJob({
    required this.id,
    this.comicId = '',
    this.title = '',
    this.author = '',
    this.libraryId = '',
    this.targetPath = '',
    this.mode = '',
    this.status = '',
    this.stage = '',
    this.totalChapters = 0,
    this.doneChapters = 0,
    this.totalPages = 0,
    this.donePages = 0,
    this.failedPages = 0,
    this.newComicId = '',
    this.message = '',
    this.startedAt = '',
    this.updatedAt = '',
    this.finishedAt = '',
  });

  final String id;
  final String comicId;
  final String title;
  final String author;
  final String libraryId;
  final String targetPath;
  final String mode;
  final String status;
  final String stage;
  final int totalChapters;
  final int doneChapters;
  final int totalPages;
  final int donePages;
  final int failedPages;
  final String newComicId;
  final String message;
  final String startedAt;
  final String updatedAt;
  final String finishedAt;

  bool get isActive => status == 'queued' || status == 'running';

  bool get canRetry => status == 'failed' || status == 'cancelled';

  bool get isDone => status == 'done' || status == 'skipped';

  double get progress {
    if (totalPages > 0) {
      return (donePages / totalPages).clamp(0.0, 1.0);
    }
    if (totalChapters > 0) {
      return (doneChapters / totalChapters).clamp(0.0, 1.0);
    }
    return 0;
  }

  String get progressText {
    if (totalPages > 0) return '$donePages / $totalPages 页';
    if (totalChapters > 0) return '$doneChapters / $totalChapters 话';
    return message;
  }

  String get statusLabel => switch (status) {
    'queued' => '排队中',
    'running' => '下载中',
    'done' => '已完成',
    'skipped' => '已存在',
    'failed' => '失败',
    'cancelled' => '已取消',
    _ => status.isEmpty ? '任务' : status,
  };

  factory ComicDownloadJob.fromJson(Map<String, dynamic> json) =>
      ComicDownloadJob(
        id: '${json['id'] ?? ''}',
        comicId: '${json['comicId'] ?? ''}',
        title: '${json['title'] ?? '未命名'}',
        author: '${json['author'] ?? ''}',
        libraryId: '${json['libraryId'] ?? ''}',
        targetPath: '${json['targetPath'] ?? ''}',
        mode: '${json['mode'] ?? ''}',
        status: '${json['status'] ?? ''}',
        stage: '${json['stage'] ?? ''}',
        totalChapters: _asInt(json['totalChapters']) ?? 0,
        doneChapters: _asInt(json['doneChapters']) ?? 0,
        totalPages: _asInt(json['totalPages']) ?? 0,
        donePages: _asInt(json['donePages']) ?? 0,
        failedPages: _asInt(json['failedPages']) ?? 0,
        newComicId: '${json['newComicId'] ?? ''}',
        message: '${json['message'] ?? ''}',
        startedAt: '${json['startedAt'] ?? ''}',
        updatedAt: '${json['updatedAt'] ?? ''}',
        finishedAt: '${json['finishedAt'] ?? ''}',
      );
}

/// `POST /api/comics/:id/rename-file` 的结果。
///
/// 改名后 ID 会变：[id] 是新 ID，[oldId] 是原 ID；进度、书签、标签等
/// 已在服务端事务里迁到新 ID，客户端要跳到新 ID 的详情页。
class ComicRenameResult {
  const ComicRenameResult({
    required this.id,
    required this.oldId,
    required this.filename,
    this.relativePath = '',
    this.isFolder = false,
    this.success = true,
  });

  final String id;
  final String oldId;
  final String filename;
  final String relativePath;
  final bool isFolder;
  final bool success;

  factory ComicRenameResult.fromJson(Map<String, dynamic> json) =>
      ComicRenameResult(
        id: '${json['id'] ?? ''}',
        oldId: '${json['oldId'] ?? ''}',
        filename: '${json['filename'] ?? ''}',
        relativePath: '${json['relativePath'] ?? ''}',
        isFolder: json['isFolder'] == true,
        success: json['success'] != false,
      );
}

/// 单本转移书库的结果（ID 由 libraryId + 相对路径推导，转移后会变化）。
class ComicMoveResult {
  const ComicMoveResult({
    required this.id,
    required this.oldId,
    required this.libraryId,
    this.filename = '',
    this.relativePath = '',
    this.isFolder = false,
    this.success = true,
  });

  final String id;
  final String oldId;
  final String libraryId;
  final String filename;
  final String relativePath;
  final bool isFolder;
  final bool success;

  factory ComicMoveResult.fromJson(Map<String, dynamic> json) =>
      ComicMoveResult(
        id: '${json['id'] ?? ''}',
        oldId: '${json['oldId'] ?? ''}',
        libraryId: '${json['libraryId'] ?? ''}',
        filename: '${json['filename'] ?? ''}',
        relativePath: '${json['relativePath'] ?? ''}',
        isFolder: json['isFolder'] == true,
        success: json['success'] != false,
      );
}

/// 批量转移时被跳过的条目（冲突策略 = skip）。
class BatchMoveSkipped {
  const BatchMoveSkipped({
    required this.oldId,
    this.title = '',
    this.reason = '',
  });

  final String oldId;
  final String title;
  final String reason;

  factory BatchMoveSkipped.fromJson(Map<String, dynamic> json) =>
      BatchMoveSkipped(
        oldId: '${json['oldId'] ?? ''}',
        title: '${json['title'] ?? ''}',
        reason: '${json['reason'] ?? ''}',
      );
}

/// 批量转移书库的结果（整批原子）。
class BatchMoveResult {
  const BatchMoveResult({
    required this.targetLibraryId,
    this.moved = const <ComicMoveResult>[],
    this.skipped = const <BatchMoveSkipped>[],
    this.count = 0,
    this.skippedCount = 0,
    this.success = true,
  });

  final String targetLibraryId;
  final List<ComicMoveResult> moved;
  final List<BatchMoveSkipped> skipped;
  final int count;
  final int skippedCount;
  final bool success;

  factory BatchMoveResult.fromJson(Map<String, dynamic> json) =>
      BatchMoveResult(
        targetLibraryId: '${json['targetLibraryId'] ?? ''}',
        moved: (json['moved'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((m) => ComicMoveResult.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        skipped: (json['skipped'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((m) => BatchMoveSkipped.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        count: _asInt(json['count']) ?? 0,
        skippedCount: _asInt(json['skippedCount']) ?? 0,
        success: json['success'] != false,
      );
}

/// 整部系列转移书库的结果（seriesId 不变）。
class SeriesMoveResult {
  const SeriesMoveResult({
    required this.seriesId,
    required this.libraryId,
    this.rootRelativePath = '',
    this.coverComicId = '',
    this.moved = const <ComicMoveResult>[],
    this.count = 0,
    this.success = true,
  });

  final String seriesId;
  final String libraryId;
  final String rootRelativePath;
  final String coverComicId;
  final List<ComicMoveResult> moved;
  final int count;
  final bool success;

  factory SeriesMoveResult.fromJson(Map<String, dynamic> json) =>
      SeriesMoveResult(
        seriesId: '${json['seriesId'] ?? ''}',
        libraryId: '${json['libraryId'] ?? ''}',
        rootRelativePath: '${json['rootRelativePath'] ?? ''}',
        coverComicId: '${json['coverComicId'] ?? ''}',
        moved: (json['moved'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((m) => ComicMoveResult.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        count: _asInt(json['count']) ?? 0,
        success: json['success'] != false,
      );
}

String? _firstString(Map<String, dynamic> json, List<String> keys) {
  for (final k in keys) {
    final v = json[k];
    if (v is String && v.trim().isNotEmpty) return v.trim();
  }
  return null;
}

int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

double? _asDouble(Object? v) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

/// tags / categories 都是 `[{id, name, ...}]`，只要 name。
List<String> _tagNames(Object? raw) {
  if (raw is! List) return const <String>[];
  final out = <String>[];
  for (final item in raw) {
    if (item is String && item.trim().isNotEmpty) {
      out.add(item.trim());
    } else if (item is Map) {
      final name = _firstString(item.cast<String, dynamic>(), const [
        'name',
        'title',
        'label',
      ]);
      if (name != null) out.add(name);
    }
  }
  return out;
}
