#!/usr/bin/env bash
set -euo pipefail

# One-command release helper. It keeps the repository's protected flow intact:
# branch -> PR -> CI -> squash merge -> main CI -> optional production deploy.

usage() {
  cat <<'EOF'
用法：
  bash scripts/release-one-command.sh [--title "PR 标题"] [--message "提交信息"] [--deploy]

默认会完成分支推送、创建 PR、等待检查并合并，再等待 main CI。
只有显式传入 --deploy 才会触发生产 workflow_dispatch。
EOF
}

title=""
message=""
deploy=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --title) title="${2:?缺少 --title 值}"; shift 2 ;;
    --message) message="${2:?缺少 --message 值}"; shift 2 ;;
    --deploy) deploy=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage >&2; exit 2 ;;
  esac
done

command -v gh >/dev/null || { echo "需要先安装 gh CLI。" >&2; exit 1; }
gh auth status >/dev/null

repo="$(gh repo view --json nameWithOwner --jq '.nameWithOwner')"
branch="$(git branch --show-current)"
if [[ -z "$branch" || "$branch" == "main" || "$branch" == "master" ]]; then
  echo "请在独立开发分支运行此脚本。当前分支：${branch:-detached}" >&2
  exit 1
fi

if git status --short | grep -E '(^|/)(\.env|\.env\.|id_ed25519|.*\.key)( |$)' >/dev/null; then
  echo "检测到疑似秘密文件，已停止。请先移除它们再发布。" >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  [[ -n "$message" ]] || message="chore: release ${branch}"
  git add -A
  git commit -m "$message"
fi

git push -u origin "$branch"

pr_number="$(gh pr list -R "$repo" --head "$branch" --state open --json number --jq '.[0].number // empty')"
if [[ -z "$pr_number" ]]; then
  [[ -n "$title" ]] || title="$(git log -1 --pretty=%s)"
  pr_number="$(gh pr create -R "$repo" --base main --head "$branch" --title "$title" --body $'由 release-one-command 自动创建。\n\n流程包含分支推送、PR 检查、squash 合并和 main CI。')"
  pr_number="${pr_number##*/}"
fi

echo "等待 PR #$pr_number 检查完成。"
gh pr checks "$pr_number" -R "$repo" --watch --interval 10
gh pr merge "$pr_number" -R "$repo" --squash --delete-branch=false \
  --subject "$(git log -1 --pretty=%s) (#$pr_number)" \
  --body "由 release-one-command 按受保护流程合并。"

merge_sha="$(gh pr view "$pr_number" -R "$repo" --json mergeCommit --jq '.mergeCommit.oid')"
echo "等待 main CI：$merge_sha"

run_id=""
for _ in $(seq 1 60); do
  run_id="$(gh run list -R "$repo" --workflow ci.yml --branch main --limit 20 --json databaseId,headSha,status,conclusion --jq \
    ".[] | select(.headSha == \"$merge_sha\") | [.databaseId,.status,.conclusion] | @tsv" | head -n 1 | cut -f1)"
  [[ -n "$run_id" ]] && break
  sleep 5
done
[[ -n "$run_id" ]] || { echo "未找到 main CI。" >&2; exit 1; }
gh run watch "$run_id" -R "$repo" --exit-status

if [[ "$deploy" == true ]]; then
  gh workflow run deploy.yml -R "$repo" \
    -f "ci_run_id=$run_id" \
    -f "commit_sha=$merge_sha" \
    -f "confirm_production=DEPLOY"
  deploy_id=""
  for _ in $(seq 1 30); do
    deploy_id="$(gh run list -R "$repo" --workflow deploy.yml --branch main --limit 10 --json databaseId,headSha,event --jq \
      ".[] | select(.headSha == \"$merge_sha\" and .event == \"workflow_dispatch\") | .databaseId" | head -n 1)"
    [[ -n "$deploy_id" ]] && break
    sleep 4
  done
  [[ -n "$deploy_id" ]] || { echo "未找到部署运行。" >&2; exit 1; }
  gh run watch "$deploy_id" -R "$repo" --exit-status
else
  echo "main CI 已通过。生产部署未触发，请在明确发布时加 --deploy。"
fi

echo "发布流程完成：$merge_sha"
