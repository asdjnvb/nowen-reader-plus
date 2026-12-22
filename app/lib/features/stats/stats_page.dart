import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/api.dart';
import '../../core/session_scope.dart';
import '../../core/theme.dart';
import '../../widgets/cover.dart';
import '../../widgets/ui.dart';
import 'reading_records_view.dart';

/// P10 统计 / P10b 阅读记录。
///
/// 数据全部来自后端真实接口：
///   - `/api/stats/enhanced`：按天 / 按月 / 连续天数 / 今日 / 本周 / 最近会话
///   - `/api/stats/yearly`：今年与去年同期
///   - `/api/comics?sortBy=lastReadAt` + `/api/reading/online-history`：在读列表和阅读记录
/// 接口没有的指标宁可留空，也不编造。
class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

enum _Tab { stats, records }

enum _Range { week, month, year }

class _Bucket {
  const _Bucket(this.label, this.seconds, {this.active = false});

  final String label;
  final int seconds;
  final bool active;
}

class _StatsPageState extends State<StatsPage> {
  bool _started = false;
  bool _loading = true;
  String? _error;
  EnhancedReadingStats? _stats;
  YearlyReadingReport? _lastYear;
  List<ReadingRecord> _records = const <ReadingRecord>[];
  Map<String, String> _headers = const <String, String>{};
  Map<String, bool> _novelById = const <String, bool>{};
  _Tab _tab = _Tab.stats;
  _Range _range = _Range.week;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = SessionScope.of(context).api;
    final now = DateTime.now();
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        api.enhancedStats(),
        api.comics(
          page: 1,
          pageSize: 200,
          filter: const ComicFilter(sort: ComicSort.lastReadAt),
        ),
        // 在线阅读史 / 去年同比都是辅助数据：后端版本不一致或接口临时
        // 故障时降级为空，不能让整个统计页打不开（手机实测踩过这个坑）。
        api
            .onlineReadingHistory(limit: 200)
            .catchError((Object _) => <OnlineHistoryItem>[]),
        api
            .yearlyReport(now.year - 1)
            .catchError((Object _) => YearlyReadingReport(year: now.year - 1)),
        api.cookieHeaders(),
        // 系列列表：记录页要把同一系列的各卷合并成一条，需要系列的
        // rootRelativePath 做前缀匹配。拿不到就退化成「一卷一条」。
        api
            .seriesList(page: 1, pageSize: 200)
            .catchError((Object _) => SeriesPage.empty),
      ]);
      if (!mounted) return;
      final stats = results[0] as EnhancedReadingStats;
      final comics = results[1] as ComicPage;
      final online = results[2] as List<OnlineHistoryItem>;
      final lastYear = results[3] as YearlyReadingReport;
      final headers = results[4] as Map<String, String>;
      final seriesPage = results[5] as SeriesPage;

      final novelById = <String, bool>{};
      final durations = <String, int>{};
      for (final s in stats.recentSessions) {
        durations[s.comicId] = (durations[s.comicId] ?? 0) + s.duration;
      }
      final records = <ReadingRecord>[];
      for (final c in comics.items) {
        if (c.lastReadAt == null && c.totalReadTime <= 0) continue;
        novelById[c.id] = c.isNovel;
        records.add(
          ReadingRecord(
            id: c.id,
            title: c.title,
            author: c.author ?? '',
            coverUrl: c.coverUrl.isNotEmpty
                ? api.absolute(c.coverUrl)
                : api.thumbnailUrl(c.id),
            isNovel: c.isNovel,
            finished: c.readingStatus == 'finished' || c.progress >= 0.999,
            total: c.total,
            position: (c.lastReadPage ?? 0) + 1,
            progress: c.progress,
            duration: durations[c.id] ?? c.totalReadTime,
            lastReadAt: c.lastReadAt == null
                ? null
                : DateTime.tryParse(c.lastReadAt!)?.toLocal(),
            sourceName: c.sourceName,
            relativePath: c.relativePath,
          ),
        );
      }
      for (final o in online) {
        novelById[o.id] = o.isNovel;
        final total = o.pageCount;
        records.add(
          ReadingRecord(
            id: o.id,
            title: o.title,
            author: o.author,
            coverUrl: o.coverUrl.isNotEmpty
                ? api.absolute(o.coverUrl)
                : api.thumbnailUrl(o.id),
            isNovel: o.isNovel,
            isOnline: true,
            finished:
                o.readingStatus == 'finished' ||
                (total > 0 && o.lastReadPage >= total),
            total: total,
            position: o.lastReadPage + 1,
            progress: total > 0 ? (o.lastReadPage / total).clamp(0.0, 1.0) : 0,
            duration: durations[o.id] ?? o.totalReadTime,
            lastReadAt: o.lastReadTime,
            sourceName: o.sourceName,
          ),
        );
      }
      records.sort((a, b) {
        final at = a.lastReadAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastReadAt?.millisecondsSinceEpoch ?? 0;
        return bt.compareTo(at);
      });

      final merged = _mergeSeriesRecords(records, seriesPage.items, api);

      setState(() {
        _stats = stats;
        _lastYear = lastYear;
        _records = merged;
        _novelById = novelById;
        _headers = headers;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        SessionScope.of(context).handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '统计加载失败：$e';
        _loading = false;
      });
    }
  }

  /// 把同一系列的各卷记录合并成一条（用户要求「系列漫画阅读记录合并到一起」）。
  ///
  /// 后端单本接口不返回 seriesId，只能用书的 `relativePath` 和系列的
  /// `rootRelativePath` 做目录前缀匹配。根目录可能互相包含（A 和 A/B），
  /// 所以按路径长度倒序匹配，取最具体的那一个。
  ///
  /// 合并后的行：标题用系列名、总卷数用 `itemCount`、已读卷数用
  /// `completedItemCount`、进度用 `progressRatio`（各卷均值），时长求和、
  /// 时间取最新。点开跳系列详情页，而不是某一卷。
  List<ReadingRecord> _mergeSeriesRecords(
    List<ReadingRecord> records,
    List<SeriesSummary> series,
    ApiClient api,
  ) {
    final roots = series
        .where((s) => s.rootRelativePath.trim().isNotEmpty)
        .toList(growable: false)
      ..sort(
        (a, b) =>
            b.rootRelativePath.length.compareTo(a.rootRelativePath.length),
      );
    if (roots.isEmpty) return records;

    final byId = <String, SeriesSummary>{
      for (final s in series) s.id: s,
    };
    final groups = <String, List<ReadingRecord>>{};
    final kept = <ReadingRecord>[];

    for (final r in records) {
      // 在线书没有书库路径，不参与系列合并
      if (r.isOnline || r.relativePath.trim().isEmpty) {
        kept.add(r);
        continue;
      }
      SeriesSummary? hit;
      for (final s in roots) {
        final root = s.rootRelativePath;
        if (r.relativePath == root || r.relativePath.startsWith('$root/')) {
          hit = s;
          break;
        }
      }
      if (hit == null) {
        kept.add(r);
        continue;
      }
      groups.putIfAbsent(hit.id, () => <ReadingRecord>[]).add(r);
    }

    for (final entry in groups.entries) {
      final s = byId[entry.key];
      if (s == null) continue;
      final vols = entry.value;

      var duration = 0;
      DateTime? latest;
      for (final v in vols) {
        duration += v.duration;
        final t = v.lastReadAt;
        if (t != null && (latest == null || t.isAfter(latest))) latest = t;
      }
      // 后端系列级的时间也参与比较（可能是聚合值）
      final seriesAt = s.lastReadAt == null
          ? null
          : DateTime.tryParse(s.lastReadAt!)?.toLocal();
      if (seriesAt != null && (latest == null || seriesAt.isAfter(latest))) {
        latest = seriesAt;
      }

      final total = s.itemCount > 0 ? s.itemCount : vols.length;
      final done = s.completedItemCount > 0
          ? s.completedItemCount
          : vols.where((v) => v.finished).length;
      final ratio = s.progressRatio > 0
          ? s.progressRatio
          : vols.fold<double>(0, (a, v) => a + v.progress) / vols.length;

      kept.add(
        ReadingRecord(
          id: 'series-${s.id}',
          title: s.title,
          author: s.author,
          coverUrl: s.coverComicId.isNotEmpty
              ? api.thumbnailUrl(s.coverComicId)
              : vols.first.coverUrl,
          isNovel: vols.first.isNovel,
          finished: total > 0 && done >= total,
          total: total,
          position: done,
          progress: ratio.clamp(0.0, 1.0),
          duration: duration > 0 ? duration : s.totalReadTime,
          lastReadAt: latest,
          relativePath: s.rootRelativePath,
          volumeCount: total,
        ),
      );
    }

    kept.sort((a, b) {
      final at = a.lastReadAt?.millisecondsSinceEpoch ?? 0;
      final bt = b.lastReadAt?.millisecondsSinceEpoch ?? 0;
      return bt.compareTo(at);
    });
    return kept;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Text(
          '统计',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        actions: <Widget>[
          if (_tab == _Tab.stats)
            PopupMenuButton<_Range>(
              initialValue: _range,
              onSelected: (v) => setState(() => _range = v),
              color: c.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              icon: Icon(Icons.filter_list, size: 18, color: c.sub),
              itemBuilder: (_) => const <PopupMenuEntry<_Range>>[
                PopupMenuItem<_Range>(value: _Range.week, child: Text('本周')),
                PopupMenuItem<_Range>(value: _Range.month, child: Text('本月')),
                PopupMenuItem<_Range>(value: _Range.year, child: Text('今年')),
              ],
            )
          else
            const SizedBox(width: 12),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: c.accent,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: _buildBody(c),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(AppColors c) {
    if (_loading)
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));

    if (_error != null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
        children: <Widget>[
          ErrorBanner(_error!),
          const SizedBox(height: 16),
          PrimaryButton(label: '重试', onPressed: _load),
        ],
      );
    }

    final stats = _stats ?? const EnhancedReadingStats();
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
      children: <Widget>[
        _Segmented(
          labels: const <String>['统计', '记录'],
          index: _tab.index,
          onChanged: (i) => setState(() => _tab = _Tab.values[i]),
          colors: c,
        ),
        const SizedBox(height: 14),
        if (_tab == _Tab.stats) ..._buildStats(stats, c) else _buildRecords(c),
      ],
    );
  }

  Widget _buildRecords(AppColors c) => ReadingRecordsView(
    key: ValueKey<int>(_records.length),
    records: _records,
    headers: _headers,
  );

  List<Widget> _buildStats(EnhancedReadingStats s, AppColors c) {
    final now = DateTime.now();
    final total = _rangeTotal(s, now);
    final previous = _previousTotal(s, now);
    final finished = _records.where((r) => r.finished).length;
    final inReading =
        _records.where((r) => !r.finished && r.progress > 0.001).toList()
          ..sort((a, b) {
            final at = a.lastReadAt?.millisecondsSinceEpoch ?? 0;
            final bt = b.lastReadAt?.millisecondsSinceEpoch ?? 0;
            return bt.compareTo(at);
          });

    return <Widget>[
      _WeekCard(
        title: _rangeTitle,
        total: total,
        change: _changeText(total, previous),
        positive: total >= previous,
        buckets: _buckets(s, now),
        colors: c,
      ),
      const SizedBox(height: 12),
      Row(
        children: <Widget>[
          Expanded(
            child: _MetricCard(
              label: '今日',
              value: _duration(s.todayReadTime),
              colors: c,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _MetricCard(
              label: '连续',
              value: '${s.currentStreak}',
              unit: '天',
              colors: c,
            ),
          ),
          Expanded(
            child: _MetricCard(
              label: '读完',
              value: '$finished',
              unit: '本',
              colors: c,
            ),
          ),
        ],
      ),
      const SizedBox(height: 22),
      _TypeBreakdown(
        sessions: s.recentSessions,
        novelById: _novelById,
        range: _range,
        now: now,
        colors: c,
      ),
      const SizedBox(height: 22),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Text(
            '在读',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          GestureDetector(
            onTap: () => setState(() => _tab = _Tab.records),
            child: Text(
              '全部记录 ›',
              style: TextStyle(fontSize: 12, color: c.accent),
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      if (inReading.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Text(
            '还没有在读的书',
            style: TextStyle(fontSize: 12.5, color: c.sub),
          ),
        )
      else
        for (final r in inReading.take(3))
          _ReadingTile(record: r, colors: c, headers: _headers),
    ];
  }

  String get _rangeTitle => switch (_range) {
    _Range.week => '本周阅读',
    _Range.month => '本月阅读',
    _Range.year => '今年阅读',
  };

  int _rangeTotal(EnhancedReadingStats s, DateTime now) => switch (_range) {
    _Range.week => s.weekReadTime,
    _Range.month =>
      s.monthly
          .where(
            (m) =>
                m.month ==
                '${now.year}-${now.month.toString().padLeft(2, '0')}',
          )
          .fold<int>(0, (sum, m) => sum + m.duration),
    _Range.year =>
      _lastYear?.year == now.year
          ? _lastYear!.totalReadTime
          : s.monthly
                .where((m) => m.month.startsWith('${now.year}-'))
                .fold<int>(0, (sum, m) => sum + m.duration),
  };

  int _previousTotal(EnhancedReadingStats s, DateTime now) {
    switch (_range) {
      case _Range.week:
        // 后端 weekReadTime 按周一为一周起点；这里取上一整个自然周。
        final thisMonday = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: (now.weekday - 1)));
        final lastMonday = thisMonday.subtract(const Duration(days: 7));
        return s.daily
            .where((d) {
              final day = d.day;
              return day != null &&
                  !day.isBefore(lastMonday) &&
                  day.isBefore(thisMonday);
            })
            .fold<int>(0, (sum, d) => sum + d.duration);
      case _Range.month:
        final prev = DateTime(now.year, now.month - 1);
        final key = '${prev.year}-${prev.month.toString().padLeft(2, '0')}';
        return s.monthly
            .where((m) => m.month == key)
            .fold<int>(0, (sum, m) => sum + m.duration);
      case _Range.year:
        return _lastYear?.totalReadTime ?? 0;
    }
  }

  List<_Bucket> _buckets(EnhancedReadingStats s, DateTime now) {
    final byDate = s.dailyByDate;
    final todayKey = _dateKey(now);
    switch (_range) {
      case _Range.week:
        final monday = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: now.weekday - 1));
        const labels = <String>['一', '二', '三', '四', '五', '六', '日'];
        return List<_Bucket>.generate(7, (i) {
          final day = monday.add(Duration(days: i));
          final key = _dateKey(day);
          return _Bucket(
            labels[i],
            byDate[key]?.duration ?? 0,
            active: key == todayKey,
          );
        });
      case _Range.month:
        final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
        final weekCount = (daysInMonth / 7).ceil();
        return List<_Bucket>.generate(weekCount, (i) {
          var seconds = 0;
          for (var day = 1; day <= daysInMonth; day++) {
            final week = ((day - 1) ~/ 7) + 1;
            if (week != i + 1) continue;
            seconds +=
                byDate[_dateKey(DateTime(now.year, now.month, day))]
                    ?.duration ??
                0;
          }
          final currentWeek = ((now.day - 1) ~/ 7) + 1;
          return _Bucket('${i + 1}周', seconds, active: i + 1 == currentWeek);
        });
      case _Range.year:
        final monthly = <int, int>{};
        for (final m in s.monthly) {
          if (!m.month.startsWith('${now.year}-')) continue;
          monthly[int.tryParse(m.month.split('-').last) ?? 0] = m.duration;
        }
        return List<_Bucket>.generate(
          12,
          (i) => _Bucket(
            '${i + 1}',
            monthly[i + 1] ?? 0,
            active: i + 1 == now.month,
          ),
        );
    }
  }

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _changeText(int current, int previous) {
    if (previous <= 0) return current > 0 ? '新增记录' : '暂无对比';
    final percent = ((current - previous) / previous * 100).round();
    if (percent == 0) return '与上期持平';
    return percent > 0 ? '比上期 +$percent%' : '比上期 $percent%';
  }

  static String _duration(int seconds) {
    if (seconds <= 0) return '0 分';
    if (seconds < 60) return '$seconds 秒';
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '$minutes 分';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分';
  }
}

/// 顶部的统计 / 记录切换（原型 P10 的 .seg）。
class _Segmented extends StatelessWidget {
  const _Segmented({
    required this.labels,
    required this.index,
    required this.onChanged,
    required this.colors,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Row(
        children: <Widget>[
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => onChanged(i),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: i == index ? c.card : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: i == index ? c.line : Colors.transparent,
                    ),
                    boxShadow: i == index
                        ? <BoxShadow>[
                            BoxShadow(
                              color: const Color(0xFF111827)
                                  .withValues(alpha: 0.08),
                              offset: const Offset(0, 1),
                              blurRadius: 4,
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    labels[i],
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: i == index
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: i == index ? c.ink : c.sub,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WeekCard extends StatelessWidget {
  const _WeekCard({
    required this.title,
    required this.total,
    required this.change,
    required this.positive,
    required this.buckets,
    required this.colors,
  });

  final String title;
  final int total;
  final String change;
  final bool positive;
  final List<_Bucket> buckets;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final max = buckets.fold<int>(0, (m, b) => b.seconds > m ? b.seconds : m);
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(title, style: TextStyle(fontSize: 11.5, color: c.sub)),
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      Text(
                        '$hours',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                          letterSpacing: -0.6,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      Text(
                        ' 小时 ',
                        style: TextStyle(fontSize: 14, color: c.sub),
                      ),
                      Text(
                        '$minutes',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                          letterSpacing: -0.6,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      Text(' 分', style: TextStyle(fontSize: 14, color: c.sub)),
                    ],
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: positive ? const Color(0xFFE9FBF4) : c.fill,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: positive ? const Color(0xFFCBF3E2) : c.line,
                  ),
                ),
                child: Text(
                  change,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: positive ? const Color(0xFF0E9F6E) : c.sub,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 86,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                for (final b in buckets)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          SizedBox(
                            width: double.infinity,
                            height: 58,
                            child: Stack(
                              alignment: Alignment.bottomCenter,
                              children: <Widget>[
                                // 全高浅轨道：没阅读的天也是一根完整底柱，
                                // 不会剩个两三像素的小点挂在底部
                                Container(
                                  height: 58,
                                  decoration: BoxDecoration(
                                    color: c.accent.withValues(
                                      alpha: c.dark ? 0.10 : 0.07,
                                    ),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                Container(
                                  height: max <= 0
                                      ? 3
                                      : (8 + 50 * b.seconds / max)
                                            .clamp(3.0, 58.0),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(3),
                                    gradient: b.active
                                        ? LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: <Color>[
                                              c.accentLight,
                                              c.accent,
                                            ],
                                          )
                                        : null,
                                    color: b.active
                                        ? null
                                        : c.accent.withValues(
                                            alpha: c.dark ? 0.40 : 0.32,
                                          ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            b.label,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: b.active ? c.accent : c.muted,
                              fontWeight: b.active
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.colors,
    this.unit,
  });

  final String label;
  final String value;
  final String? unit;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 11),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: c.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 11.5, color: c.sub)),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: <Widget>[
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                if (unit != null) ...<Widget>[
                  const SizedBox(width: 2),
                  Text(unit!, style: TextStyle(fontSize: 11, color: c.muted)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TypeBreakdown extends StatelessWidget {
  const _TypeBreakdown({
    required this.sessions,
    required this.novelById,
    required this.range,
    required this.now,
    required this.colors,
  });

  final List<ReadingSession> sessions;
  final Map<String, bool> novelById;
  final _Range range;
  final DateTime now;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final inRange = sessions.where(_inRange).toList();
    var comic = 0;
    var novel = 0;
    for (final s in inRange) {
      if (novelById[s.comicId] ?? false) {
        novel += s.duration;
      } else {
        comic += s.duration;
      }
    }
    final total = comic + novel;
    final comicPct = total <= 0 ? 0.0 : comic / total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '按类型',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            Text(_rangeName, style: TextStyle(fontSize: 11.5, color: c.sub)),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 15),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
            boxShadow: c.cardShadow,
          ),
          child: total <= 0
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '这段时间还没有阅读会话明细',
                    style: TextStyle(fontSize: 12, color: c.sub),
                  ),
                )
              : Column(
                  children: <Widget>[
                    _bar('漫画', comic, comicPct, c.accent, c),
                    const SizedBox(height: 15),
                    _bar('小说', novel, 1 - comicPct, const Color(0xFFF59E0B), c),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _bar(
    String label,
    int seconds,
    double pct,
    Color color,
    AppColors c,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Text(label, style: TextStyle(fontSize: 12.5, color: c.ink)),
          Text(
            '${_StatsPageState._duration(seconds)} · ${(pct * 100).round()}%',
            style: TextStyle(fontSize: 11.5, color: c.sub),
          ),
        ],
      ),
      const SizedBox(height: 8),
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: pct.clamp(0.0, 1.0),
          minHeight: 6,
          backgroundColor: c.line,
          color: color,
        ),
      ),
    ],
  );

  String get _rangeName => switch (range) {
    _Range.week => '本周',
    _Range.month => '本月',
    _Range.year => '今年',
  };

  bool _inRange(ReadingSession s) {
    final t = s.startedTime;
    if (t == null) return false;
    switch (range) {
      case _Range.week:
        final monday = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: now.weekday - 1));
        return !t.isBefore(monday);
      case _Range.month:
        return t.year == now.year && t.month == now.month;
      case _Range.year:
        return t.year == now.year;
    }
  }
}

class _ReadingTile extends StatelessWidget {
  const _ReadingTile({
    required this.record,
    required this.colors,
    required this.headers,
  });

  final ReadingRecord record;
  final AppColors colors;
  final Map<String, String> headers;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final r = record;
    final index = (r.position - 1).clamp(0, 1 << 30);
    return InkWell(
      onTap: () {
        if (r.isNovel) {
          context.push(
            '/read-novel/${Uri.encodeComponent(r.id)}?chapter=$index',
          );
        } else {
          context.push('/read/${Uri.encodeComponent(r.id)}?page=$index');
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 46,
              height: 62,
              child: CoverImage(url: r.coverUrl, headers: headers, radius: 8),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    r.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: c.ink),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    r.total > 0
                        ? '第 ${r.position} / ${r.total} ${r.isNovel ? '章' : '页'} · ${(r.progress * 100).round()}%'
                        : '读到 ${r.position} ${r.isNovel ? '章' : '页'}',
                    style: TextStyle(fontSize: 11.5, color: c.sub),
                  ),
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: r.progress.clamp(0.0, 1.0),
                      minHeight: 3,
                      backgroundColor: c.line,
                      color: r.isNovel ? const Color(0xFFF59E0B) : c.accent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              _when(r.lastReadAt),
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }

  static String _when(DateTime? t) {
    if (t == null) return '';
    final now = DateTime.now();
    final diff = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (diff == 0)
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    if (diff == 1) return '昨天';
    if (diff < 7) return '$diff 天前';
    return '${t.month} 月 ${t.day} 日';
  }
}
