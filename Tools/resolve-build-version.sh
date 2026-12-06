#!/usr/bin/env bash
set -euo pipefail

# 解析本次打包的唯一递增版本号（默认基于 control 基础版本自动生成四段号，如 7.5.1.1 -> 7.5.1.2）。
#
# 可选环境变量：
#   CUSTOM_VERSION      用户手动指定的版本号（允许带或不带前缀 v，例如 7.5.1.5 或 v7.5.1.5）
#   GITHUB_REPOSITORY   仓库名（owner/repo）；提供且 GH_TOKEN 可用时会同时检查远端 Releases
#   GH_TOKEN            GitHub Token（用于查询已有 Releases/Tags）
#   GITHUB_OUTPUT       如在 GitHub Actions 中运行，自动写入 version / tag / base_version / build_number / prev_tag
#   GITHUB_ENV          如在 GitHub Actions 中运行，自动写入 BUILD_VERSION / RELEASE_TAG / BUILD_NUMBER / PREV_RELEASE_TAG

BASE_VERSION="$(grep -E '^Version:' control 2>/dev/null | head -1 | awk '{print $2}' || true)"
BASE_VERSION="${BASE_VERSION:-7.5.1}"
# 仅保留前三段作为基础版本（防止 control 已被临时写成四段号时无限拼接）
BASE_PREFIX="$(python3 - "$BASE_VERSION" <<'PY'
import re, sys
v = sys.argv[1].strip().lstrip("vV")
m = re.match(r"^(\d+(?:\.\d+){0,2})", v)
print(m.group(1) if m else "7.5.1")
PY
)"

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
  BASE_PREFIX="$BASE_PREFIX" \
  python3 - "$TAGS_FILE" <<'PY'
import os, pathlib, re, sys

base = os.environ["BASE_PREFIX"]
custom = os.environ.get("CUSTOM_VERSION", "").strip()
tags = [
    line.strip()
    for line in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8", errors="ignore").splitlines()
    if line.strip()
]

pat = re.compile(rf"^v?{re.escape(base)}\.(\d+)$")
matched = []
for t in set(tags):
    m = pat.match(t)
    if m:
        matched.append((int(m.group(1)), t))
matched.sort(key=lambda x: x[0])

prev_tag = matched[-1][1] if matched else ""
if not prev_tag:
    # 兜底检查历史首版 tag（如 v7.5.1-adaptive）
    for candidate in (f"v{base}-adaptive", f"v{base}"):
        if candidate in tags:
            prev_tag = candidate
            break

if custom:
    clean_ver = custom.lstrip("vV")
    if not re.match(r"^[0-9][0-9A-Za-z.+~-]*$", clean_ver):
        raise SystemExit(f"Invalid build_version: {custom!r}")
    tag = custom if custom.startswith(("v", "V")) else f"v{clean_ver}"
    version = clean_ver
else:
    next_n = (matched[-1][0] + 1) if matched else 1
    version = f"{base}.{next_n}"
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
