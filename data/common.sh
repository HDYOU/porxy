#!/usr/bin/env bash
# 公共函数库：所有脚本通过 source 引用
# 说明：wget 使用 -O 时即使下载失败也会创建空文件，
#       因此这里统一用退出码判断下载结果，失败时删除残file。

if [ -n "${BASH_SOURCE[0]:-}" ]; then
  _COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  _COMMON_DIR="$(cd "$(dirname "$0")" && pwd)"
fi
export DATA_HOME="${_COMMON_DIR}"
export HOME="$(cd "${DATA_HOME}/.." && pwd)"

# 日志
log() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }

# 失败退出
die() {
  err "ERROR: $*"
  exit 1
}

# 校验必填参数：需要 1 个非空参数
require_arg() {
  [ "$#" -ge 1 ] || die "缺少参数：需要传入 URL 列表文件路径"
  [ -n "$1" ] || die "参数为空：需要传入 URL 列表文件路径"
  [ -f "$1" ] || die "文件不存在：$1"
}

# 下载：fetch <url> <outfile>
# 成功返回 0 且文件非空；失败返回 1 并清除残留文件
fetch() {
  local url="$1" out="$2" rc=0
  wget --no-check-certificate -q -t 3 -T 20 -O "$out" "$url" || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -s "$out" ]; then
    rm -f "$out"
    return 1
  fi
  return 0
}

# 列表文件去重（去空行、去注释、排序去重）
clean_url_list() {
  local src="$1" dst="$2"
  sed -e '/^[[:space:]]*$/d' -e '/^[[:space:]]*#/d' "$src" \
    | sed -e 's/[[:space:]]*$//' \
    | sort -u > "$dst"
}

# URL 编码：仅编码会破坏查询参数的保留字符
# 注意：不编码 % ，避免把已有的 %XX 二次编码
url_encode() {
  local s="$1"
  s="${s//:/%3A}"
  s="${s//\//%2F}"
  s="${s//\?/%3F}"
  s="${s//=/%3D}"
  s="${s//&/%26}"
  s="${s//#/%23}"
  printf '%s' "$s"
}

# 节点去重：按 name 保留第一次出现的节点块
# 兼容 block 风格（- name: xxx）与 flow 风格（- {name: "xxx", ...}）
dedup_nodes() {
  awk '
    function flush() {
      if (collecting) {
        if (keep) printf "%s", block
        collecting = 0
        block = ""
      }
    }
    /^[[:space:]]*-[[:space:]]/ {
      flush()
      block = $0 ORS
      keep = 1
      name = ""
      if (match($0, /name:[[:space:]]*"[^"]*"/)) {
        name = substr($0, RSTART + 5, RLENGTH - 5)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
        sub(/^"/, "", name)
        sub(/"$/, "", name)
      } else if (match($0, /name:[[:space:]]*[^,}]+/)) {
        name = substr($0, RSTART + 5, RLENGTH - 5)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      }
      if (name != "") {
        if (name in seen) keep = 0
        else seen[name] = 1
      }
      collecting = 1
      next
    }
    {
      if (collecting) block = block $0 ORS
      else print
    }
    END { flush() }
  ' "$1"
}
