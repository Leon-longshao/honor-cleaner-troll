#!/bin/bash
#
#  HonorCleaner — 通过 GitHub Actions 云端编译并下载 TrollStore IPA
#
#  用法（在本仓库根目录执行）：
#    GITHUB_TOKEN=ghp_xxxxxxxx bash Tools/github_build.sh [仓库名]
#
#  仓库名默认 honor-cleaner-troll，构建为私有仓库。
#  需要 Fine-grained PAT 权限：Contents (读写)、Actions (读写)、Administration (读写)
#  或 Classic PAT 勾选 repo + workflow。
#
#  流程：创建/复用仓库 → 推送 main → 等待 GitHub Actions 构建 → 下载 IPA artifact。
#  Token 只用于本次推送与 API 调用，不写入 .git/config。
#

set -euo pipefail

REPO="${1:-honor-cleaner-troll}"
: "${GITHUB_TOKEN:?请先设置 GITHUB_TOKEN 环境变量}"

CURL_OPTS=(-sS -m 30 --retry 2 --retry-all-errors)
if curl --help all 2>/dev/null | grep -q -- '--ssl-no-revoke'; then
  CURL_OPTS+=(--ssl-no-revoke)
fi

API="https://api.github.com"
AUTH="Authorization: Bearer ${GITHUB_TOKEN}"

api_get() {
  curl "${CURL_OPTS[@]}" -H "$AUTH" -H "Accept: application/vnd.github+json" "$1"
}

USER=$(api_get "$API/user" | python -c "import sys,json; d=json.load(sys.stdin); print(d.get('login',''))")
if [ -z "$USER" ]; then
  echo "GitHub Token 无效或无法读取用户信息" >&2
  exit 1
fi
echo "GitHub 账号: $USER"

# 创建仓库（若已存在则忽略 422）
CREATE_BODY=$(printf '{"name":"%s","private":true,"auto_init":false}' "$REPO")
HTTP_CODE=$(curl "${CURL_OPTS[@]}" -o /dev/null -w '%{http_code}' \
  -X POST -H "$AUTH" -H "Accept: application/vnd.github+json" \
  -d "$CREATE_BODY" "$API/user/repos")
if [ "$HTTP_CODE" = "201" ]; then
  echo "已创建私有仓库: $USER/$REPO"
elif [ "$HTTP_CODE" = "422" ]; then
  echo "仓库已存在，将直接推送: $USER/$REPO"
else
  echo "创建仓库失败，HTTP $HTTP_CODE" >&2
  exit 1
fi

echo "推送源码到 main ..."
git push -q "https://x-access-token:${GITHUB_TOKEN}@github.com/${USER}/${REPO}.git" HEAD:main

echo "等待 GitHub Actions 构建（首次约 3~6 分钟）..."
RUN_ID=""
for i in $(seq 1 60); do
  RUNS=$(api_get "$API/repos/$USER/$REPO/actions/runs?per_page=5")
  RUN_ID=$(printf '%s' "$RUNS" | python -c "
import sys,json
d=json.load(sys.stdin)
for r in d.get('workflow_runs',[]):
    if r.get('status') in ('queued','in_progress','completed'):
        print(r['id']); break
")
  if [ -n "$RUN_ID" ]; then break; fi
  sleep 5
done

if [ -z "$RUN_ID" ]; then
  echo "未检测到 workflow run，请检查仓库 Actions 是否启用。" >&2
  exit 1
fi
echo "Workflow run: $RUN_ID"

STATUS=""
for i in $(seq 1 90); do
  INFO=$(api_get "$API/repos/$USER/$REPO/actions/runs/$RUN_ID")
  STATUS=$(printf '%s' "$INFO" | python -c "import sys,json;print(json.load(sys.stdin).get('status',''))")
  CONCLUSION=$(printf '%s' "$INFO" | python -c "import sys,json;print(json.load(sys.stdin).get('conclusion') or '')")
  if [ "$STATUS" = "completed" ]; then
    echo "构建结束: $CONCLUSION"
    [ "$CONCLUSION" = "success" ] || { echo "构建失败，请查看 $API/repos/$USER/$REPO/actions/runs/$RUN_ID" >&2; exit 1; }
    break
  fi
  sleep 10
done

if [ "$STATUS" != "completed" ]; then
  echo "构建超时，请到 GitHub Actions 页面查看。" >&2
  exit 1
fi

ARTIFACT_URL=$(api_get "$API/repos/$USER/$REPO/actions/runs/$RUN_ID/artifacts" | python -c "
import sys,json
for a in json.load(sys.stdin).get('artifacts',[]):
    if 'IPA' in a['name'] or a['name'].endswith('.ipa'):
        print(a['archive_download_url']); break
")
if [ -z "$ARTIFACT_URL" ]; then
  echo "未找到 IPA artifact" >&2
  exit 1
fi

ZIP_PATH="${TMPDIR:-/tmp}/honorcleaner_artifact_${RUN_ID}.zip"
curl "${CURL_OPTS[@]}" -L -H "$AUTH" -o "$ZIP_PATH" "$ARTIFACT_URL"
python - "$ZIP_PATH" "$(pwd)/HonorCleaner-TrollStore.ipa" <<'PY'
import sys, zipfile, shutil
with zipfile.ZipFile(sys.argv[1]) as z:
    candidates = [n for n in z.namelist() if n.endswith('.ipa')]
    if not candidates:
        raise SystemExit('artifact 中未找到 .ipa 文件')
    with z.open(candidates[0]) as src, open(sys.argv[2], 'wb') as dst:
        shutil.copyfileobj(src, dst)
print('解压得到:', candidates[0])
PY
rm -f -- "$ZIP_PATH"

echo "------------------------------------------------------------"
echo "IPA 已就绪：$(pwd)/HonorCleaner-TrollStore.ipa"
echo "仓库地址：https://github.com/$USER/$REPO"
echo "安装：把 IPA 传到 iPhone → TrollStore → 安装"
echo "------------------------------------------------------------"
