#!/usr/bin/env bash
# 初始化数据文件（每次运行前重置，避免上次的脏数据残留）

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

all_proxy_file="${DATA_HOME}/all_proxy.txt"
api_proxy_file="${DATA_HOME}/api_proxy.txt"
no_code_proxy_file="${DATA_HOME}/no_code_proxy.txt"

printf 'proxies:\n' > "${all_proxy_file}"
printf 'proxies:\n' > "${api_proxy_file}"
: > "${no_code_proxy_file}"

# 原始抓取内容（由 get_proxy.sh 写入，run.sh 统一转换）
rm -rf "${DATA_HOME}/spool"
mkdir -p "${DATA_HOME}/spool/main" "${DATA_HOME}/spool/api"

# 清理上次运行可能残留的临时文件
rm -f "${DATA_HOME}"/tmp_*.list "${DATA_HOME}"/tmp_*.txt "${DATA_HOME}"/tmp_proxy_seq

exit 0
