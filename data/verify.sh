#!/usr/bin/env bash
# 下载并调用 mihomo 做真实代理验证
# 用法：verify.sh --config <文件> --out <文件> [verify.py 的其他参数]

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

MIHOMO_VERSION="${MIHOMO_VERSION:-v1.19.0}"
mihomo_dir="${DATA_HOME}/mihomo"
mihomo_bin="${mihomo_dir}/mihomo"

download_mihomo() {
  local url="https://github.com/MetaCubeX/mihomo/releases/download/${MIHOMO_VERSION}/mihomo-linux-amd64-${MIHOMO_VERSION}.gz"
  mkdir -p "${mihomo_dir}"
  log "下载 mihomo ${MIHOMO_VERSION}"
  if ! fetch "${url}" "${mihomo_dir}/mihomo.gz"; then
    log "mihomo 下载失败：${url}"
    return 1
  fi
  gzip -df "${mihomo_dir}/mihomo.gz" || return 1
  # 解压后文件名取决于压缩包内文件名，统一收敛成 mihomo
  if [ ! -f "${mihomo_bin}" ]; then
    local extracted
    extracted="$(ls "${mihomo_dir}"/mihomo-linux* 2>/dev/null | head -n 1)"
    [ -n "${extracted}" ] && mv -f "${extracted}" "${mihomo_bin}"
  fi
  [ -f "${mihomo_bin}" ] || return 1
  chmod +x "${mihomo_bin}"
  return 0
}

if [ ! -x "${mihomo_bin}" ]; then
  download_mihomo || die "mihomo 准备失败"
fi

exec python3 "${DATA_HOME}/verify.py" --mihomo "${mihomo_bin}" "$@"
