#!/usr/bin/env bash
# 抓取订阅源原始内容并做基础分类（普通节点 / API 节点）
# 节点解析统一交给 convert.py 完成，因此这里只负责"下载 + 分拣"
#
# 可选：设置 PROXY_BACKENDS（逗号分隔）时，直连失败会依次尝试这些 subconverter 后端

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

proxy_api_url_part="/sub?target=clash&list=true&url="
# 后端列表默认留空：公共 subconverter 已大面积失效，直连 + 本地转换更可靠
PROXY_BACKENDS="${PROXY_BACKENDS:-}"

require_arg "$@"

spool_main="${DATA_HOME}/spool/main"
spool_api="${DATA_HOME}/spool/api"
mkdir -p "${spool_main}" "${spool_api}"

proxy_file="$1"
tmp_proxy_file="${DATA_HOME}/tmp_proxy_url.list"
tmp_file="${DATA_HOME}/tmp_proxy.txt"
seq_file="${DATA_HOME}/tmp_proxy_seq"
[ -f "${seq_file}" ] || echo 0 > "${seq_file}"

log "正在对URL文件轮行去重处理."
clean_url_list "${proxy_file}" "${tmp_proxy_file}"
log "URL文件轮行去重完成，共 $(wc -l < "${tmp_proxy_file}") 条."

save_spool() {
  local dir="$1" content="$2"
  local seq
  seq=$(( $(cat "${seq_file}") + 1 ))
  echo "${seq}" > "${seq_file}"
  printf '%s' "${content}" > "${dir}/src_$(printf '%04d' "${seq}").dat"
}

# 直连失败时尝试后端转换
try_backends() {
  local raw_url="$1" out="$2" host encoded
  [ -n "${PROXY_BACKENDS}" ] || return 1
  encoded="$(url_encode "${raw_url}")"
  local IFS=','
  for host in ${PROXY_BACKENDS}; do
    [ -n "${host}" ] || continue
    log "  └ 尝试后端：${host}"
    if fetch "${host}${proxy_api_url_part}${encoded}" "${out}" && grep -q 'proxies:' "${out}"; then
      return 0
    fi
  done
  return 1
}

while IFS= read -r raw_url; do
  [ -n "${raw_url}" ] || continue
  : > "${tmp_file}"
  log "正在下载: ${raw_url}"

  if ! fetch "${raw_url}" "${tmp_file}"; then
    if try_backends "${raw_url}" "${tmp_file}"; then
      log "  └ 后端转换成功"
    else
      log "  └ 下载失败，跳过"
      continue
    fi
  fi

  content="$(cat "${tmp_file}")"

  # 无效订阅提示
  if printf '%s' "${content}" | grep -q "The following link does"; then
    log "  └ 订阅链接无效，跳过"
    continue
  fi

  # 没有流量的节点
  if printf '%s' "${content}" | grep -qE "剩余流量[：:][[:space:]]*0([[:space:]]*(B|GB))?"; then
    log "  └ 剩余流量为 0，跳过"
    continue
  fi

  # API 节点 / 泡泡狗节点：token 有时效，无法在 GitHub 中测速，单独归档
  if printf '%s' "${content}" | grep -q "距离下次重置剩余" \
     || printf '%s' "${content}" | grep -q "泡泡狗"; then
    log "  └ API 节点，归档到 api"
    save_spool "${spool_api}" "${content}"
    continue
  fi

  save_spool "${spool_main}" "${content}"
  log "  └ 已保存（$(printf '%s' "${content}" | wc -c) 字节）"
done < "${tmp_proxy_file}"

rm -f "${tmp_file}" "${tmp_proxy_file}"
exit 0
