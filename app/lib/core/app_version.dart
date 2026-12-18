/// 应用版本信息。
///
/// 本文件由 build.sh 在出包时根据 pubspec.yaml 的 version 自动生成，
/// 请勿手改。版本号唯一真源是 pubspec.yaml。
class AppVersion {
  /// 语义版本，如 1.0.0
  static const String version = '1.0.0';

  /// 构建号，每次出包自动 +1
  static const int build = 6;

  /// 显示版本标签，如 v1.0.0-6
  static const String label = 'v1.0.0-6';

  /// 完整版本（同标签），如 v1.0.0-6
  static const String full = 'v1.0.0-6';

  /// 关于页文案，如 版本 v1.0.0-6
  static const String about = '版本 v1.0.0-6';
}
