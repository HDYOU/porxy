#!/usr/bin/env bash
# 主流程：抓取 -> 校验 -> 测速 -> 合并 -> 生成配置

set -uo pipefail

_COMMON="$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=common.sh
. "${_COMMON}"

bash "${HOME}/data/init.sh" || die "初始化失败"

rules_path="${HOME}/rules"
rm -rf "${rules_path}"
mkdir -p "${rules_path}"
cd "${rules_path}" || die "无法进入 ${rules_path}"

###################### 从 readme 读取 v2ray 格式的代理
bash "${DATA_HOME}/readme_proxy.sh" "${DATA_HOME}/list/readme.list"

###################### 网站解析 代理URL，内容是加密的 v2ray / clash
echo "" > clashx.url
if fetch "https://clashx.org/clashx-node/" clashx.html; then
  awk '/\/api\/v1\/client\/subscribe/' clashx.html \
    | awk '{ print $1"&rename=%60$@%20-%20ClashX节点%60" }' >> clashx.url
else
  log "clashx 页面获取失败，跳过"
fi

### snakem982/ 代理池发布信息
echo "" >> clashx.url
log "proxy pool : "
if fetch "https://raw.githubusercontent.com/snakem982/proxypool/main/README.md" README.md; then
  awk '/https:\/\/raw./' README.md | grep -E "\.txt$" \
    | sed -e 's|https://ghproxy.com/||' -e 's|https://github.moeyy.xyz/||' \
    | awk '{ print $1"?&_t=1&rename=%60$@%20-%20ProxyPool代理池%60"}' >> clashx.url
else
  log "snakem982/proxypool README 获取失败，跳过"
fi

log "clashx.url 内容："
cat clashx.url

## 执行解析
bash "${DATA_HOME}/get_proxy.sh" clashx.url

# data 获取 data 代理
bash "${DATA_HOME}/get_proxy.sh" "${DATA_HOME}/list/proxy.list"

# proxy_pool 代理池 代理
bash "${DATA_HOME}/get_proxy.sh" "${DATA_HOME}/list/proxy_pool.list"

# 日期变化的订阅链接
bash "${DATA_HOME}/free_proxy_with_date.sh" "${DATA_HOME}/list/free_node_with_date.list"

###################### 本地转换：把抓到的原始内容统一解析成 clash 节点
# 依赖 PyYAML
python3 -c 'import yaml' 2>/dev/null || die "缺少 PyYAML，请先执行 pip install pyyaml"

convert_spool() {
  local spool_dir="$1" out_file="$2" label="$3"
  local files=()
  local f
  for f in "${spool_dir}"/*.dat; do
    [ -s "${f}" ] && files+=("${f}")
  done
  if [ "${#files[@]}" -eq 0 ]; then
    log "${label}：没有抓到原始数据"
    printf 'proxies:\n' > "${out_file}"
    return 0
  fi
  log "${label}：开始转换 ${#files[@]} 个原始文件"
  if ! python3 "${DATA_HOME}/convert.py" nodes --drop-bad -o "${out_file}" "${files[@]}"; then
    log "${label}：转换失败"
    printf 'proxies:\n' > "${out_file}"
  fi
}

convert_spool "${DATA_HOME}/spool/main" "${DATA_HOME}/all_proxy.txt" "普通节点"
convert_spool "${DATA_HOME}/spool/api" "${DATA_HOME}/api_proxy.txt" "API 节点"

# 校验：空结果直接清空文件，后续步骤自动跳过
bash "${DATA_HOME}/validate_proxy.sh"

###################### 测速
cd "${rules_path}" || die "无法进入 ${rules_path}"

############### v2ray 格式的代理验证（真实 HTTP 请求）
filename="no_code_proxy.txt"
cp -f "${DATA_HOME}/${filename}" "${filename}"
bash "${DATA_HOME}/test_proxy.sh" "${filename}" || die "真实验证失败：${filename}"

############### clash 格式的代理验证
filename="all_proxy.txt"
cp -f "${DATA_HOME}/${filename}" "${filename}"
bash "${DATA_HOME}/test_proxy.sh" "${filename}" || die "真实验证失败：${filename}"

################### 测速：按 clash-speedtest 的真实下载速度排序并剔除过慢节点
if [ -s "${rules_path}/all_proxy.txt" ]; then
  st_in="${rules_path}/tmp_speed_in.yaml"
  st_out="${rules_path}/tmp_speed_out.yaml"
  if python3 "${DATA_HOME}/convert.py" config --no-rules --out "${st_in}" "${rules_path}/all_proxy.txt" \
    && bash "${DATA_HOME}/speedtest.sh" "${st_in}" "${st_out}" \
    && grep -q 'name:' "${st_out}" 2>/dev/null; then
    mv -f "${st_out}" "${rules_path}/all_proxy.txt"
    base64 --wrap=0 "${rules_path}/all_proxy.txt" > "${rules_path}/all_proxy.base64"
    log "测速后保留：$(grep -c '^  - ' "${rules_path}/all_proxy.txt") 个节点（按下载速度排序）"
  else
    log "测速未产出结果，保留验证后的列表"
  fi
  rm -f "${st_in}" "${st_out}"
fi

################### 合并代理
cd "${HOME}" || die "无法进入 ${HOME}"
log "combine ..."
ls -ls rules/*.txt || true
echo "" > combine.txt
cat rules/*.txt >> combine.txt

# 统计节点数：v2ray 链接行 + clash 节点行
node_count=$(awk '
  /^(trojan|ss|ssr|vmess|vless):\/\// { n++; next }
  /^[[:space:]]*-[[:space:]]/ { n++ }
  END { print n + 0 }
' combine.txt)
node_count="${node_count:-0}"
log "合并后节点数：${node_count}"
if [ "${node_count}" -le 0 ]; then
  err "本次抓取结果为空，跳过配置生成与提交"
  exit 1
fi

base64 --wrap=0 combine.txt > combine.base64

## 生成其他配置
bash "${DATA_HOME}/gen_other_proxy.sh" || log "部分配置生成失败，已保留旧文件"

# 清理中间产物（原始抓取内容不入库）
rm -rf "${HOME}/lite" "${DATA_HOME}/lite" "${DATA_HOME}/mihomo" "${DATA_HOME}/clash-speedtest"
rm -rf "${DATA_HOME}/spool"
rm -f "${rules_path}"/*.md "${rules_path}"/*.html
rm -rf "${rules_path}"/tmp_*
rm -f "${DATA_HOME}"/tmp_*
rm -rf "${HOME}/.wget-hsts"

exit 0
