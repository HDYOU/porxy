#!/usr/bin/env bash
# 真实可用性验证：用 mihomo 逐个节点走通一次 HTTP 请求
# 只有真正转发成功的节点会被保留，并输出 base64
#
# 环境变量：
#   VERIFY_TIMEOUT   单节点请求超时（秒，默认 8）
#   VERIFY_WORKERS   并发数（默认 6）

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

require_arg "$@"

file_path="$1"
f_name="$(basename "${file_path}")"
p_dir="$(cd -P "$(dirname "${file_path}")" && pwd)" || die "无法定位目录：${file_path}"
file_path="${p_dir}/${f_name}"

base64_file_path="${p_dir}/${f_name%.*}.base64"

if [ ! -s "${file_path}" ]; then
  log "${file_path} 文件为空，跳过验证"
  base64 --wrap=0 "${file_path}" > "${base64_file_path}"
  exit 0
fi

log "验证前条目数：$(wc -l < "${file_path}")"

verify_args=(
  --config "${file_path}"
  --out "${file_path}.verified"
  --timeout "${VERIFY_TIMEOUT:-8}"
  --workers "${VERIFY_WORKERS:-6}"
  --allow-empty
)

# 明文链接文件保持原格式输出
case "${f_name}" in
  no_code_proxy.txt) verify_args+=(--keep-links) ;;
esac

if ! bash "${DATA_HOME}/verify.sh" "${verify_args[@]}"; then
  err "真实验证失败：${file_path}"
  rm -f "${file_path}.verified"
  exit 1
fi

if [ -s "${file_path}.verified" ]; then
  mv -f "${file_path}.verified" "${file_path}"
else
  err "验证未保留任何节点：${file_path}"
  rm -f "${file_path}.verified"
  : > "${file_path}"
fi

log "验证后条目数：$(wc -l < "${file_path}")"
base64 --wrap=0 "${file_path}" > "${base64_file_path}"
exit 0
