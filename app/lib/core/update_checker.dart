import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_version.dart';

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.url,
    required this.notes,
  });

  /// 远端版本号（如 v1.0.16）
  final String version;
  final String url;
  final String notes;
}

class UpdateCheckException implements Exception {
  UpdateCheckException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 检查更新：读 GitHub 仓库最新 Release，和 App 内版本对比。
///
/// 仓库是公开的，不需要 Token；国内网络可能访问不到 api.github.com，
/// 失败时抛 [UpdateCheckException] 让界面给一句明确提示，不默默失败。
class UpdateChecker {
  UpdateChecker._();

  static const String repo = 'asdjnvb/nowen-reader-plus';
  static const String releasesPage = 'https://github.com/$repo/releases';

  /// 返回 null 表示已是最新；有新版返回 [UpdateInfo]。
  static Future<UpdateInfo?> check({String? current}) async {
    final cur = current ?? AppVersion.version;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client
          .getUrl(
            Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
          )
          .timeout(const Duration(seconds: 8));
      request.headers.set('User-Agent', 'NowenReader-Plus');
      request.headers.set('Accept', 'application/vnd.github+json');
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        if (response.statusCode == 404) {
          throw UpdateCheckException('仓库还没有发布 Release');
        }
        if (response.statusCode == 403) {
          throw UpdateCheckException('GitHub 请求过于频繁，请稍后再试');
        }
        throw UpdateCheckException('GitHub 返回 ${response.statusCode}');
      }
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) {
        throw UpdateCheckException('Release 数据格式异常');
      }
      final tag = '${data['tag_name'] ?? ''}'.trim();
      if (tag.isEmpty) throw UpdateCheckException('Release 缺少版本号');
      final url = '${data['html_url'] ?? releasesPage}';
      final notes = '${data['body'] ?? ''}';
      if (compareVersions(tag, cur) <= 0) return null;
      return UpdateInfo(version: tag, url: url, notes: notes);
    } on UpdateCheckException {
      rethrow;
    } on TimeoutException {
      throw UpdateCheckException('连接 GitHub 超时，请检查网络后重试');
    } on SocketException {
      throw UpdateCheckException('网络无法访问 GitHub，请稍后重试');
    } on HandshakeException {
      throw UpdateCheckException('HTTPS 握手失败，请检查网络或代理');
    } catch (e) {
      throw UpdateCheckException('无法解析更新信息：$e');
    } finally {
      client.close(force: true);
    }
  }

  /// 比较两个版本号（支持 v 前缀、-beta 之类的后缀，只比数字段）。
  /// 返回 >0 表示 a 比 b 新。
  static int compareVersions(String a, String b) {
    List<int> parts(String raw) {
      final clean = raw
          .trim()
          // 去掉 v / V 以及仓库 Release tag 里的 `app-` 之类前缀
          .replaceAll(RegExp(r'^[^0-9]*'), '')
          .split(RegExp(r'[-+]'))
          .first;
      return clean.split('.').map((e) {
        final digits = e.replaceAll(RegExp(r'[^0-9]'), '');
        return int.tryParse(digits) ?? 0;
      }).toList();
    }

    final pa = parts(a);
    final pb = parts(b);
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }
}
