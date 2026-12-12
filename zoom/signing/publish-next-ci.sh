#!/usr/bin/env bash
set -euo pipefail
[[ "$GITHUB_REPOSITORY" = handsomelong922/aos-AVP && "$GITHUB_REF" = refs/heads/nova-zoom ]]
[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]]
[[ $# -eq 1 ]]
out=$1
read -r version code < "$out/version.txt"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$code" =~ ^[0-9]+$ ]]
(( code > 2676989 ))
[[ "$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/nova-zoom" --jq .object.sha)" == "$GITHUB_SHA" ]] || { echo 'Ref moved; newer run should publish'; exit 1; }
tag="nova-zoom-v$version-$code"
latest=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)
if [[ "$latest" =~ ^nova-zoom-v[0-9]+\.[0-9]+\.[0-9]+-([0-9]+)$ ]]; then
  (( code > BASH_REMATCH[1] )) || { echo 'An equal or newer release is already published'; exit 1; }
else
  echo 'Unexpected latest release; refusing to publish out of order'; exit 1
fi
(cd "$out"; sha256sum --check SHA256SUMS.txt)
notes=$(mktemp)
trap 'rm -f -- "$notes"' EXIT
cat >"$notes" <<EOF
- 同步上游 NOVA Video Player v$version。
- 剧集 NFO 支持导入和导出播出状态、结束日期；手动重刮削会刷新剧集播出信息。
- 恢复 Trakt 手动导入和上传；自动刮削在保存元数据后同步到 Trakt，并避免无待处理影片时的额外扫描。
- GitHub Actions：$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID
EOF
gh release create "$tag" "$out/"*.apk "$out/SHA256SUMS.txt" --repo "$GITHUB_REPOSITORY" --target "$GITHUB_SHA" --title "NOVA Zoom Next $version ($code)" --notes-file "$notes" --latest
