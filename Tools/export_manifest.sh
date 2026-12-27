#!/bin/bash
#
#  HonorCleaner — 导出王者荣耀文件清单 (manifest.json)
#
#  在 TrollStore（巨魔）或越狱 iPhone 上执行（无需 root / sudo）：
#    bash export_manifest.sh /var/mobile/Documents/honor_manifest.json
#  然后把生成的 JSON 传到电脑 / 非越狱版 HonorCleaner App 中离线分析，
#  由 App 生成带安全校验的清理脚本。
#
#  本脚本只读，不修改游戏任何文件。
#

set -u

BUNDLE_ID="com.tencent.tmgp.sgame"
OUTPUT="${1:-/var/mobile/Documents/honor_manifest.json}"
WITH_FINGERPRINT=1
TMPDIR_WORK="${TMPDIR:-/tmp}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --no-fingerprint) WITH_FINGERPRINT=0; shift ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --help|-h)
      echo "用法: sudo bash export_manifest.sh [输出路径] [--no-fingerprint] [--container PATH]"
      exit 0
      ;;
    *) OUTPUT="$1"; shift ;;
  esac
done

file_size() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1" 2>/dev/null || echo 0; }
file_mtime() { stat -f%m "$1" 2>/dev/null || stat -c%Y "$1" 2>/dev/null || echo 0; }

locate_container() {
  local base="/var/mobile/Containers/Data/Application"
  local dir meta bid
  [ -d "$base" ] || return 1
  for dir in "$base"/*; do
    meta="$dir/.com.apple.mobile_container_manager.metadata.plist"
    [ -f "$meta" ] || continue
    bid=$(plutil -extract MCMMetadataIdentifier raw -o - "$meta" 2>/dev/null || true)
    if [ "$bid" = "$BUNDLE_ID" ]; then
      printf '%s' "$dir"
      return 0
    fi
  done
  return 1
}

if [ -z "${CONTAINER:-}" ]; then
  CONTAINER="${CONTAINER_OVERRIDE:-$(locate_container)}" || {
    echo "未找到王者荣耀数据容器 ($BUNDLE_ID)，请用 --container 指定。" >&2
    exit 1
  }
fi

if [ ! -d "$CONTAINER" ]; then
  echo "容器目录不存在: $CONTAINER" >&2
  exit 1
fi

GAME_VERSION="未知"
for dir in /var/mobile/Containers/Bundle/Application/*; do
  meta="$dir/.com.apple.mobile_container_manager.metadata.plist"
  [ -f "$meta" ] || continue
  bid=$(plutil -extract MCMMetadataIdentifier raw -o - "$meta" 2>/dev/null || true)
  if [ "$bid" = "$BUNDLE_ID" ]; then
    for app in "$dir"/Payload/*.app; do
      [ -f "$app/Info.plist" ] || continue
      GAME_VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist" 2>/dev/null || echo "未知")
      break
    done
    break
  fi
done

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

fingerprint_of() {
  local full="$1"
  local hash=""
  if command -v shasum >/dev/null 2>&1; then
    hash=$(head -c 65536 "$full" | shasum -a 256 | awk '{print $1}')
  elif command -v md5 >/dev/null 2>&1; then
    hash=$(head -c 65536 "$full" | md5 -q)
  elif command -v md5sum >/dev/null 2>&1; then
    hash=$(head -c 65536 "$full" | md5sum | awk '{print $1}')
  fi
  printf '%s' "$hash"
}

mkdir -p "$(dirname "$OUTPUT")"
TMP_JSON="$TMPDIR_WORK/honor_manifest.$$.json"
cleanup_tmp() { rm -f -- "$TMP_JSON"; }
trap cleanup_tmp EXIT

{
  printf '{\n'
  printf '  "bundleID": "%s",\n' "$(json_escape "$BUNDLE_ID")"
  printf '  "containerPath": "%s",\n' "$(json_escape "$CONTAINER")"
  printf '  "gameVersion": "%s",\n' "$(json_escape "$GAME_VERSION")"
  printf '  "entries": [\n'
} > "$TMP_JSON"

FIRST=1
COUNT=0
( cd "$CONTAINER" && find . -print ) | while IFS= read -r rel; do
  rel=${rel#./}
  [ -n "$rel" ] && [ "$rel" != "." ] || continue
  full="$CONTAINER/$rel"
  [ -e "$full" ] || continue
  [ -L "$full" ] && continue

  size=$(file_size "$full")
  mtime=$(file_mtime "$full")
  if [ -d "$full" ]; then
    is_dir="true"; size=0; fp=""
  else
    is_dir="false"
    fp=""
    if [ "$WITH_FINGERPRINT" = "1" ] && [ "$size" -ge $((256 * 1024)) ]; then
      fp=$(fingerprint_of "$full")
    fi
  fi

  escaped=$(json_escape "$rel")
  if [ "$FIRST" -eq 1 ]; then FIRST=0; else printf ',\n' >> "$TMP_JSON"; fi
  printf '    {"relativePath": "%s", "size": %s, "modifiedAt": %s, "isDirectory": %s, "fingerprint": "%s"}' \
    "$escaped" "$size" "$mtime" "$is_dir" "$fp" >> "$TMP_JSON"
  COUNT=$((COUNT + 1))
done

printf '\n  ]\n}\n' >> "$TMP_JSON"
mv -- "$TMP_JSON" "$OUTPUT"
echo "已导出 $OUTPUT ($(file_size "$OUTPUT") 字节)"
