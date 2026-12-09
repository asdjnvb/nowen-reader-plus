#!/usr/bin/env bash
# 构建 NowenReader Plus 安卓客户端的 APK。
#
# 关键：PUB_CACHE 必须指到纯英文目录，否则 jni 包里的 CMake 构建会因为
# 用户名含中文（C:\Users\<中文>\...）而失败（ninja: chdir ... No such file or directory）。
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

export JAVA_HOME="${JAVA_HOME:-C:/android-dev/jdk-17.0.21.1+2}"
export PATH="$JAVA_HOME/bin:$PATH"
export PUB_CACHE="${PUB_CACHE:-C:/pub-cache}"
FLUTTER="${FLUTTER:-flutter}"

cd "$(dirname "$0")"

"$FLUTTER" pub get

# abi 会写进产物文件名：只编 x64 的包绝不能再装到真机上，
# 否则 libflutter.so 缺失 → 点开就闪退。
case "${1:-}" in
  emulator|emu|--emulator)
    abi="x64"
    "$FLUTTER" build apk --release --target-platform android-x64
    ;;
  all|--all)
    abi="all"
    "$FLUTTER" build apk --release
    ;;
  *)
    abi=""
    "$FLUTTER" build apk --release --target-platform android-arm64
    ;;
esac

# 产物按 m{N} 递增归档，N = 已有最大版本号 + 1
next=1
for f in ./NowenReader-PRO-m*.apk; do
  [ -e "$f" ] || continue
  n=$(basename "$f" | sed -E 's/^NowenReader-PRO-m([0-9]+)(-[a-z0-9]+)?\.apk$/\1/')
  case "$n" in
    ''|*[!0-9]*) continue ;;
  esac
  [ "$n" -ge "$next" ] && next=$((n + 1))
done

suffix=""
[ -n "$abi" ] && suffix="-$abi"
out="./NowenReader-PRO-m${next}${suffix}.apk"
cp build/app/outputs/flutter-apk/app-release.apk "$out"
echo "OK -> $(pwd)/$out"
case "$abi" in
  x64) echo "警告：这是模拟器包（仅 x86_64），装到手机上会闪退。真机请用 ./build.sh" ;;
  all) echo "通用包：真机 + 模拟器都能装（体积约 2 倍）" ;;
  *)   echo "真机包：android-arm64" ;;
esac
