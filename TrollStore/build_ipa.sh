#!/bin/bash
#
#  HonorCleaner (TrollStore edition) — macOS 一键编译打包 IPA
#
#  前置条件：
#    - macOS + Xcode 命令行工具（xcodebuild）
#    - XcodeGen：brew install xcodegen
#    - ldid：brew install ldid（把脱沙盒 entitlements 写入主二进制；TrollStore 安装时会保留）
#
#  关键：TrollStore 不会自动注入 platform-application / no-sandbox，
#        它只保留二进制里已经写好的 entitlements。所以这里必须先用 ldid 签名再打包。
#
#  使用：
#    cd HonorCleaner/TrollStore
#    bash build_ipa.sh
#
#  产物：HonorCleaner/TrollStore/HonorCleaner.ipa
#  安装：把 IPA 通过 AirDrop 或「文件」App 传到 iPhone，在 TrollStore 中选择安装。
#        巨魔会自动注入 platform-application 与 no-container，无需越狱、无需 root。
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

command -v xcodegen >/dev/null 2>&1 || {
  echo "缺少 xcodegen，请先执行：brew install xcodegen" >&2
  exit 1
}
command -v xcodebuild >/dev/null 2>&1 || {
  echo "缺少 xcodebuild，请先安装 Xcode 命令行工具：xcode-select --install" >&2
  exit 1
}
command -v ldid >/dev/null 2>&1 || {
  echo "缺少 ldid，请先执行：brew install ldid" >&2
  exit 1
}

echo "== 1/4 生成 Xcode 工程 =="
xcodegen generate --spec project.yml

echo "== 2/4 编译 Release-iphoneos =="
xcodebuild \
  -project HonorCleaner.xcodeproj \
  -scheme HonorCleaner \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "$SCRIPT_DIR/build" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

APP="$SCRIPT_DIR/build/Build/Products/Release-iphoneos/HonorCleaner.app"
[ -d "$APP" ] || { echo "未找到编译产物：$APP" >&2; exit 1; }
echo "二进制架构："
lipo -info "$APP/HonorCleaner"

echo "== 3/4 写入脱沙盒 entitlements（ldid fakesign）=="
ENT_PLIST="$SCRIPT_DIR/HonorCleaner.entitlements"
ldid -S"$ENT_PLIST" "$APP/HonorCleaner"
EMBEDDED_ENTS="$(ldid -e "$APP/HonorCleaner")"
for key in platform-application com.apple.private.security.no-sandbox \
           com.apple.private.security.storage.AppDataContainers \
           com.apple.private.security.storage.AppBundles \
           com.apple.private.security.container-manager \
           com.apple.security.exception.files.absolute-path.read-write; do
  printf '%s' "$EMBEDDED_ENTS" | grep -q "$key" || {
    echo "entitlements 写入失败：二进制中缺少 $key" >&2
    exit 1
  }
done
echo "已写入并校验 entitlements："
printf '%s\n' "$EMBEDDED_ENTS" | grep -E '<key>|<true|<false' | sed 's/^[[:space:]]*/  /'

echo "== 4/4 打包 IPA =="
TMP_PKG="$(mktemp -d "${TMPDIR:-/tmp}/honorcleaner.XXXXXX")"
trap 'rm -rf -- "$TMP_PKG"' EXIT
mkdir -p "$TMP_PKG/Payload"
cp -R "$APP" "$TMP_PKG/Payload/HonorCleaner.app"
(cd "$TMP_PKG" && zip -qry "$SCRIPT_DIR/HonorCleaner.ipa" Payload)

echo "------------------------------------------------------------"
echo "完成：$SCRIPT_DIR/HonorCleaner.ipa"
echo "安装：AirDrop / 文件 App 传到 iPhone → TrollStore → 安装 IPA（覆盖旧版即可）"
echo "首次打开后，顶部应显示「TrollStore 环境 ... 可读写游戏容器」"
echo "------------------------------------------------------------"
