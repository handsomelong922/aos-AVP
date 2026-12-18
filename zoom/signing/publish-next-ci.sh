#!/usr/bin/env bash
set -euo pipefail
[[ "$GITHUB_REPOSITORY" = handsomelong922/aos-AVP && "$GITHUB_REF" = refs/heads/nova-zoom ]]
[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]]
[[ $# -eq 1 ]]
out=$1
read -r version code < "$out/version.txt"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$code" =~ ^[0-9]+$ ]]
(( code > 2677682 ))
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
- 修复从其他应用打开受保护的视频时可能闪退的问题，改进播放和文件信息读取。
- 修复播放刚开始时画面输出中断的问题，警告日志不再记录内容文件路径。
- 改进外接存储重新挂载后的媒体扫描；开启 50 Hz 电影模式后，PCM 音频也能自动适配，并保留手动倍速设置。
- 电视时钟按播放器已确认的电影适配倍速估算结束时间，不改保存的手动倍速。
- GitHub Actions：$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID
EOF
gh release create "$tag" "$out/"*.apk "$out/SHA256SUMS.txt" --repo "$GITHUB_REPOSITORY" --target "$GITHUB_SHA" --title "NOVA Zoom Next $version ($code)" --notes-file "$notes" --latest
