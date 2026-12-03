#!/usr/bin/env bash
# 在 fork 的本地 clone 根目录运行：bash /path/to/sync-upstream.sh <命令>
set -euo pipefail

UPSTREAM_URL="https://github.com/my-name-is-alan/iDuanJu.git"
BASELINE_SHA="b379a775b97609256ed72b847a7357b05d3e6bef"
BASELINE_TAG="tvbox-baseline"
MIRROR_BRANCH="upstream-mirror"
PRESERVE_BRANCH="tvbox-preserve"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CORE_LIST="$HERE/tvbox-core-files.txt"
WIRING_LIST="$HERE/tvbox-wiring-files.txt"

usage() {
  cat <<'EOF'
用法: bash sync-upstream.sh <命令>

  init    一次性初始化：打冻结 tag、建两个分支、校验清单
  sync    同步上游：fetch -> 快进镜像分支 -> rebase 交付分支 -> 恢复 TVBox 本体 -> 校验
  verify  只校验：检查 TVBox 本体文件是否齐全、核心接线点是否还在
  restore 只恢复：从冻结 tag 强制恢复所有 TVBox 本体文件（会覆盖工作区同名文件）

设计前提：
  - upstream-mirror 分支永远等于上游 main，禁止在上面写代码
  - tvbox-preserve 分支是交付分支，TVBox 改动只在这里
  - tvbox-baseline tag 冻结在最后一个完整 TVBox 版本，永不移动
  - 本体文件可自动恢复；核心文件里的接线点被上游删除后需人工合并，verify 会逐个报出来
EOF
}

check_repo() {
  git rev-parse --git-dir >/dev/null 2>&1 || { echo "错误：请在 git 仓库根目录运行"; exit 1; }
}

cmd_init() {
  check_repo
  git cat-file -e "${BASELINE_SHA}^{commit}" 2>/dev/null || {
    echo "错误：本地没有基线提交 ${BASELINE_SHA}。请用完整 clone（不要 --depth 1）重新克隆你的 fork。"
    exit 1
  }
  [ -f "$CORE_LIST" ] && [ -f "$WIRING_LIST" ] || { echo "错误：找不到清单文件"; exit 1; }

  git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "$UPSTREAM_URL"
  git fetch upstream main
  git tag -f "$BASELINE_TAG" "$BASELINE_SHA"
  git branch -f "$MIRROR_BRANCH" "$BASELINE_TAG"
  git branch -f "$PRESERVE_BRANCH" "$BASELINE_TAG"
  git checkout "$PRESERVE_BRANCH"
  echo "初始化完成。当前分支: $PRESERVE_BRANCH"
  echo "基线 tag: $BASELINE_TAG -> $BASELINE_SHA"
  echo "本体 $(wc -l < "$CORE_LIST") 个，接线点 $(wc -l < "$WIRING_LIST") 个"
}

cmd_restore() {
  check_repo
  git rev-parse -q --verify "refs/tags/$BASELINE_TAG" >/dev/null || { echo "错误：未初始化，先运行 init"; exit 1; }
  local restored=0 missing=0 f
  while IFS= read -r f; do
    f="${f%$'\r'}"
    [ -n "$f" ] || continue
    if git cat-file -e "$BASELINE_TAG:$f" 2>/dev/null; then
      git checkout "$BASELINE_TAG" -- "$f"
      restored=$((restored + 1))
    else
      echo "基线中不存在: $f"
      missing=$((missing + 1))
    fi
  done < "$CORE_LIST"
  echo "恢复 $restored 个本体文件，基线缺失 $missing 个"
}

cmd_verify() {
  check_repo
  local missing=0 unwired=0 f
  echo "--- 本体文件完整性 ---"
  while IFS= read -r f; do
    f="${f%$'\r'}"
    [ -n "$f" ] || continue
    [ -e "$f" ] || { echo "缺失: $f"; missing=$((missing + 1)); }
  done < "$CORE_LIST"
  echo "缺失合计: $missing"
  echo "--- 核心接线点 ---"
  while IFS= read -r f; do
    f="${f%$'\r'}"
    [ -n "$f" ] || continue
    [ -f "$f" ] || { echo "文件不存在: $f"; unwired=$((unwired + 1)); continue; }
    if ! grep -qiE 'tvbox|maccms|catvod|drpy' "$f"; then
      echo "接线可能丢失: $f"
      unwired=$((unwired + 1))
    fi
  done < "$WIRING_LIST"
  echo "接线可疑合计: $unwired（需人工核对，部分文件原本只有 1 处注释，属误报）"
  [ "$missing" -eq 0 ] || exit 1
}

cmd_sync() {
  check_repo
  git rev-parse -q --verify "refs/tags/$BASELINE_TAG" >/dev/null || { echo "错误：未初始化，先运行 init"; exit 1; }

  echo "[1/5] 取回上游"
  if ! timeout 90 git fetch upstream main; then
    echo "警告：fetch 失败（网络问题），使用已缓存的 upstream/main 继续。"
    echo "当前缓存: $(git rev-parse upstream/main)"
  fi

  echo "[2/5] 快进镜像分支"
  git checkout "$MIRROR_BRANCH"
  git merge --ff-only upstream/main

  echo "[3/5] rebase 交付分支"
  git checkout "$PRESERVE_BRANCH"
  if ! git rebase "$MIRROR_BRANCH"; then
    echo "冲突未解决。处理完后执行: git rebase --continue"
    echo "TVBox 本体文件冲突一律选择保留本地版本；核心文件冲突需人工合并。"
    exit 1
  fi

  echo "[4/5] 恢复 TVBox 本体"
  cmd_restore

  echo "[5/5] 校验"
  cmd_verify || true

  echo "完成。检查 git status 后提交恢复结果："
  echo "  git add -A && git commit -m 'preserve: restore TVBox from baseline'"
}

case "${1:-}" in
  init)    cmd_init ;;
  sync)    cmd_sync ;;
  verify)  cmd_verify ;;
  restore) cmd_restore ;;
  *)       usage ;;
esac
