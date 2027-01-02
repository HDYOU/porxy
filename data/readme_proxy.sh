#!/usr/bin/env bash
# 从 README.md 中收集明文的 v2ray 链接（trojan / ss / ssr / vmess）

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

require_arg "$@"

all_md_file="${DATA_HOME}/no_code_proxy.txt"
[ -f "${all_md_file}" ] || : > "${all_md_file}"

proxy_file="$1"
tmp_proxy_file="${DATA_HOME}/tmp_proxy_url.list"
tmp_file="${DATA_HOME}/tmp_md_proxy.txt"

log "正在对URL文件轮行去重处理."
clean_url_list "${proxy_file}" "${tmp_proxy_file}"
log "URL文件轮行去重完成，共 $(wc -l < "${tmp_proxy_file}") 条."

: > "${tmp_file}"
while IFS= read -r url; do
  [ -n "${url}" ] || continue
  log "正在下载: ${url}"
  if ! fetch "${url}" "${tmp_file}"; then
    log "  └ 下载失败，跳过"
    continue
  fi
  log "  └ 下载成功，提取节点..."
  # 只保留协议行，并按协议优先级输出；统一去掉行尾 \r
  tr -d '\r' < "${tmp_file}" \
    | grep -aE '^(trojan|ss|ssr|vmess)://' \
    >> "${all_md_file}"
  : > "${tmp_file}"
done < "${tmp_proxy_file}"

# 去重 + 排序，避免同一节点重复出现
if [ -s "${all_md_file}" ]; then
  sort -u "${all_md_file}" -o "${all_md_file}"
  log "节点数：$(wc -l < "${all_md_file}")"
fi

rm -f "${tmp_file}" "${tmp_proxy_file}"
exit 0
