#!/usr/bin/env bash
set -euo pipefail

# 解析本次打包的唯一三段语义化版本号（SemVer: major.minor.patch，如 8.0.0 -> 8.0.1 -> 8.0.2）。
# - 当 control 指定的 major.minor 系列尚未发布过 tag 时，首版直接产出 major.minor.patch（例如 8.0.0）；
# - 当该 major.minor 系列已有已发布 tag 时，自动递增第三段修订号（例如 8.0.0 -> 8.0.1 -> 8.0.2）；
# - 升级次版本或主版本时，只需修改 control（例如改为 8.1.0）或在 CI 中填写 CUSTOM_VERSION。
#
# 可选环境变量：
#   CUSTOM_VERSION      用户手动指定的版本号（允许带或不带前缀 v，例如 8.1.0 或 v8.1.0）
#   GITHUB_REPOSITORY   仓库名（owner/repo）；提供且 GH_TOKEN 可用时会同时检查远端 Releases
#   GH_TOKEN            GitHub Token（用于查询已有 Releases/Tags）
#   GITHUB_OUTPUT       如在 GitHub Actions 中运行，自动写入 version / tag / base_version / build_number / prev_tag
#   GITHUB_ENV          如在 GitHub Actions 中运行，自动写入 BUILD_VERSION / RELEASE_TAG / BUILD_NUMBER / PREV_RELEASE_TAG

BASE_VERSION="$(grep -E '^Version:' control 2>/dev/null | head -1 | awk '{print $2}' || true)"
BASE_VERSION="${BASE_VERSION:-8.0.0}"

read -r MAJOR MINOR BASE_PATCH BASE_PREFIX < <(python3 - "$BASE_VERSION" <<'PY'
import re, sys
v = sys.argv[1].strip().lstrip("vV")
m = re.match(r"^(\d+)\.(\d+)(?:\.(\d+))?", v)
if not m:
    print("8 0 0 8.0")
else:
    maj, min_, pat = int(m.group(1)), int(m.group(2)), int(m.group(3) or 0)
    print(f"{maj} {min_} {pat} {maj}.{min_}")
PY
)

BUILD_NUMBER="$(git rev-parse --short HEAD 2>/dev/null || echo "1")"

TAGS_FILE="$(mktemp)"
trap 'rm -f "$TAGS_FILE"' EXIT

# 1. 收集本地及远端 Git Tags
git tag -l >> "$TAGS_FILE" 2>/dev/null || true
git ls-remote --tags origin 2>/dev/null \
  | awk '{print $2}' \
  | sed -E 's|^refs/tags/||; s|\^\{\}$||' >> "$TAGS_FILE" || true

# 2. 若在 CI 环境或已登录 gh，补充收集 GitHub Releases（兼容尚未拉取或刚创建的 Release）
if [ -n "${GITHUB_REPOSITORY:-}" ] && command -v gh >/dev/null 2>&1; then
  gh release list --repo "$GITHUB_REPOSITORY" --limit 100 --json tagName --jq '.[].tagName' >> "$TAGS_FILE" 2>/dev/null || true
fi

read -r RESOLVED_VERSION RESOLVED_TAG PREV_TAG < <(
  CUSTOM_VERSION="${CUSTOM_VERSION:-}" \
  MAJOR="$MAJOR" \
  MINOR="$MINOR" \
  BASE_PATCH="$BASE_PATCH" \
  python3 - "$TAGS_FILE" <<'PY'
import os, pathlib, re, sys

maj = int(os.environ["MAJOR"])
min_ = int(os.environ["MINOR"])
base_patch = int(os.environ["BASE_PATCH"])
custom = os.environ.get("CUSTOM_VERSION", "").strip()
tags = [
    line.strip()
    for line in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="ignore").splitlines()
    if line.strip()
]

# 匹配当前 major.minor 系列的三段版本（如 v8.0.0、v8.0.1）
series_pat = re.compile(rf"^v?{maj}\.{min_}\.(\d+)$")
series_matched = []
for t in set(tags):
    m = series_pat.match(t)
    if m:
        series_matched.append((int(m.group(1)), t))
series_matched.sort(key=lambda x: x[0])

# 同时收集所有历史纯数字多段版本 tag（兼容旧四段号 v7.5.1.7 与三段号 v8.0.0），用于跨大版本时定位 PREV_TAG
all_ver_pat = re.compile(r"^v?(\d+(?:\.\d+){1,3})$")
all_matched = []
for t in set(tags):
    m = all_ver_pat.match(t)
    if m:
        nums = tuple(int(x) for x in m.group(1).split("."))
        all_matched.append((nums, t))
all_matched.sort(key=lambda x: x[0])

if custom:
    clean_ver = custom.lstrip("vV")
    if not re.match(r"^[0-9][0-9A-Za-z.+~-]*$", clean_ver):
        raise SystemExit(f"Invalid build_version: {custom!r}")
    tag = custom if custom.startswith(("v", "V")) else f"v{clean_ver}"
    version = clean_ver
    prev_candidates = [t for _, t in all_matched if t.lstrip("vV") != clean_ver]
    prev_tag = prev_candidates[-1] if prev_candidates else ""
else:
    if series_matched:
        next_patch = max(series_matched[-1][0] + 1, base_patch)
        prev_tag = series_matched[-1][1]
    else:
        next_patch = base_patch
        prev_tag = all_matched[-1][1] if all_matched else ""
    version = f"{maj}.{min_}.{next_patch}"
    tag = f"v{version}"

print(version, tag, prev_tag if prev_tag else "-")
PY
)

[ "$PREV_TAG" = "-" ] && PREV_TAG=""

APPLY_CONTROL=0
for arg in "$@"; do
  if [ "$arg" = "--apply-control" ]; then
    APPLY_CONTROL=1
  fi
done

if [ "$APPLY_CONTROL" = "1" ] && [ -f control ]; then
  python3 - "$RESOLVED_VERSION" <<'PY'
import pathlib, re, sys
p = pathlib.Path("control")
text = p.read_text(encoding="utf-8")
new_text, n = re.subn(r"^Version:\s*.*$", f"Version: {sys.argv[1]}", text, count=1, flags=re.M)
assert n == 1, "Version line not found in control"
p.write_text(new_text, encoding="utf-8")
PY
  echo "Updated control -> $(grep -E '^Version:' control)"
fi

echo "Resolved build version: ${RESOLVED_VERSION} (tag: ${RESOLVED_TAG}, build: ${BUILD_NUMBER}, prev_tag: ${PREV_TAG:-none})"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "version=${RESOLVED_VERSION}"
    echo "tag=${RESOLVED_TAG}"
    echo "base_version=${BASE_PREFIX}"
    echo "build_number=${BUILD_NUMBER}"
    echo "prev_tag=${PREV_TAG}"
  } >> "$GITHUB_OUTPUT"
fi

if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "BUILD_VERSION=${RESOLVED_VERSION}"
    echo "RELEASE_TAG=${RESOLVED_TAG}"
    echo "BUILD_NUMBER=${BUILD_NUMBER}"
    echo "PREV_RELEASE_TAG=${PREV_TAG}"
  } >> "$GITHUB_ENV"
fi
