#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""真实代理验证：用 mihomo 逐个节点发起 HTTP 请求，只有真正转发成功的节点才算可用。

与 LiteSpeedTest 的 ping 判定不同，这里要求节点完整走通一次 HTTP 请求
（默认请求 generate_204，期望 204），可以过滤掉"能 ping 通但不能转发"的假活节点。

用法：
  verify.py --config all_proxy.txt --out verified.txt
  verify.py --config links.txt --out links.txt --keep-links
  verify.py --config all.txt --out out.txt --allowlist data/cn_allowlist.txt
  verify.py --config all.txt --out out.txt --write-allowlist data/cn_allowlist.txt

白名单（allowlist）：在**国内网络**上跑一次本脚本，把可用节点的指纹写入白名单；
CI 在海外跑时按白名单取交集，从而得到"国内也通"的节点。
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import yaml  # noqa: E402
from convert import dedupe, identity, write_nodes, nodes_from_text  # noqa: E402

DEFAULT_TARGET = "http://www.gstatic.com/generate_204"




def load_raw(path):
    """返回 [(node, raw_line or None)]"""
    with open(path, "r", encoding="utf-8", errors="ignore") as handle:
        text = handle.read()
    items = []
    for line in text.replace("\r\n", "\n").splitlines():
        stripped = line.strip()
        if stripped[:1].isalpha() and "://" in stripped:
            parsed = nodes_from_text(stripped)
            if parsed:
                items.append((parsed[0], stripped))
    if items:
        return items
    # 非纯链接文件（base64 / clash yaml）
    for node in nodes_from_text(text):
        items.append((node, None))
    return items


def build_config(nodes, groups):
    names = [node["name"] for node in nodes]
    ports = []
    cfg = {
        "allow-lan": False,
        "mode": "rule",
        "log-level": "silent",
        "ipv6": False,
        "external-controller": "127.0.0.1:%d" % CONTROL_PORT,
        "proxies": nodes,
        "proxy-groups": [
            {"name": "V%d" % i, "type": "select", "proxies": names}
            for i in range(1, groups + 1)
        ],
        "listeners": [],
        "rules": ["MATCH,V1"],
    }
    for i in range(1, groups + 1):
        port = 18000 + i
        ports.append(port)
        cfg["listeners"].append({"type": "http", "name": "in%d" % i, "port": port, "proxy": "V%d" % i})
    return cfg, ports


CONTROL_PORT = 19090


def wait_api(timeout=20):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d/version" % CONTROL_PORT, timeout=1) as resp:
                resp.read()
            return True
        except Exception:
            time.sleep(0.3)
    return False


def select(group, name):
    data = json.dumps({"name": name}).encode()
    url = "http://127.0.0.1:%d/proxies/%s" % (CONTROL_PORT, urllib.parse.quote(group))
    req = urllib.request.Request(url, data=data, method="PUT",
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        resp.read()


def request_via(port, target, timeout):
    cmd = ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
           "--proxy", "http://127.0.0.1:%d" % port, "-m", str(timeout), target]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout + 5)
        return out.stdout.strip() or "000"
    except subprocess.TimeoutExpired:
        return "000"


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True, help="待验证的节点文件")
    parser.add_argument("--out", required=True, help="输出文件")
    parser.add_argument("--mihomo", default=os.environ.get("MIHOMO_BIN", os.path.join(HERE, "mihomo", "mihomo")))
    parser.add_argument("--target", default=DEFAULT_TARGET)
    parser.add_argument("--timeout", type=int, default=8)
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--keep-links", action="store_true", help="输出原始 v2ray 链接行而不是 clash yaml")
    parser.add_argument("--allowlist", help="只保留白名单内的节点（国内已验证）")
    parser.add_argument("--write-allowlist", help="把本次通过的节点指纹追加到白名单文件")
    parser.add_argument("--allow-empty", action="store_true",
                        help="没有节点通过时输出空文件并正常退出（用于单组全灭不阻塞整体流程）")
    parser.add_argument("--allowlist-min", type=int, default=8,
                        help="白名单交集少于该数量时退回全部通过节点")
    args = parser.parse_args(argv)

    items = load_raw(args.config)
    if not items:
        sys.stderr.write("ERROR: 没有可验证的节点\n")
        return 1

    # 做题名唯一化（mihomo 要求）
    nodes = dedupe([dict(node) for node, _ in items])
    # 用指纹对应原始链接，去重改名后仍能找回原行
    raw_by_id = {}
    for node, raw in items:
        if raw:
            raw_by_id.setdefault(identity(node), raw)

    groups = max(1, min(args.workers, len(nodes)))
    cfg, ports = build_config(nodes, groups)

    workdir = tempfile.mkdtemp(prefix="verify-")
    cfg_path = os.path.join(workdir, "config.yaml")
    with open(cfg_path, "w", encoding="utf-8") as handle:
        yaml.dump(cfg, handle, allow_unicode=True, sort_keys=False)

    proc = subprocess.Popen([args.mihomo, "-d", workdir, "-f", cfg_path],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        if not wait_api():
            sys.stderr.write("ERROR: mihomo 启动失败\n")
            return 1

        def task(pair):
            index, node = pair
            slot = index % groups
            group = "V%d" % (slot + 1)
            port = ports[slot]
            try:
                select(group, node["name"])
            except Exception:
                return node, "api-error"
            time.sleep(0.05)
            return node, request_via(port, args.target, args.timeout)

        results = []
        with ThreadPoolExecutor(max_workers=groups) as pool:
            for node, code in pool.map(task, enumerate(nodes), chunksize=1):
                results.append((node, code))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()

    passed = [node for node, code in results if code in ("204", "200")]
    print("真实请求验证：%d 个节点 -> %d 个可用" % (len(results), len(passed)))

    allow_ids = None
    if args.allowlist and os.path.exists(args.allowlist):
        allow_ids = set()
        with open(args.allowlist, "r", encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if line and not line.startswith("#"):
                    allow_ids.add(line)
        matched = [node for node in passed if identity(node) in allow_ids]
        print("国内白名单交集：%d 个" % len(matched))
        if len(matched) >= args.allowlist_min:
            passed = matched
        elif passed:
            print("WARN: 白名单交集不足 %d 个，退回全部通过节点（白名单可能已过期）" % args.allowlist_min)
    elif args.allowlist:
        print("WARN: 白名单文件不存在：%s" % args.allowlist)

    if args.write_allowlist:
        ids = set()
        if os.path.exists(args.write_allowlist):
            with open(args.write_allowlist, "r", encoding="utf-8") as handle:
                ids = {line.strip() for line in handle if line.strip() and not line.startswith("#")}
        new_ids = {identity(node) for node in passed}
        merged = sorted(ids | new_ids)
        with open(args.write_allowlist, "w", encoding="utf-8") as handle:
            handle.write("# 国内网络验证通过的节点指纹（sha1 前 16 位），由 verify.py --write-allowlist 生成\n")
            for item in merged:
                handle.write(item + "\n")
        print("白名单已更新：%s（新增 %d，合计 %d）" % (args.write_allowlist, len(new_ids - ids), len(merged)))

    if not passed:
        if args.allow_empty:
            with open(args.out, "w", encoding="utf-8") as handle:
                handle.write("")
            print("WARN: 没有节点通过验证，输出空列表")
            return 0
        sys.stderr.write("ERROR: 没有节点通过验证\n")
        return 1

    if args.keep_links:
        lines = []
        for node in passed:
            raw = raw_by_id.get(identity(node))
            if raw:
                lines.append(raw)
        if not lines:
            write_nodes(args.out, passed)
        else:
            with open(args.out, "w", encoding="utf-8") as handle:
                handle.write("\n".join(lines) + "\n")
    else:
        write_nodes(args.out, passed)

    print("已写出：%s（%d 个节点）" % (args.out, len(passed)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
