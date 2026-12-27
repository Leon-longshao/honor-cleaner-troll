#!/bin/bash
#
#  HonorCleaner — iOS 设备端清理脚本（TrollStore 环境 / 越狱 root 通用）
#
#  权限模型：
#    - TrollStore（巨魔）App 以 mobile (uid 501) 运行，但带 no-container，
#      可直接读写王者荣耀容器，无需 root / sudo；
#    - 越狱 root 环境同样适用。
#    注意：巨魔用户若没有设备端 shell，请直接使用 TrollStore/HonorCleaner.ipa 图形版；
#    本脚本适用于有 shell 的越狱设备或已集成 shell 的巨魔环境。
#
#  用法：
#    bash cleanup.sh                       # 试运行：只分析，不删除
#    bash cleanup.sh --apply               # 删除低风险项（旧赛季/缓存/过期临时文件）
#    bash cleanup.sh --quarantine          # 移动到隔离区，可回滚
#    bash cleanup.sh --include-moderate --apply   # 连同过期资源包一起清理
#
#  安全设计：
#    - 默认 deny-by-default，账号/存档/配置文件硬保护
#    - 只清理超过活跃保护期的旧赛季版本目录与 Caches / tmp
#    - 删除前二次校验路径与保护规则
#    - 兼容 iOS / macOS 自带 bash 3.2（不使用关联数组等新特性）
#

set -u

BUNDLE_ID="com.tencent.tmgp.sgame"
CONTAINER=""
MODE="dry-run"
INCLUDE_MODERATE=0
RECENT_DAYS=7
EXPIRED_DAYS=14
TEMP_HOURS=24
MIN_BYTES=$((64 * 1024))
TMPDIR_WORK="${TMPDIR:-/tmp}"
NOW=$(date +%s)

usage() {
  cat <<'EOF'
用法: sudo bash cleanup.sh [选项]
  --apply              直接删除低风险可清理项
  --quarantine         移动到隔离区（可回滚，清空隔离区后才真正释放空间）
  --include-moderate   额外清理超过 14 天未动的过期资源包
  --container PATH     手动指定游戏数据容器路径（默认自动定位）
  --recent-days N      活跃保护天数（默认 7）
  --help               显示帮助
默认不传执行参数时为试运行（dry-run），不会修改任何文件。
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --apply) MODE="apply"; shift ;;
    --quarantine) MODE="quarantine"; shift ;;
    --include-moderate) INCLUDE_MODERATE=1; shift ;;
    --container) CONTAINER="$2"; shift 2 ;;
    --recent-days) RECENT_DAYS="$2"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage; exit 1 ;;
  esac
done

# 仅供自动化测试 / 特殊环境覆盖（正常使用不需要）
if [ -n "${CONTAINER_OVERRIDE:-}" ] && [ -z "$CONTAINER" ]; then
  CONTAINER="$CONTAINER_OVERRIDE"
fi

file_size() {
  stat -f%z "$1" 2>/dev/null || stat -c%s "$1" 2>/dev/null || echo 0
}

file_mtime() {
  stat -f%m "$1" 2>/dev/null || stat -c%Y "$1" 2>/dev/null || echo 0
}

# 版本号数值比较：$1 < $2 时返回 0（true）
version_lt() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, A, "."); nb = split(b, B, ".");
    n = (na > nb ? na : nb);
    for (i = 1; i <= n; i++) {
      x = (i <= na ? A[i] + 0 : 0);
      y = (i <= nb ? B[i] + 0 : 0);
      if (x < y) { print 1; exit }
      if (x > y) { print 0; exit }
    }
    print 0
  }'
}

extract_version() {
  printf '%s\n' "$1" | sed -nE 's#.*(^|/)(v|ver|version|res|resources?|assets?|bundles?|hotfix|patch|ab)[_-]?(v)?[_-]?([0-9]+\.[0-9]+(\.[0-9]+)*)(/|$).*#\4#p' | head -n 1
}

extract_season() {
  printf '%s\n' "$1" | sed -nE 's#.*(^|/)(season|赛季)[_-]?([0-9]{1,3})(/|$).*#\3#p' | head -n 1
}

# 通过 .com.apple.mobile_container_manager.metadata.plist 定位容器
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

is_resource_pack_path() {
  case "$1" in
    */qtsvfsfile/packages/*|*/qtsresource/packages/*|*/resvfs/packages/*) return 0 ;;
    */qtsvfscache/*|*/com.tencent.smoba/http/*|*/com.tencent.smoba/escher/*) return 0 ;;
    */ips_download/*) return 0 ;;
  esac
  return 1
}

is_protected() {
  local lower
  lower=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  # 游戏按需下载的资源包 / 下载残留位于 Library/Application Support 下，
  # 但属于可重新下载的资源数据（不是账号存档），仅跳过前缀与 .db 保护，关键词仍校验
  if is_resource_pack_path "$lower"; then
    case "$lower" in
      *account*|*savedata*|*playerdata*|*playerpref*|*config*|*setting*|*login*|*token*|*keychain*|*keystore*|*profile*|*security*|*log*) return 0 ;;
      *.plist|*.key|*.json|*.xml|*.txt) return 0 ;;
    esac
    return 1
  fi
  case "$lower" in
    library/preferences/*|library/application\ support/*|library/cookies/*|library/state\ restoration/*) return 0 ;;
  esac
  case "$lower" in
    *account*|*savedata*|*playerdata*|*playerpref*|*config*|*setting*|*login*|*token*|*keychain*|*keystore*|*profile*|*security*|*log*) return 0 ;;
    *.db|*.db_shm|*.db_wal|*.sqlite|*.sqlite3|*.plist|*.key|*.json|*.xml|*.txt) return 0 ;;
  esac
  # Documents 根目录下的文件视为存档配置，一律保护
  case "$lower" in
    documents/*)
      [ "$(printf '%s' "$lower" | tr -cd '/' | wc -c | tr -d ' ')" -eq 1 ] && return 0
      ;;
  esac
  return 1
}

is_resource_ext() {
  case "$1" in
    *.ab|*.assetbundle|*.bundle|*.pak|*.unity3d|*.unity|*.mp4|*.mov|*.wem|*.ogg|*.mp3|*.aac|*.wav|*.png|*.jpg|*.jpeg|*.ktx|*.astc|*.pvr|*.tga|*.zip|*.7z|*.dat|*.bytes|*.manifest) return 0 ;;
    *) return 1 ;;
  esac
}

if [ -z "$CONTAINER" ]; then
  CONTAINER=$(locate_container) || {
    echo "未找到王者荣耀数据容器 ($BUNDLE_ID)。请确认游戏已安装，或用 --container 指定路径。" >&2
    exit 1
  }
fi

if [ ! -d "$CONTAINER" ]; then
  echo "容器目录不存在: $CONTAINER" >&2
  exit 1
fi

if [ ! -r "$CONTAINER" ] || [ ! -x "$CONTAINER" ]; then
  echo "无权限读取容器：$CONTAINER" >&2
  echo "请用 TrollStore 安装 HonorCleaner.ipa（no-container 权限），或在越狱 root 下运行。" >&2
  exit 1
fi

echo "== HonorCleaner =="
echo "容器: $CONTAINER"
echo "运行身份: $(id -un) (uid $(id -u))   [TrollStore 为 mobile/501，越狱为 root/0]"
echo "模式: $MODE   试运行保护期: ${RECENT_DAYS} 天   过期资源阈值: ${EXPIRED_DAYS} 天"

# 生成临时文件清单：相对路径 \t 大小 \t 修改时间
LIST_FILE="$TMPDIR_WORK/honor_cleaner_list.$$.tsv"
PLAN_FILE="$TMPDIR_WORK/honor_cleaner_plan.$$.tsv"
TRASH_DIR="${QUARANTINE_DIR:-/var/mobile/Documents/HonorCleanerTrash}"
cleanup_temp() { rm -f -- "$LIST_FILE" "$PLAN_FILE"; }
trap cleanup_temp EXIT

( cd "$CONTAINER" && find . -type f -print ) | while IFS= read -r rel; do
  rel=${rel#./}
  [ -n "$rel" ] || continue
  full="$CONTAINER/$rel"
  size=$(file_size "$full")
  mtime=$(file_mtime "$full")
  printf '%s\t%s\t%s\n' "$rel" "$size" "$mtime"
done > "$LIST_FILE"

# 推断当前最新资源版本与当前赛季（大于所有扫描到的版本/赛季即为历史）
LATEST_VER=""
for v in $(awk -F'\t' '{print $1}' "$LIST_FILE" | while IFS= read -r p; do extract_version "$p"; done | grep -E '^[0-9]+\.[0-9]' | sort -u); do
  if [ -z "$LATEST_VER" ] || [ "$(version_lt "$LATEST_VER" "$v")" = "1" ]; then
    LATEST_VER="$v"
  fi
done
LATEST_SEASON=$(awk -F'\t' '{print $1}' "$LIST_FILE" | while IFS= read -r p; do extract_season "$p"; done | grep -E '^[0-9]+$' | sort -n | tail -n 1)
echo "推断当前资源版本: ${LATEST_VER:-未知}   当前赛季: ${LATEST_SEASON:-未知}"

safe_bytes=0; safe_count=0
moderate_bytes=0; moderate_count=0
protected_count=0

while IFS="$(printf '\t')" read -r rel size mtime; do
  [ -n "${rel:-}" ] || continue
  age_sec=$(( NOW - mtime ))
  [ "$age_sec" -lt 0 ] && age_sec=0
  age_days=$(( age_sec / 86400 ))
  age_hours=$(( age_sec / 3600 ))

  if is_protected "$rel"; then
    protected_count=$((protected_count + 1))
    continue
  fi

  lower=$(printf '%s' "$rel" | tr 'A-Z' 'a-z')
  category=""
  risk=""

  if [ "${lower#tmp/}" != "$lower" ] && [ "$age_hours" -ge "$TEMP_HOURS" ]; then
    category="临时文件"; risk="safe"

  elif is_resource_pack_path "$lower"; then
    case "$lower" in
      */qtsvfscache/*|*/com.tencent.smoba/http/*|*/com.tencent.smoba/escher/*)
        if [ "$age_days" -ge 30 ]; then
          category="旧资源缓存(30天+)"; risk="safe"
        elif [ "$INCLUDE_MODERATE" = "1" ] && [ "$size" -ge "$MIN_BYTES" ]; then
          category="较新资源缓存(可能仍在用)"; risk="moderate"
        fi ;;
      *)
        if [ "$INCLUDE_MODERATE" = "1" ] && [ "$size" -ge "$MIN_BYTES" ]; then
          case "$lower" in
            */ips_download/*)
              if [ "$age_hours" -ge 24 ]; then category="下载残留"; risk="moderate"; fi ;;
            *)
              if [ "$age_days" -ge 1 ]; then category="游戏资源包"; risk="moderate"; fi ;;
          esac
        fi ;;
    esac

  elif [ "$age_days" -ge "$RECENT_DAYS" ]; then
    ver=$(extract_version "$rel")
    season=$(extract_season "$rel")
    old=0
    reason=""
    if [ -n "$LATEST_VER" ] && [ -n "$ver" ] && [ "$(version_lt "$ver" "$LATEST_VER")" = "1" ]; then
      old=1; reason="旧资源版本 $ver < $LATEST_VER"
    fi
    if [ -n "$LATEST_SEASON" ] && [ -n "$season" ] && [ "$season" -lt "$LATEST_SEASON" ]; then
      old=1; reason="旧赛季 $season < $LATEST_SEASON"
    fi
    if [ "$old" = "1" ]; then
      category="旧赛季/旧版本($reason)"; risk="safe"
    elif [ "${lower#library/caches/}" != "$lower" ]; then
      category="Caches 缓存"; risk="safe"
    elif [ "$INCLUDE_MODERATE" = "1" ] && [ "$size" -ge "$MIN_BYTES" ] && [ "$age_days" -ge "$EXPIRED_DAYS" ] && is_resource_ext "$lower"; then
      category="过期资源包"; risk="moderate"
    fi
  fi

  [ -z "$category" ] && continue
  printf '%s\t%s\t%s\t%s\n' "$rel" "$size" "$risk" "$category" >> "$PLAN_FILE"
  if [ "$risk" = "safe" ]; then
    safe_bytes=$((safe_bytes + size)); safe_count=$((safe_count + 1))
  else
    moderate_bytes=$((moderate_bytes + size)); moderate_count=$((moderate_count + 1))
  fi
done < "$LIST_FILE"

[ -f "$PLAN_FILE" ] || : > "$PLAN_FILE"

echo "------------------------------------------------------------"
echo "受保护文件: $protected_count"
echo "低风险可清理: $safe_count 个 / $safe_bytes 字节"
echo "中风险可选清理: $moderate_count 个 / $moderate_bytes 字节"
echo "------------------------------------------------------------"
echo "低风险项 Top 15（按大小）:"
awk -F'\t' '$3=="safe"' "$PLAN_FILE" | sort -t"$(printf '\t')" -k2,2nr | head -n 15 | while IFS="$(printf '\t')" read -r rel size risk cat; do
  printf '  %10d B  %s  [%s]\n' "$size" "$rel" "$cat"
done

if [ "$MODE" = "dry-run" ]; then
  echo "试运行结束，未修改任何文件。确认无误后使用 --apply 或 --quarantine。"
  exit 0
fi

deleted=0; freed=0; failed=0
while IFS="$(printf '\t')" read -r rel size risk cat; do
  # 删除前二次校验（防止计划文件被篡改或路径异常）
  case "$rel" in
    ""|/*|*..*) echo "跳过非法路径: $rel" >&2; failed=$((failed + 1)); continue ;;
  esac
  if is_protected "$rel"; then
    echo "跳过受保护路径: $rel" >&2
    continue
  fi
  target="$CONTAINER/$rel"
  [ -f "$target" ] || continue

  if [ "$MODE" = "quarantine" ]; then
    dest="$TRASH_DIR/$rel"
    mkdir -p "$(dirname "$dest")" 2>/dev/null || { failed=$((failed + 1)); continue; }
    [ -f "$dest" ] && rm -f -- "$dest"
    if mv -- "$target" "$dest" 2>/dev/null; then
      deleted=$((deleted + 1)); freed=$((freed + size))
    else
      failed=$((failed + 1))
    fi
  else
    if rm -f -- "$target" 2>/dev/null; then
      deleted=$((deleted + 1)); freed=$((freed + size))
    else
      failed=$((failed + 1))
    fi
  fi
done < "$PLAN_FILE"

echo "完成：处理 $deleted 个文件，释放 $freed 字节，失败 $failed 个。"
if [ "$MODE" = "quarantine" ]; then
  echo "隔离区: $TRASH_DIR（确认游戏正常后执行 rm -rf \"$TRASH_DIR\" 才真正释放空间）"
fi
