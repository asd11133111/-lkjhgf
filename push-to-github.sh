#!/usr/bin/env bash
# ============================================================
# 一键上传源码到 GitHub（私有仓库）
# 用法：在本文件所在目录运行  bash push-to-github.sh
# ============================================================
set -e

cd "$(dirname "$0")"

echo ""
echo "=== 上传前检查 ==="
if [ -z "$(git log -1 --format=%H 2>/dev/null)" ]; then
  echo "错误：本地仓库还没有提交。请先运行 git add -A && git commit。"
  exit 1
fi
echo "本地提交：$(git log -1 --oneline)"
echo "文件数量：$(git ls-files | wc -l | tr -d ' ')"
echo ""

# ---- 读取仓库地址 ----
read -r -p "请输入 GitHub 仓库地址（https://github.com/用户名/仓库名.git）: " REPO_URL
REPO_URL="$(echo "$REPO_URL" | sed 's/[[:space:]]//g')"

# 规范化：补全 .git 与 https 前缀
case "$REPO_URL" in
  git@github.com:*)  ;;  # SSH 形式，保持原样
  http*)  case "$REPO_URL" in *.git) ;; *) REPO_URL="${REPO_URL}.git";; esac ;;
  *) echo "错误：地址必须以 https:// 或 git@github.com: 开头。"; exit 1 ;;
esac

# ---- 认证方式 ----
echo ""
echo "选择认证方式："
echo "  1) Personal Access Token（推荐，HTTPS）"
echo "  2) SSH 密钥（需已在本机配置好 github.com 的 key）"
read -r -p "输入 1 或 2: " AUTH_MODE

if [ "$AUTH_MODE" = "2" ]; then
  PUSH_URL="$REPO_URL"
else
  read -r -s -p "请输入 GitHub Personal Access Token（输入时不显示）: " TOKEN
  echo ""
  if [ -z "$TOKEN" ]; then echo "错误：Token 不能为空。"; exit 1; fi
  # 把 token 嵌入 URL 用于本次推送，不写入 .git/config
  PUSH_URL="$(echo "$REPO_URL" | sed "s|https://|https://${TOKEN}@|")"
fi

# ---- 设置 remote 并推送 ----
echo ""
echo "=== 正在推送到 GitHub ==="
git remote remove origin 2>/dev/null || true
git remote add origin "$REPO_URL"

if ! git push -u origin master; then
  echo ""
  echo "推送失败。常见原因："
  echo "  - Token 权限不足（需勾 repo 权限）"
  echo "  - 仓库名/用户名写错，或仓库不存在"
  echo "  - 国内网络无法直连 GitHub，需配置代理后重试"
  # 无论成败都清理 remote 里可能残留的 token
  git remote set-url origin "$REPO_URL" 2>/dev/null || true
  exit 1
fi

# 推送成功后确保 remote 是干净地址（不含 token）
git remote set-url origin "$REPO_URL"

echo ""
echo "=== 上传完成 ==="
echo "仓库地址：$REPO_URL"
echo ""
echo "下一步："
echo "  1. 确认仓库是 Private（Settings → General → 最底部 Danger Zone）"
echo "  2. 按 BUILD_IPA.md 配置 4 个 Secrets"
echo "  3. 到 Actions 页手动 Run workflow 即可自动编译出 IPA"
echo ""
