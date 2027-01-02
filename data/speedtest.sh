#!/usr/bin/env bash
# 用 clash-speedtest 对已验证节点测速：按真实下载速度排序，并剔除过慢节点
#
# 节点按分片并行测试，避免单个 clash-speedtest 逐节点串行导致 CI 超时。
#
# 用法：speedtest.sh <输入配置> <输出配置>
#
# 环境变量：
#   SPEEDTEST_MAX_LATENCY     延迟上限（默认 1500ms）
#   SPEEDTEST_MIN_SPEED       下载速度下限，单位 MB/s（默认 0.3）
#   SPEEDTEST_CONCURRENT      每个分片内的下载并发（默认 6）
#   SPEEDTEST_SHARDS          分片数，同时运行的 clash-speedtest 实例数（默认 6）
#   SPEEDTEST_DOWNLOAD_SIZE   每个节点下载测试字节数（默认 1MB）
#   SPEEDTEST_TIMEOUT         单节点超时（默认 4s）
#   SPEEDTEST_DEADLINE        整体超时（秒，默认 1500），超时后按已有结果排序
#   CLASH_SPEEDTEST_VERSION   使用的版本（默认 v1.8.8）

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

if [ "$#" -lt 2 ]; then
  die "用法：speedtest.sh <输入配置> <输出配置>"
fi

src="$1"
dst="$2"

if [ ! -s "${src}" ]; then
  log "跳过测速：${src} 为空"
  exit 0
fi

version="${CLASH_SPEEDTEST_VERSION:-v1.8.8}"
tool_dir="${DATA_HOME}/clash-speedtest"
tool_bin="${tool_dir}/clash-speedtest"

case "$(uname -m)" in
  x86_64|amd64) asset="Linux_x86_64" ;;
  aarch64|arm64) asset="Linux_arm64" ;;
  armv7l) asset="Linux_armv7" ;;
  *) die "不支持的架构：$(uname -m)" ;;
esac

download_tool() {
  local url="https://github.com/faceair/clash-speedtest/releases/download/${version}/clash-speedtest_${asset}.tar.gz"
  mkdir -p "${tool_dir}"
  log "下载 clash-speedtest ${version}（${asset}）"
  if ! fetch "${url}" "${tool_dir}/cs.tar.gz"; then
    log "clash-speedtest 下载失败：${url}"
    return 1
  fi
  if ! tar -xzf "${tool_dir}/cs.tar.gz" -C "${tool_dir}" 2>/dev/null; then
    log "clash-speedtest 解压失败"
    return 1
  fi
  chmod +x "${tool_bin}" 2>/dev/null || return 1
  return 0
}

if [ ! -x "${tool_bin}" ]; then
  if ! download_tool; then
    log "测速工具不可用，直接保留原始列表"
    cp -f "${src}" "${dst}"
    exit 0
  fi
fi

max_latency="${SPEEDTEST_MAX_LATENCY:-1500ms}"
min_speed="${SPEEDTEST_MIN_SPEED:-0.3}"
concurrent="${SPEEDTEST_CONCURRENT:-6}"
shards="${SPEEDTEST_SHARDS:-6}"
download_size="${SPEEDTEST_DOWNLOAD_SIZE:-1048576}"
timeout_s="${SPEEDTEST_TIMEOUT:-4s}"
deadline="${SPEEDTEST_DEADLINE:-1500}"

work_dir="${tool_dir}/run"
rm -rf "${work_dir}"
mkdir -p "${work_dir}"

# 分片：每个节点一行（  - {...} ），轮流分配到 N 个分片
python3 - "${src}" "${work_dir}" "${shards}" <<'PY'
import sys

src, out_dir, shards = sys.argv[1], sys.argv[2], int(sys.argv[3])
lines = [line for line in open(src, encoding="utf-8", errors="ignore") if line.startswith("  - ")]
buckets = [[] for _ in range(shards)]
for index, line in enumerate(lines):
    buckets[index % shards].append(line)
for index, bucket in enumerate(buckets):
    with open("%s/shard_%d.yaml" % (out_dir, index), "w", encoding="utf-8") as handle:
        handle.write("proxies:\n" + "".join(bucket))
print("分片节点数：%s" % ", ".join(str(len(bucket)) for bucket in buckets))
PY

log "测速：延迟 <= ${max_latency}、下载 >= ${min_speed} MB/s、${shards} 分片 x ${concurrent} 并发"

pids=()
for shard_file in "${work_dir}"/shard_*.yaml; do
  [ -s "${shard_file}" ] || continue
  shard_log="${shard_file%.yaml}.log"
  "${tool_bin}" \
    -c "${shard_file}" \
    -max-latency 10s \
    -min-download-speed 0 \
    -concurrent "${concurrent}" \
    -download-size "${download_size}" \
    -speed-mode download \
    -rename=false \
    -timeout "${timeout_s}" > "${shard_log}" 2>&1 &
  pids+=("$!")
done

# 整体超时保护：到点后按已完成的结果排序
deadline_at=$((SECONDS + deadline))
for pid in "${pids[@]}"; do
  while kill -0 "${pid}" 2>/dev/null; do
    if [ "${SECONDS}" -ge "${deadline_at}" ]; then
      log "测速整体超时（${deadline}s），按已完成结果排序"
      for other in "${pids[@]}"; do kill -TERM "${other}" 2>/dev/null || true; done
      break 2
    fi
    sleep 1
  done
  wait "${pid}" 2>/dev/null || true
done

logs=()
for shard_log in "${work_dir}"/shard_*.log; do
  [ -s "${shard_log}" ] && logs+=("--log" "${shard_log}")
done

if [ "${#logs[@]}" -eq 0 ]; then
  log "测速没有任何结果，保留原始列表"
  cp -f "${src}" "${dst}"
  exit 0
fi

rank_args=(rank --min-speed "${min_speed}" --max-latency "${max_latency%ms}" --out "${dst}")
if python3 "${DATA_HOME}/convert.py" "${rank_args[@]}" "${logs[@]}" "${src}"; then
  log "测速完成：$(grep -c '^  - ' "${dst}" 2>/dev/null || echo 0) 个节点达标"
  exit 0
fi

log "测速后没有节点达标，保留原始列表"
cp -f "${src}" "${dst}"
exit 0
