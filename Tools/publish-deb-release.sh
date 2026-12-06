#!/usr/bin/env bash
set -euo pipefail

# 自动将构建产出的 rootless .deb 发布或更新到 GitHub Release，
# 并在 Release 说明顶部自动维护最新构建信息与免鉴权直链（不丢失已有中文功能说明）。

: "${DEB_PATH:?DEB_PATH is required}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
: "${GH_TOKEN:?GH_TOKEN is required}"

if [ ! -f "$DEB_PATH" ]; then
  echo "::error::.deb file not found: $DEB_PATH" >&2
  exit 1
fi

DEB_NAME="$(basename "$DEB_PATH")"
EEVEE_VERSION="$(grep -E '^Version:' control 2>/dev/null | head -1 | awk '{print $2}' || true)"
EEVEE_VERSION="${EEVEE_VERSION:-7.5.1}"

TAG="${RELEASE_TAG:-}"
if [ -z "$TAG" ]; then
  TAG="v${EEVEE_VERSION}-adaptive"
fi

BUILD_COMMIT_FULL="$(git rev-parse HEAD 2>/dev/null || echo "${GITHUB_SHA:-unknown}")"
BUILD_COMMIT_SHORT="$(git rev-parse --short HEAD 2>/dev/null || echo "${BUILD_COMMIT_FULL:0:7}")"
BUILD_BRANCH="${BUILD_BRANCH:-${GITHUB_REF_NAME:-Master}}"
COMMIT_SUBJECT="$(git log -1 --pretty=%s 2>/dev/null || echo "自动化云端构建")"
BUILD_TIME_CST="$(TZ='Asia/Shanghai' date '+%Y-%m-%d %H:%M:%S CST')"
RUN_URL="https://github.com/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID:-}"
DIRECT_URL="https://github.com/${GITHUB_REPOSITORY}/releases/download/${TAG}/${DEB_NAME}"
RELEASE_URL="https://github.com/${GITHUB_REPOSITORY}/releases/tag/${TAG}"

read -r DEB_SIZE DEB_SHA256 < <(python3 - "$DEB_PATH" <<'PY'
import hashlib, os, sys
p = sys.argv[1]
size = os.path.getsize(p)
h = hashlib.sha256()
with open(p, "rb") as f:
    for chunk in iter(lambda: f.read(1 << 20), b""):
        h.update(chunk)
print(size, h.hexdigest())
PY
)
DEB_SIZE_MIB="$(python3 -c "print(f'{${DEB_SIZE} / (1024 * 1024):.2f}')")"

AUTO_BLOCK_FILE="$(mktemp)"
NOTES_FILE="$(mktemp)"
EXISTING_BODY_FILE="$(mktemp)"
RECENT_COMMITS_FILE="$(mktemp)"
trap 'rm -f "$AUTO_BLOCK_FILE" "$NOTES_FILE" "$EXISTING_BODY_FILE" "$RECENT_COMMITS_FILE"' EXIT

git log -n 8 --pretty='- `%h` %s' > "$RECENT_COMMITS_FILE" 2>/dev/null || true

cat > "$AUTO_BLOCK_FILE" <<EOF
<!-- AUTO_BUILD_INFO_START -->
> 🤖 **最新云端自动构建**（${BUILD_TIME_CST}）
> - **产物文件**：\`${DEB_NAME}\`（${DEB_SIZE_MIB} MiB / \`${DEB_SIZE}\` bytes）
> - **SHA-256**：\`${DEB_SHA256}\`
> - **构建源码**：\`${BUILD_BRANCH}\` @ \`${BUILD_COMMIT_SHORT}\`（${COMMIT_SUBJECT}）
> - **构建记录**：[GitHub Actions #${GITHUB_RUN_ID:-local}](${RUN_URL})
> - **免鉴权直链**：\`${DIRECT_URL}\`
<!-- AUTO_BUILD_INFO_END -->
EOF

if gh release view "$TAG" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
  echo "Release '$TAG' already exists — uploading updated .deb asset..."
  gh release upload "$TAG" "$DEB_PATH" --repo "$GITHUB_REPOSITORY" --clobber

  gh release view "$TAG" --repo "$GITHUB_REPOSITORY" --json body --jq '.body // ""' > "$EXISTING_BODY_FILE"

  CUSTOM_NOTES="${RELEASE_NOTES:-}" python3 - "$AUTO_BLOCK_FILE" "$EXISTING_BODY_FILE" "$NOTES_FILE" <<'PY'
import os, pathlib, re, sys

auto_block = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip()
existing = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").strip()
out_path = pathlib.Path(sys.argv[3])
custom = os.environ.get("CUSTOM_NOTES", "").strip()

marker_re = re.compile(
    r"<!-- AUTO_BUILD_INFO_START -->.*?<!-- AUTO_BUILD_INFO_END -->",
    re.DOTALL,
)

if custom:
    body = f"{auto_block}\n\n---\n\n{custom}\n"
elif marker_re.search(existing):
    body = marker_re.sub(lambda _: auto_block, existing, count=1) + "\n"
elif existing:
    body = f"{auto_block}\n\n---\n\n{existing}\n"
else:
    body = f"{auto_block}\n"

out_path.write_text(body, encoding="utf-8")
PY

  gh release edit "$TAG" \
    --repo "$GITHUB_REPOSITORY" \
    --draft=false \
    --prerelease=false \
    --latest \
    --notes-file "$NOTES_FILE"
else
  echo "Release '$TAG' does not exist — creating new Latest release..."
  CUSTOM_NOTES="${RELEASE_NOTES:-}" \
  TAG="$TAG" \
  DIRECT_URL="$DIRECT_URL" \
  python3 - "$AUTO_BLOCK_FILE" "$RECENT_COMMITS_FILE" "$NOTES_FILE" <<'PY'
import os, pathlib, sys

auto_block = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip()
commits = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").strip()
out_path = pathlib.Path(sys.argv[3])
custom = os.environ.get("CUSTOM_NOTES", "").strip()
direct_url = os.environ["DIRECT_URL"]

if custom:
    body = f"{auto_block}\n\n---\n\n{custom}\n"
else:
    commits_section = commits if commits else "- 自动化云端编译发布"
    body = (
        f"{auto_block}\n\n"
        f"## 📝 最近更新提交\n\n"
        f"{commits_section}\n\n"
        f"## 🔗 免鉴权 `.deb` 直链\n\n"
        f"```text\n{direct_url}\n```\n"
    )

out_path.write_text(body, encoding="utf-8")
PY

  gh release create "$TAG" "$DEB_PATH" \
    --repo "$GITHUB_REPOSITORY" \
    --target "$BUILD_COMMIT_FULL" \
    --title "v${EEVEE_VERSION}（自动构建 ${TAG}）" \
    --latest \
    --notes-file "$NOTES_FILE"
fi

echo "Published ${DEB_NAME} to Release ${TAG}: ${RELEASE_URL}"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### 🚀 GitHub Release 已自动更新"
    echo "- **Release 页面：** ${RELEASE_URL}"
    echo "- **免鉴权 \`.deb\` 直链：** ${DIRECT_URL}"
    echo "- **文件大小：** ${DEB_SIZE_MIB} MiB (\`${DEB_SIZE}\` bytes)"
    echo "- **SHA-256：** \`${DEB_SHA256}\`"
  } >> "$GITHUB_STEP_SUMMARY"
fi
