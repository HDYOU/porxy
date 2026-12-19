#!/usr/bin/env bash
# 解析包含日期的订阅链接（#yyyy# / #MM# / #dd# 占位符）
# 例如 https://nodefree.org/dy/#yyyy#/#MM#/#yyyy##MM##dd#.txt

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

require_arg "$@"

proxy_file="$1"
tmp_proxy_file="${DATA_HOME}/tmp_proxy_url.list"

log "正在对URL文件轮行去重处理."
clean_url_list "${proxy_file}" "${tmp_proxy_file}"
log "URL文件轮行去重完成，共 $(wc -l < "${tmp_proxy_file}") 条."

replace_date_val() {
  local file_path="$1" tmp_date="$2"
  local yyyy MM dd
  yyyy="$(date -d "${tmp_date}" +'%Y')" || return 1
  MM="$(date -d "${tmp_date}" +'%m')" || return 1
  dd="$(date -d "${tmp_date}" +'%d')" || return 1

  # 先替换组合占位符，避免 #yyyy# 被 #MM# 之类规则误伤；统一用 | 做分隔符
  sed -i -e "s|#yyyy#|${yyyy}|g" \
         -e "s|#MM#|${MM}|g" \
         -e "s|#dd#|${dd}|g" "${file_path}"
  log "替换之后的内容（${tmp_date}）："
  cat "${file_path}"
}

cur_date="$(TZ=UTC-8 date +'%Y-%m-%d')"
yesterday_date="$(TZ=UTC-8 date -d 'yesterday' +'%Y-%m-%d')"

tmp_cur_date_proxy_file="${DATA_HOME}/tmp_cur_date_proxy_url.list"
tmp_yesterday_date_proxy_file="${DATA_HOME}/tmp_yesterday_date_proxy_url.list"

cp -f "${tmp_proxy_file}" "${tmp_cur_date_proxy_file}"
cp -f "${tmp_proxy_file}" "${tmp_yesterday_date_proxy_file}"

replace_date_val "${tmp_cur_date_proxy_file}" "${cur_date}"
replace_date_val "${tmp_yesterday_date_proxy_file}" "${yesterday_date}"

bash "${DATA_HOME}/get_proxy.sh" "${tmp_cur_date_proxy_file}"
bash "${DATA_HOME}/get_proxy.sh" "${tmp_yesterday_date_proxy_file}"

rm -f "${tmp_proxy_file}" "${tmp_cur_date_proxy_file}" "${tmp_yesterday_date_proxy_file}"
exit 0
