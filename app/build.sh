#!/usr/bin/env bash
# 构建 NowenReader Plus 安卓客户端的 APK。
#
# 产物命名：NowenReader-Plus-v{主}.{次}.{build}{ABI后缀}.apk（如 v1.0.12.apk）
# 版本号唯一真源是 pubspec.yaml 的 version（如 1.0.0+12）：
#   - 主/次版本 1.0 由人工维护（大版本手动改）
#   - build 号 +1 每次出包自动递增，并作为显示版本第三段（v1.0.12 → v1.0.13）
# 出包时会同步重写 lib/core/app_version.dart，让 app 内显示的版本与包一致。
# 构建参数 --build-name 同步写入 Android versionName（1.0.13 这种），
# 否则系统「应用信息」只会读到 pubspec 里人看的 1.0.0。
#
# 用法：
#   ./build.sh            真机（默认，android-arm64）
#   ./build.sh emulator   Android 模拟器（android-x64）
#   ./build.sh all        通用包（全部 ABI，真机 + 模拟器都能装）
#
# 可用环境变量覆盖，未设置时用下面的默认值：
#   JAVA_HOME   JDK 17 安装目录
#   PUB_CACHE   pub 缓存目录（必须是纯英文路径）
#   FLUTTER     flutter 可执行文件
set -euo pipefail

export JAVA_HOME="${JAVA_HOME:-C:/Users/89743/AppData/Local/Programs/Microsoft/jdk-17.0.10.7-hotspot}"
export PATH="$JAVA_HOME/bin:$PATH"
# Android debug 签名统一指向 D:/nowen/android-signing（与手机已装版本签名一致，SHA F0:55:31...）。
# 当前 shell 里的 ANDROID_USER_HOME 默认是 C:\android-dev，会让 Gradle 自动生成新 keystore，
# 导致覆盖安装报 INSTALL_FAILED_UPDATE_INCOMPATIBLE；这里强制使用固定签名。
export ANDROID_USER_HOME="D:/nowen/android-signing"
# CMake/ninja（jni 等插件）无法处理中文路径，pub 缓存必须放在纯英文路径
# 依赖缓存目录已改名为英文 DepsCache（原中文名会让 CMake/ninja 崩溃）
export PUB_CACHE="${PUB_CACHE:-D:/nowen/nowen-tools/DepsCache/PubCache}"

FLUTTER="${FLUTTER:-C:/Users/89743/WorkBuddy/2026-11-27-17-59-04/toolchain/flutter/bin/flutter}"

cd "$(dirname "$0")"

# ── 读取并递增版本 ────────────────────────────────────────────────
# pubspec 里 version 形如 1.0.0+3：+ 前是语义版本，+ 后是 build 号。
raw_version="$(grep -E '^version:' pubspec.yaml | head -1 | sed -E 's/^version:[[:space:]]*//')"
semver="${raw_version%%+*}"
build_no="${raw_version##*+}"
if [ -z "$build_no" ] || [ "$build_no" = "$raw_version" ]; then
  build_no=0
fi

# 本次出包 = 当前 build 号；出包完成后把 pubspec 的 build 号 +1，供下一次出包。
# 显示版本 = 主版本.次版本.build号（v1.0.12），build 号作为版本号第三段。
major_minor="${semver%.*}"              # 去掉末段：1.0.0 -> 1.0
ver_tag="v${major_minor}.${build_no}"    # v1.0.12
ver_about="版本 ${ver_tag}"

# 写回 app 内版本常量（唯一真源仍是 pubspec）。
cat > lib/core/app_version.dart <<EOF
/// 应用版本信息。
///
/// 本文件由 build.sh 在出包时根据 pubspec.yaml 的 version 自动生成，
/// 请勿手改。版本号唯一真源是 pubspec.yaml。
class AppVersion {
  /// 语义版本，如 1.0.12
  static const String version = '${major_minor}.${build_no}';

  /// 构建号，每次出包自动 +1
  static const int build = ${build_no};

  /// 显示版本标签，如 ${ver_tag}
  static const String label = '${ver_tag}';

  /// 完整版本（同标签），如 ${ver_tag}
  static const String full = '${ver_tag}';

  /// 关于页文案，如 ${ver_about}
  static const String about = '${ver_about}';
}
EOF

# 网络不稳时可用 PUB_OFFLINE=1 走本地缓存，避免 pub get 卡在握手重试上
if [ "${PUB_OFFLINE:-0}" = "1" ]; then
  "$FLUTTER" pub get --offline
else
  "$FLUTTER" pub get
fi

# pub get 会把 android/local.properties 的 sdk.dir 探测成 WinGet 的 platform-tools
# （不含 platforms/android-36 与 NDK），导致 assembleRelease 报 license 未接受。
# 这里强制回写到带 android-36 + NDK 28.2 的完整 SDK。
ANDROID_SDK_FULL="C:/Users/89743/WorkBuddy/2026-11-27-17-59-04/toolchain/android-sdk"
if [ -d "$ANDROID_SDK_FULL/platforms/android-36" ]; then
  # Java properties 要求路径里的反斜杠写成双份，用正斜杠形式最省事（Gradle 也认）
  sed -i -E "s#^sdk\.dir=.*#sdk.dir=${ANDROID_SDK_FULL}#" android/local.properties
fi

# abi 会写进产物文件名：只编 x64 的包绝不能再装到真机上，
# 否则 libflutter.so 缺失 → 点开就闪退。
case "${1:-}" in
  emulator|emu|--emulator)
    abi="x64"
    "$FLUTTER" build apk --release --target-platform android-x64 \
      --build-name="${major_minor}.${build_no}" --build-number="${build_no}"
    ;;
  all|--all)
    abi="all"
    "$FLUTTER" build apk --release \
      --build-name="${major_minor}.${build_no}" --build-number="${build_no}"
    ;;
  *)
    abi=""
    "$FLUTTER" build apk --release --target-platform android-arm64 \
      --build-name="${major_minor}.${build_no}" --build-number="${build_no}"
    ;;
esac

suffix=""
[ -n "$abi" ] && suffix="-$abi"
out="./NowenReader-Plus-${ver_tag}${suffix}.apk"
cp build/app/outputs/flutter-apk/app-release.apk "$out"

# 出包成功后递增 build 号，为下一次出包做准备。
next_build=$((build_no + 1))
sed -i -E "s/^version:.*/version: ${semver}+${next_build}/" pubspec.yaml

echo "OK -> $(pwd)/$out  (${ver_tag})"
echo "下次出包版本: v${major_minor}.${next_build}  (pubspec ${semver}+${next_build})"
case "$abi" in
  x64) echo "警告：这是模拟器包（仅 x86_64），装到手机上会闪退。真机请用 ./build.sh" ;;
  all) echo "通用包：真机 + 模拟器都能装（体积约 2 倍）" ;;
  *)   echo "真机包：android-arm64" ;;
esac
