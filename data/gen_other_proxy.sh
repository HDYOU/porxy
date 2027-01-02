#!/usr/bin/env bash
# 生成 clash / surfboard 配置
# 优先使用后端（若配置了 PROXY_BACKENDS），后端不可用时用本地 convert.py 生成

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

target_url="https://raw.githubusercontent.com/HDYOU/porxy/main/combine.base64"
proxy_config_url="https://raw.githubusercontent.com/HDYOU/ClashADRule/main/ACL4SSR_Online_AdblockPlus.ini"
proxy_api_url_part="/sub?config=${proxy_config_url}&emoji=true&fdn=true&scv=true&sort=false&tfo=false&url=${target_url}&rename=%60,@%20%60%60%EF%BC%8C@%20%60"
fileter_part="&exclude=%E5%9B%BD%E5%A4%96%E7%9B%B4%E8%BF%9E|%E5%9B%BD-%3E|%E5%8F%B0%E6%B9%BE%E6%B7%B7%E5%90%88|%F0%9F%93%A1%20PING-&include=%F0%9F%87%A8%F0%9F%87%B3|%E4%B8%AD%E5%9B%BD|%E5%AE%89%E5%BE%BD%E7%9C%81|%E7%A7%BB%E5%8A%A8|%E8%81%94%E9%80%9A|%E7%94%B5%E4%BF%A1|%E5%8F%B0%E6%B9%BE|Taiwan|%F0%9F%87%AD%F0%9F%87%B0|%E9%A6%99%E6%B8%AF|%F0%9F%87%AF%F0%9F%87%B5|%E6%97%A5%E6%9C%AC|%F0%9F%87%B8%F0%9F%87%AC|%E6%96%B0%E5%8A%A0%E5%9D%A1|Singapore|%F0%9F%87%B0%F0%9F%87%B7|%E9%9F%A9%E5%9B%BD|%E7%BE%8E%E5%9B%BD|ChatGPT%E8%A7%A3%E9%94%81|%E7%BA%BF%E8%B7%AF|henet.uk|%E7%94%B5%E6%8A%A5%E7%BE%A4|%E5%85%B3%E6%B3%A8|%E5%BB%B6%E6%9C%9F|%E6%B5%81%E9%87%8F|%E9%87%8D%E7%BD%AE|henet.uk|%E5%85%8D%E8%B4%B9%E8%8A%82%E7%82%B9&"
PROXY_BACKENDS="${PROXY_BACKENDS:-}"

base_path="${HOME}/rules"
node_source="${base_path}/all_proxy.txt"
mkdir -p "${base_path}"

# 校验后端输出确实是可用配置
valid_backend_output() {
  local file="$1" kind="$2"
  [ -s "${file}" ] || return 1
  grep -q "error code" "${file}" && return 1
  if [ "${kind}" = "clash" ]; then
    grep -q '^proxies:' "${file}" && grep -q '^proxy-groups:' "${file}"
  else
    grep -q '^\[Proxy\]' "${file}"
  fi
}

try_backend() {
  local out="$1" query="$2" kind="$3" host tmp
  [ -n "${PROXY_BACKENDS}" ] || return 1
  local IFS=','
  for host in ${PROXY_BACKENDS}; do
    [ -n "${host}" ] || continue
    tmp="$(mktemp)"
    log "  └ 尝试后端：${host}"
    if fetch "${host}${proxy_api_url_part}${query}" "${tmp}" && valid_backend_output "${tmp}" "${kind}"; then
      mv -f "${tmp}" "${out}"
      return 0
    fi
    rm -f "${tmp}"
  done
  return 1
}

gen_local() {
  local out="$1" target="$2" with_rules="$3"
  local args=(config --target "${target}" --out "${out}")
  [ "${with_rules}" = "0" ] && args+=(--no-rules)
  # clash / surfboard 配置额外标出"国内已验证"分组
  if [ -f "${DATA_HOME}/cn_allowlist.txt" ]; then
    args+=(--allowlist "${DATA_HOME}/cn_allowlist.txt")
  fi
  python3 "${DATA_HOME}/convert.py" "${args[@]}" "${node_source}"
}

# gen <输出文件> <后端查询串> <后端类型 clash|surfboard> <本地类型 clash|surfboard> <是否带规则 1|0>
gen() {
  local out="$1" query="$2" backend_kind="$3" local_target="$4" with_rules="$5"
  if try_backend "${out}" "${query}" "${backend_kind}"; then
    log "后端生成：${out}"
    return 0
  fi
  if gen_local "${out}" "${local_target}" "${with_rules}"; then
    log "本地生成：${out}"
    return 0
  fi
  rm -f "${out}"
  log "生成失败：${out}"
  return 1
}

log "Gen clash config:"
gen "${base_path}/github-clash.yaml" "${fileter_part}&target=clash" clash clash 1
gen "${base_path}/github-clash-all.yaml" "&target=clash" clash clash 0

log "Gen surfboard config:"
add_managed_config() {
  local file="$1" url="$2"
  [ -s "${file}" ] || return 0
  sed -i '/#!MANAGED-CONFIG/d' "${file}"
  sed -i "1i #!MANAGED-CONFIG ${url} interval=86400 strict=true" "${file}"
}

if gen "${base_path}/github-surfboard.conf" "${fileter_part}&target=surfboard" surfboard surfboard 1; then
  add_managed_config "${base_path}/github-surfboard.conf" \
    "https://mirror.ghproxy.com/https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-surfboard.conf"
fi

if gen "${base_path}/github-surfboard-all.conf" "&target=surfboard" surfboard surfboard 1; then
  add_managed_config "${base_path}/github-surfboard-all.conf" \
    "https://mirror.ghproxy.com/https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-surfboard-all.conf"
fi

exit 0
