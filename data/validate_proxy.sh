#!/usr/bin/env bash
# 校验并清理抓取结果：
#   - 去掉空行 / 注释行
#   - 节点数为 0 时把文件清空，交给后续步骤跳过
#   - clash 节点按 name 去重，v2ray 链接按整行去重

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

all_proxy_file="${DATA_HOME}/all_proxy.txt"
api_proxy_file="${DATA_HOME}/api_proxy.txt"
no_code_proxy_file="${DATA_HOME}/no_code_proxy.txt"

# 校验 clash 格式文件：至少有一个 "  - " 节点行才算有效
validate_clash_file() {
  local f="$1" name
  name="$(basename "${f}")"
  [ -f "${f}" ] || { : > "${f}"; return 0; }

  sed -i -e '/^[[:space:]]*$/d' "${f}"
  local count
  count="$(grep -c '^[[:space:]]*-[[:space:]]' "${f}" || true)"

  if [ "${count:-0}" -le 0 ]; then
    log "${name} 代理为空"
    : > "${f}"
    return 0
  fi

  # 去掉重复的 proxies: 头，保证只有一个，且位于首行
  sed -i '/^proxies:[[:space:]]*$/d' "${f}"
  { printf 'proxies:\n'; cat "${f}"; } > "${f}.tmp" && mv -f "${f}.tmp" "${f}"

  # 按节点名去重
  dedup_nodes "${f}" > "${f}.dedup" && mv -f "${f}.dedup" "${f}"

  count="$(grep -c '^[[:space:]]*-[[:space:]]' "${f}" || true)"
  log "${name} 有效节点数：${count}"
  if [ "${count:-0}" -le 0 ]; then
    : > "${f}"
  fi
}

# 校验 v2ray 明文链接文件
validate_link_file() {
  local f="$1" name count
  name="$(basename "${f}")"
  [ -f "${f}" ] || { : > "${f}"; return 0; }

  tr -d '\r' < "${f}" \
    | grep -aE '^(trojan|ss|ssr|vmess|vless)://' \
    | sort -u > "${f}.tmp" || true

  count="$(wc -l < "${f}.tmp" | tr -d ' ')"
  if [ "${count:-0}" -le 0 ]; then
    log "${name} 代理为空"
    : > "${f}"
  else
    mv -f "${f}.tmp" "${f}"
    log "${name} 有效节点数：${count}"
    return 0
  fi
  rm -f "${f}.tmp"
}

log "validate_proxy ..."
validate_clash_file "${all_proxy_file}"
validate_clash_file "${api_proxy_file}"
validate_link_file "${no_code_proxy_file}"

exit 0
