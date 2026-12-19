#!/usr/bin/env bash
# 在国内网络执行：验证当前发布列表，并刷新 data/cn_allowlist.txt
#
# 用途：CI 在海外跑，无法判断"国内是否可连"。定期在国内机器上执行本脚本，
#       把国内真实可用的节点指纹写入白名单，CI 生成配置时会单独成组
#       「🇨🇳 国内可用」，并排在选择列表最前面。
#
# 用法：
#   bash data/cn_probe.sh                       # 验证线上最新的 clash 配置
#   bash data/cn_probe.sh <订阅链接或本地文件>   # 验证指定列表
#   WORKERS=8 bash data/cn_probe.sh             # 提高并发

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

src="${1:-https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-clash.yaml}"
tmp="$(mktemp -d)"
target="${tmp}/cn_nodes.yaml"

cleanup() { rm -rf "${tmp}"; }
trap cleanup EXIT

if [ -f "${src}" ]; then
  cp -f "${src}" "${target}"
elif ! fetch "${src}" "${target}"; then
  die "下载失败：${src}"
fi

bash "${DATA_HOME}/verify.sh" \
  --config "${target}" \
  --out "${tmp}/verified.yaml" \
  --write-allowlist "${DATA_HOME}/cn_allowlist.txt" \
  --workers "${WORKERS:-6}"
