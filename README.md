# porxy

自动聚合免费代理节点，定时测速后生成 Clash / Surfboard 订阅配置。
由 GitHub Actions 每 2 小时执行一次，运行结果以单次快照的方式回写本仓库。

## 订阅地址

| 用途 | 地址 |
| --- | --- |
| 全部节点（base64） | `https://raw.githubusercontent.com/HDYOU/porxy/main/combine.base64` |
| Clash（含分流规则 / 去广告） | `https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-clash.yaml` |
| Clash（仅节点，无分流） | `https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-clash-all.yaml` |
| Surfboard（含分流规则） | `https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-surfboard.conf` |
| Surfboard（仅节点） | `https://raw.githubusercontent.com/HDYOU/porxy/main/rules/github-surfboard-all.conf` |

## 目录结构

```
data/
  run.sh                      主流程：抓取 → 转换 → 校验 → 测速 → 合并 → 生成配置
  common.sh                   公共函数（日志、下载、URL 编码、节点去重）
  init.sh                     每次运行前重置数据文件，清理临时文件
  convert.py                  本地节点转换：v2ray 链接 / base64 订阅 / clash yaml → clash 节点
  verify.py                   真实可用性验证：起 mihomo 逐节点走通一次 HTTP 请求
  verify.sh                   下载 mihomo 内核并调用 verify.py
  speedtest.sh                用 clash-speedtest 测下载速度，分片并行，按速度排序并剔除慢节点
  cn_probe.sh                 在国内网络执行，刷新国内白名单（cn_allowlist.txt）
  cn_allowlist.txt            国内验证通过的节点指纹，用于生成「🇨🇳 国内可用」分组
  get_proxy.sh                抓取订阅源原始内容并按普通/API 节点分拣
  readme_proxy.sh             从 README 里抓明文 v2ray 链接（trojan/ss/ssr/vmess）
  free_proxy_with_date.sh     解析带日期的订阅链接（#yyyy# / #MM# / #dd#）
  validate_proxy.sh           校验结果，空结果清空文件并交给后续步骤跳过
  test_proxy.sh               调用 verify 做真实验证，并输出 base64
  gen_other_proxy.sh          生成 clash / surfboard 配置（后端优先，本地兜底）
  list/                       订阅源列表（proxy / proxy_pool / readme / 带日期节点）
rules/                        生成物：配置、节点列表、base64
combine.txt / combine.base64  所有节点的汇总与 base64
```

## 本地运行

```bash
git clone https://github.com/HDYOU/porxy.git
cd porxy
bash data/run.sh
```

依赖：`bash`、`wget`、`curl`、`sed`、`awk`、`gzip`、`base64`、`python3` + `PyYAML`。
验证用的 `mihomo` 二进制会自动从 [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) 下载（v1.19.0）。

可选环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PROXY_BACKENDS` | 空 | 逗号分隔的 subconverter 后端地址。留空时完全本地转换，不依赖任何在线服务 |
| `VERIFY_TIMEOUT` | `8` | 单节点验证超时（秒） |
| `SPEEDTEST_MIN_SPEED` | `0.3` | 下载速度下限（MB/s），低于此值不发布 |
| `SPEEDTEST_MAX_LATENCY` | `1500ms` | 延迟上限，超过不发布 |
| `SPEEDTEST_SHARDS` | `6` | 分片数，同时运行的 clash-speedtest 实例数 |
| `SPEEDTEST_DEADLINE` | `1500` | 测速整体超时（秒），到点后按已完成结果排序 |
| `VERIFY_WORKERS` | `6` | 并发验证数，每个并发使用独立 mihomo 监听端口 |
| `MIHOMO_VERSION` | `v1.19.0` | 使用的 mihomo 版本 |

## 处理逻辑

1. `init.sh` 重置 `all_proxy.txt` / `api_proxy.txt` / `no_code_proxy.txt`，清空 `spool/`。
2. `get_proxy.sh` 直连下载订阅源（失败重试 3 次），内容按普通节点 / API 节点分拣到 `spool/`。
3. `convert.py` 把原始内容统一转成 clash 节点：支持 vmess / vless / trojan / ss / ssr / hysteria2
   链接、base64 订阅、以及已有 clash yaml，输出时按连接要素去重并保证节点名唯一。
4. `convert.py --drop-bad` 丢掉实测可用率为 0 的弱口令节点（如 `123456`）和老旧 ss 加密
   （`aes-256-cfb`、`rc4-md5` 等），这类节点占抓取量约 25%。
5. `validate_proxy.sh` 去掉空行、无效行，再次按节点名去重（重名节点会导致 clash 解析失败）。
6. `test_proxy.sh` 用 mihomo 做**真实请求验证**：每个节点单独发起一次
   `generate_204` 请求，返回 204/200 才算可用。只 ping 通、不能转发的节点会被剔除；
   某一组全灭时输出空列表，不阻塞其他组。
7. 合并所有节点到 `combine.txt`（同时输出 `combine.base64`）。
   合并前先用 `clash-speedtest` 做一次真实下载测速：节点切成 N 个分片并行测试，
   按下载速度从快到慢排序，低于 `SPEEDTEST_MIN_SPEED` 的节点直接不发布；
   节点名后面会带上测出来的速度，例如 `🇩🇪 德国 | DEU | 12MB/s`。
8. `gen_other_proxy.sh` 生成 clash / surfboard 配置：配置了后端则优先后端，否则本地生成；
   命中 `cn_allowlist.txt` 的节点会单独成组「🇨🇳 国内可用」，排在「♻️ 自动选择」之后。
9. 若本轮抓取结果为 0 个节点，脚本以非 0 退出，工作流不会提交空数据。

### 为什么需要「国内白名单」

CI 跑在海外（us-east-1），只能验证"海外是否可用"，无法判断国内是否通。免费节点里相当一部分
是"海外能连、国内被墙/被限速"。所以：

- CI 侧做真实请求验证，剔除假活节点；
- 在国内机器上不定期执行 `bash data/cn_probe.sh`，把国内真实可用的节点指纹写入
  `data/cn_allowlist.txt`（只存 sha1 指纹，不含明文密码）；
- 生成配置时按指纹匹配，把国内验证过的节点单独成组，方便直接用。

实测数据（2026-12，391 个发布节点）：TCP 端口可连 391/391，但真实请求只有 45 个通过（12%），
其中 33 个来自同一个可用账号——"节点很多"往往只是同一账号的多 IP。

## GitHub Actions

工作流：`.github/workflows/autoupdate.yml`

- 触发：每 2 小时定时、push 到 `main`、手动 `workflow_dispatch`、`repository_dispatch`（`Manual-Update`）。
- 并发：同一分支只保留一个运行，新运行取消旧运行。
- 提交：每次把工作区打包成单次快照（orphan 分支）强制推送到 `main`，并保留最近 2 条运行记录。
- 可选 Secrets：`SCKEY`、`PUSH_PUSH`、`GITHUBTOKEN`、`TG_TOKEN`、`CHAT_ID`、`NETLIFY_API`、`RENDER_API_API`，未配置不影响主流程。

## 说明

- 节点来自公开免费订阅，稳定性无法保证，仅供学习与测试使用。
- 部分订阅源会返回带流量限制或需要鉴权的节点，脚本会自动过滤或单独归入 `api_proxy.txt`。
