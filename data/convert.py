#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""本地节点转换：不依赖任何在线 subconverter 后端。

子命令：
  nodes    把混合内容（v2ray 链接 / base64 订阅 / clash yaml）统一转成 clash proxies 列表
  config   用节点列表生成 clash 或 surfboard 配置

用法：
  python3 convert.py nodes -o all_proxy.txt a.raw b.yaml c.txt
  python3 convert.py config --target clash --out github-clash.yaml all_proxy.txt
"""

import argparse
import base64
import hashlib
import os
import binascii
import json
import re
import sys
import urllib.parse

try:
    import yaml
except ImportError:  # pragma: no cover
    sys.stderr.write("ERROR: 需要 PyYAML\n")
    sys.exit(1)

LINK_SCHEMES = ("vmess://", "vless://", "trojan://", "ss://", "ssr://", "hysteria2://", "hy2://")

# 实测 0 可用的弱口令 / 默认口令（2026-12 线上 391 个节点按凭证分组统计）
WEAK_SECRETS = {
    "123456", "1234567", "12345678", "1234", "12345", "123", "111111", "000000",
    "password", "passwd", "shadowsocks", "ss", "admin", "root", "abc123",
    "qwerty", "test", "guest", "vpn", "proxy",
}

# 服务端早已不支持的老旧 ss 加密方式（实测 0 可用）
LEGACY_CIPHERS = {
    "rc4-md5", "rc4", "table", "des-cfb", "bf-cfb", "aes-128-cfb",
    "aes-192-cfb", "aes-256-cfb", "camellia-128-cfb", "camellia-192-cfb",
    "camellia-256-cfb", "salsa20", "chacha20",
}


# ---------------------------------------------------------------- base64 工具
def b64decode_any(text):
    """兼容标准/URL-safe、带或不带 padding 的 base64 解码。"""
    s = re.sub(r"\s+", "", text)
    s = s.replace("-", "+").replace("_", "/")
    s += "=" * (-len(s) % 4)
    try:
        return base64.b64decode(s)
    except (binascii.Error, ValueError):
        return None


def b64decode_text(text):
    raw = b64decode_any(text)
    if raw is None:
        return None
    try:
        return raw.decode("utf-8", "ignore")
    except Exception:
        return None


def looks_like_base64_sub(text):
    body = re.sub(r"\s+", "", text)
    if not body or len(body) < 16:
        return False
    if "://" in body or "proxies:" in text:
        return False
    return re.fullmatch(r"[A-Za-z0-9+/=_-]+", body) is not None


# ---------------------------------------------------------------- 链接解析
def parse_int(value, default=0):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return default


def parse_bool(value):
    return str(value).lower() in ("1", "true", "yes", "on")


def split_host_port(netloc):
    netloc = netloc.strip()
    if netloc.startswith("["):  # IPv6
        host, _, rest = netloc[1:].partition("]")
        port = rest.lstrip(":")
        return host, parse_int(port, 443)
    if ":" in netloc:
        host, _, port = netloc.rpartition(":")
        return host, parse_int(port, 443)
    return netloc, 443


def split_uri(uri):
    """拆出 (参数串, 名称)。"""
    if "#" in uri:
        uri, _, frag = uri.partition("#")
        name = urllib.parse.unquote(frag).strip()
    else:
        name = ""
    return uri, name


def query_dict(uri):
    if "?" not in uri:
        return uri, {}
    base, _, query = uri.partition("?")
    return base, {k: v[0] for k, v in urllib.parse.parse_qs(query, keep_blank_values=True).items()}


def node_name(name, host, port):
    name = (name or "").strip()
    name = re.sub(r"\s+", " ", name)
    if not name:
        name = "%s:%s" % (host, port)
    return name


def parse_vmess(uri):
    body, name = split_uri(uri[len("vmess://"):])
    decoded = b64decode_text(body)
    if not decoded:
        return None
    try:
        conf = json.loads(decoded.strip())
    except ValueError:
        return None
    host = str(conf.get("add", "")).strip()
    port = parse_int(conf.get("port"))
    if not host or not port:
        return None
    net = str(conf.get("net", "tcp") or "tcp").lower()
    tls = str(conf.get("tls", "") or "").lower() in ("tls", "reality", "1", "true")
    node = {
        "name": node_name(conf.get("ps") or name, host, port),
        "type": "vmess",
        "server": host,
        "port": port,
        "uuid": str(conf.get("id", "")).strip(),
        "alterId": parse_int(conf.get("aid", 0)),
        "cipher": str(conf.get("scy") or "auto"),
        "udp": True,
    }
    host_header = str(conf.get("host", "") or "").strip()
    path = str(conf.get("path", "") or "/")
    if net == "ws":
        node["network"] = "ws"
        opts = {"path": path or "/"}
        if host_header:
            opts["headers"] = {"Host": host_header}
        node["ws-opts"] = opts
    elif net == "grpc":
        node["network"] = "grpc"
        node["grpc-opts"] = {"grpc-service-name": str(conf.get("path", "") or "")}
    elif net and net != "tcp":
        node["network"] = net
    if tls:
        node["tls"] = True
        sni = str(conf.get("sni", "") or "").strip() or host_header
        if sni:
            node["servername"] = sni
        node["skip-cert-verify"] = True
    return node


def parse_trojan(uri):
    body, name = split_uri(uri[len("trojan://"):])
    body, query = query_dict(body)
    if "@" not in body:
        return None
    passwd, _, netloc = body.rpartition("@")
    host, port = split_host_port(netloc)
    if not host or not port:
        return None
    node = {
        "name": node_name(name, host, port),
        "type": "trojan",
        "server": host,
        "port": port,
        "password": urllib.parse.unquote(passwd),
        "udp": True,
        "skip-cert-verify": parse_bool(query.get("allowInsecure", "1")),
    }
    sni = query.get("sni") or query.get("peer")
    if sni:
        node["sni"] = sni
    net = (query.get("type") or "tcp").lower()
    if net == "ws":
        node["network"] = "ws"
        opts = {"path": query.get("path") or "/"}
        if query.get("host"):
            opts["headers"] = {"Host": query["host"]}
        node["ws-opts"] = opts
    elif net == "grpc":
        node["network"] = "grpc"
        node["grpc-opts"] = {"grpc-service-name": query.get("serviceName") or ""}
    return node


def parse_vless(uri):
    body, name = split_uri(uri[len("vless://"):])
    body, query = query_dict(body)
    if "@" not in body:
        return None
    uuid, _, netloc = body.rpartition("@")
    host, port = split_host_port(netloc)
    if not host or not port:
        return None
    security = (query.get("security") or "none").lower()
    node = {
        "name": node_name(name, host, port),
        "type": "vless",
        "server": host,
        "port": port,
        "uuid": urllib.parse.unquote(uuid),
        "udp": True,
        "skip-cert-verify": True,
    }
    if query.get("flow"):
        node["flow"] = query["flow"]
    if security in ("tls", "reality", "xtls"):
        node["tls"] = True
        sni = query.get("sni") or query.get("peer") or query.get("host")
        if sni:
            node["servername"] = sni
    if security == "reality":
        reality = {"public-key": query.get("pbk", ""), "short-id": query.get("sid", "")}
        node["reality-opts"] = {k: v for k, v in reality.items() if v}
    net = (query.get("type") or "tcp").lower()
    if net == "ws":
        node["network"] = "ws"
        opts = {"path": query.get("path") or "/"}
        if query.get("host"):
            opts["headers"] = {"Host": query["host"]}
        node["ws-opts"] = opts
    elif net == "grpc":
        node["network"] = "grpc"
        node["grpc-opts"] = {"grpc-service-name": query.get("serviceName") or ""}
    return node


def parse_ss(uri):
    body, name = split_uri(uri[len("ss://"):])
    body, query = query_dict(body)
    # 带 plugin（obfs / v2ray-plugin）的节点需要额外参数，直接跳过，避免生成不可用配置
    if query.get("plugin"):
        return None
    if "@" in body:
        userinfo, _, netloc = body.rpartition("@")
        decoded = b64decode_text(userinfo)
        userinfo = decoded if decoded and ":" in decoded else urllib.parse.unquote(userinfo)
        if ":" not in userinfo:
            return None
        method, _, password = userinfo.partition(":")
    else:
        decoded = b64decode_text(body)
        if not decoded or "@" not in decoded:
            return None
        userinfo, _, netloc = decoded.rpartition("@")
        if ":" not in userinfo:
            return None
        method, _, password = userinfo.partition(":")
    host, port = split_host_port(netloc)
    if not host or not port or not method:
        return None
    return {
        "name": node_name(name, host, port),
        "type": "ss",
        "server": host,
        "port": port,
        "cipher": method,
        "password": password,
        "udp": True,
    }


def parse_ssr(uri):
    decoded = b64decode_text(uri[len("ssr://"):])
    if not decoded or ":" not in decoded:
        return None
    main, _, query = decoded.partition("/?")
    parts = main.split(":")
    if len(parts) < 6:
        return None
    host, port, protocol, method, obfs, passwd_b64 = parts[:6]
    passwd = b64decode_text(passwd_b64) or passwd_b64
    params = {}
    if query:
        for item in query.split("&"):
            key, _, value = item.partition("=")
            params[key] = value
    name = b64decode_text(params.get("remarks", "")) or ""
    return {
        "name": node_name(name, host, parse_int(port)),
        "type": "ssr",
        "server": host,
        "port": parse_int(port),
        "cipher": method,
        "password": passwd,
        "protocol": protocol,
        "obfs": obfs,
        "udp": True,
        "skip-cert-verify": True,
    }


def parse_hysteria2(uri):
    scheme_len = len("hysteria2://") if uri.startswith("hysteria2://") else len("hy2://")
    body, name = split_uri(uri[scheme_len:])
    body, query = query_dict(body)
    if "@" not in body:
        return None
    passwd, _, netloc = body.rpartition("@")
    host, port = split_host_port(netloc)
    if not host or not port:
        return None
    node = {
        "name": node_name(name, host, port),
        "type": "hysteria2",
        "server": host,
        "port": port,
        "password": urllib.parse.unquote(passwd),
        "skip-cert-verify": True,
    }
    if query.get("sni"):
        node["sni"] = query["sni"]
    return node


PARSERS = {
    "vmess://": parse_vmess,
    "vless://": parse_vless,
    "trojan://": parse_trojan,
    "ss://": parse_ss,
    "ssr://": parse_ssr,
    "hysteria2://": parse_hysteria2,
    "hy2://": parse_hysteria2,
}


def parse_link(line):
    line = line.strip()
    for scheme, parser in PARSERS.items():
        if line.lower().startswith(scheme):
            try:
                return parser(line)
            except Exception:
                return None
    return None


# ---------------------------------------------------------------- 内容解析
def nodes_from_text(text):
    """从一段文本里尽力提取节点。"""
    nodes = []
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    stripped = text.strip()
    if not stripped:
        return nodes

    # 1) 已经是 clash 配置
    if "proxies:" in text:
        for node in nodes_from_yaml_text(stripped):
            nodes.append(node)
        if nodes:
            return nodes

    # 2) base64 订阅
    if looks_like_base64_sub(stripped):
        decoded = b64decode_text(stripped)
        if decoded:
            for line in decoded.splitlines():
                node = parse_link(line)
                if node:
                    nodes.append(node)
            if nodes:
                return nodes

    # 3) 纯链接列表
    for line in stripped.splitlines():
        node = parse_link(line)
        if node:
            nodes.append(node)
    return nodes


def nodes_from_yaml_text(text):
    nodes = []
    docs = []
    try:
        docs.extend(doc for doc in yaml.safe_load_all(text) if isinstance(doc, dict))
    except yaml.YAMLError:
        # 个别源会输出不合法的 yaml，退化为逐行提取 flow 风格节点
        for line in text.splitlines():
            line = line.strip()
            if line.startswith("- {") or line.startswith("-{"):
                try:
                    item = yaml.safe_load(line[1:].strip())
                except yaml.YAMLError:
                    continue
                if isinstance(item, dict) and item.get("server"):
                    nodes.append(item)
        return nodes

    for doc in docs:
        proxies = doc.get("proxies")
        if isinstance(proxies, dict):  # 极少数源用 map 形式
            proxies = list(proxies.values())
        if not isinstance(proxies, list):
            continue
        for item in proxies:
            if isinstance(item, dict) and item.get("server") and item.get("type"):
                nodes.append(dict(item))
    return nodes


def is_bad_node(node):
    """明显的死节点：弱口令 / 老旧加密。这类节点实测可用率为 0。"""
    secret = str(node.get("password") or node.get("uuid") or "").strip()
    if secret and secret.lower() in WEAK_SECRETS:
        return True
    cipher = str(node.get("cipher") or "").strip().lower()
    if node.get("type") == "ss" and cipher in LEGACY_CIPHERS:
        return True
    return False


def identity(node):
    """节点指纹（sha1 前 16 位），不含明文密码，用于跨网络匹配同一节点。"""
    raw = "|".join([
        str(node.get("type", "")),
        str(node.get("server", "")).lower(),
        str(node.get("port", "")),
        str(node.get("uuid") or node.get("password") or ""),
    ])
    return hashlib.sha1(raw.encode("utf-8")).hexdigest()[:16]


def load_allowlist(path):
    ids = set()
    if not path or not os.path.exists(path):
        return ids
    with open(path, "r", encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if line and not line.startswith("#"):
                ids.add(line)
    return ids


def node_identity(node):
    credential = node.get("uuid") or node.get("password") or ""
    return (
        str(node.get("type", "")),
        str(node.get("server", "")).lower(),
        str(node.get("port", "")),
        str(credential),
        str(node.get("cipher", "")),
    )


def dedupe(nodes):
    """先按连接要素去重，再保证 name 唯一（clash 不允许重名）。"""
    seen_identity = set()
    seen_name = set()
    result = []
    for node in nodes:
        ident = node_identity(node)
        if ident in seen_identity:
            continue
        seen_identity.add(ident)

        name = str(node.get("name") or "").strip() or "%s:%s" % (node.get("server"), node.get("port"))
        base = name
        index = 2
        while name in seen_name:
            name = "%s-%d" % (base, index)
            index += 1
        seen_name.add(name)
        node["name"] = name
        result.append(node)
    return result


# ---------------------------------------------------------------- 输出
CN_GROUP = "🇨🇳 国内可用"

PROXY_KEY_ORDER = [
    "name", "type", "server", "port", "uuid", "password", "cipher", "alterId",
    "udp", "tls", "sni", "servername", "skip-cert-verify", "flow", "network",
    "ws-opts", "grpc-opts", "reality-opts", "plugin", "plugin-opts",
    "protocol", "obfs", "obfs-param", "protocol-param", "alpn", "tfo",
    "client-fingerprint", "fingerprint", "h2-opts", "http-opts", "ip-version",
]


def order_node(node):
    """只保留 clash 认识的字段，丢掉源里的 country / group 等杂项。"""
    ordered = {}
    for key in PROXY_KEY_ORDER:
        if key in node and node[key] not in (None, ""):
            ordered[key] = node[key]
    return ordered


def dump_flow(obj):
    return yaml.dump(
        obj,
        allow_unicode=True,
        default_flow_style=True,
        sort_keys=False,
        width=100000,
    ).strip()


def dump_node(node):
    return dump_flow(order_node(node))


def write_nodes(path, nodes):
    lines = ["proxies:"]
    for node in nodes:
        lines.append("  - " + dump_node(node))
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")


def load_nodes(paths, drop_bad=False):
    nodes = []
    for path in paths:
        try:
            with open(path, "r", encoding="utf-8", errors="ignore") as handle:
                nodes.extend(nodes_from_text(handle.read()))
        except OSError as exc:
            sys.stderr.write("WARN: 读取失败 %s (%s)\n" % (path, exc))
    if drop_bad:
        total = len(nodes)
        nodes = [node for node in nodes if not is_bad_node(node)]
        if len(nodes) != total:
            print("过滤弱口令/老旧加密节点：%d -> %d" % (total, len(nodes)))
    return dedupe(nodes)


# ---------------------------------------------------------------- 配置生成
def gen_clash(nodes, out_path, rule_mode=True, allowlist_ids=None):
    names = [node["name"] for node in nodes]
    allowlist_ids = allowlist_ids or set()
    cn_names = [node["name"] for node in nodes if identity(node) in allowlist_ids]
    select_group = {
        "name": "🚀 节点选择",
        "type": "select",
        "proxies": (["♻️ 自动选择"] + ([CN_GROUP] if cn_names else []) + ["DIRECT"] + names),
    }
    auto_group = {
        "name": "♻️ 自动选择",
        "type": "url-test",
        "url": "http://www.gstatic.com/generate_204",
        "interval": 300,
        "tolerance": 50,
        "proxies": names,
    }
    groups = []
    if rule_mode:
        groups += [select_group, auto_group]
    # 国内可用排在自动选择之后
    if cn_names:
        groups.append({"name": CN_GROUP, "type": "select", "proxies": cn_names})
    rules = ["GEOIP,CN,DIRECT", "MATCH,🚀 节点选择"] if rule_mode else []

    lines = [
        "mixed-port: 7890",
        "allow-lan: false",
        "bind-address: '*'",
        "mode: rule",
        "log-level: warning",
        "external-controller: 127.0.0.1:9090",
        "",
        "proxies:",
    ]
    for node in nodes:
        lines.append("  - " + dump_node(node))

    if groups:
        lines.append("")
        lines.append("proxy-groups:")
        for group in groups:
            lines.append("  - " + dump_flow(group))

    if rules:
        lines.append("")
        lines.append("rules:")
        for rule in rules:
            lines.append('  - "%s"' % rule)

    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    return len(nodes)


def surfboard_name(name):
    cleaned = re.sub(r"[,\n\r]+", " ", str(name)).strip()
    return cleaned or "node"


def gen_surfboard(nodes, out_path, allowlist_ids=None):
    lines = ["[General]", "loglevel = notify", "", "[Proxy]", "DIRECT = direct"]
    allowlist_ids = allowlist_ids or set()
    usable = []
    cn_usable = []
    for node in nodes:
        name = surfboard_name(node.get("name"))
        ntype = node.get("type")
        server = node.get("server")
        port = node.get("port")
        if not server or not port:
            continue
        if ntype == "ss":
            body = "ss, %s, %s, encrypt-method=%s, password=%s" % (
                server, port, node.get("cipher"), node.get("password"),
            )
        elif ntype == "trojan":
            body = "trojan, %s, %s, password=%s, skip-cert-verify=true" % (
                server, port, node.get("password"),
            )
            if node.get("sni"):
                body += ", tls-host=%s" % node["sni"]
        elif ntype == "vmess":
            body = "vmess, %s, %s, username=%s, tls=%s" % (
                server, port, node.get("uuid"), "true" if node.get("tls") else "false",
            )
            ws = node.get("ws-opts") or {}
            if node.get("network") == "ws":
                body += ", ws=true, ws-path=%s" % (ws.get("path") or "/")
                host_header = (ws.get("headers") or {}).get("Host")
                if host_header:
                    body += ", ws-headers=Host:%s" % host_header
        elif ntype == "vless":
            body = "vless, %s, %s, username=%s, tls=%s" % (
                server, port, node.get("uuid"), "true" if node.get("tls") else "false",
            )
        else:
            continue
        lines.append("%s = %s" % (name, body))
        usable.append(name)
        if identity(node) in allowlist_ids:
            cn_usable.append(name)

    if not usable:
        return 0

    lines += ["", "[Proxy Group]"]
    if cn_usable:
        lines.append("CN = select, DIRECT, " + ", ".join(cn_usable))
        rest = [name for name in usable if name not in set(cn_usable)]
        lines.append("Proxy = select, CN, DIRECT" + (", " + ", ".join(rest) if rest else ""))
    else:
        lines.append("Proxy = select, DIRECT, " + ", ".join(usable))
    lines += ["", "[Rule]", "GEOIP,CN,DIRECT", "FINAL,Proxy"]

    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    return len(usable)


SPEED_RE = re.compile(r"^\s*(\d+)\.\t(.+?)\t(\w+)\t(\S+)\t(\S+)\t(\S+)\t(.+?)\s*$")
SPEED_UNITS = {"B/s": 1.0 / 1048576, "KB/s": 1.0 / 1024, "MB/s": 1.0, "GB/s": 1024.0}


def parse_speed(value):
    """把 clash-speedtest 输出的速度字符串转成 MB/s，N/A 返回 None。"""
    value = (value or "").strip()
    match = re.match(r"^([\d.]+)\s*([KMGT]?B/s)$", value)
    if not match:
        return None
    try:
        number = float(match.group(1))
    except ValueError:
        return None
    return number * SPEED_UNITS.get(match.group(2), 1.0)


def parse_latency(value):
    value = (value or "").strip()
    match = re.match(r"^([\d.]+)\s*(ms|s)$", value)
    if not match:
        return None
    number = float(match.group(1))
    return number if match.group(2) == "ms" else number * 1000.0


def load_speed_log(path):
    """解析 clash-speedtest 的结果表：name -> (latency_ms, speed_mbps)。"""
    result = {}
    with open(path, "r", encoding="utf-8", errors="ignore") as handle:
        for line in handle:
            match = SPEED_RE.match(line.rstrip("\n"))
            if not match:
                continue
            name = strip_speed_name(match.group(2))
            latency = parse_latency(match.group(4))
            speed = parse_speed(match.group(7))
            result[name] = (latency, speed)
    return result


SPEED_SUFFIX_RE = re.compile(r"\s*\|\s*[\d.]+\s*[KM]B/s$")


def strip_speed_name(name):
    return SPEED_SUFFIX_RE.sub("", str(name or "")).strip()


def format_speed(speed):
    """速度转成节点名后缀，例如 15.6MB/s / 0.34MB/s。"""
    if speed is None:
        return ""
    if speed >= 10:
        return "%dMB/s" % round(speed)
    if speed >= 1:
        return "%.1fMB/s" % speed
    return "%.2fMB/s" % speed


def with_speed_name(node, speed):
    """在节点名后面追加测速结果；重复运行不会叠加。"""
    name = strip_speed_name(node.get("name"))
    suffix = format_speed(speed)
    renamed = dict(node)
    renamed["name"] = ("%s | %s" % (name, suffix)) if suffix else name
    return renamed


def rank_nodes(nodes, stats, min_speed=0.3, max_latency=1500.0):
    """按下载速度从快到慢排序，并过滤掉不达标节点。"""
    kept = []
    for node in nodes:
        latency, speed = stats.get(strip_speed_name(node.get("name")), (None, None))
        if speed is None:
            continue
        if min_speed and speed < min_speed:
            continue
        if max_latency and latency is not None and latency > max_latency:
            continue
        kept.append((speed, latency if latency is not None else 99999.0, node))
    kept.sort(key=lambda item: (-item[0], item[1]))
    return [item[2] for item in kept], kept


def main(argv=None):
    parser = argparse.ArgumentParser(description="本地节点转换")
    sub = parser.add_subparsers(dest="command", required=True)

    p_nodes = sub.add_parser("nodes", help="生成 clash proxies 列表")
    p_nodes.add_argument("-o", "--out", required=True)
    p_nodes.add_argument("--drop-bad", action="store_true", help="丢掉弱口令与老旧加密节点")
    p_nodes.add_argument("inputs", nargs="+")

    p_rank = sub.add_parser("rank", help="按 clash-speedtest 结果排序并过滤节点")
    p_rank.add_argument("--log", required=True, action="append", help="clash-speedtest 输出日志，可重复")
    p_rank.add_argument("--out", required=True, help="排序后的节点文件")
    p_rank.add_argument("--min-speed", type=float, default=0.3, help="下载速度下限（MB/s）")
    p_rank.add_argument("--max-latency", type=float, default=1500.0, help="延迟上限（ms）")
    p_rank.add_argument("--no-speed-name", action="store_true", help="不在节点名后追加测速结果")
    p_rank.add_argument("inputs", nargs="+")

    p_conf = sub.add_parser("config", help="生成配置文件")
    p_conf.add_argument("--target", choices=["clash", "surfboard"], default="clash")
    p_conf.add_argument("--out", required=True)
    p_conf.add_argument("--no-rules", action="store_true", help="仅输出节点，不生成分组/规则")
    p_conf.add_argument("--drop-bad", action="store_true", help="丢掉弱口令与老旧加密节点")
    p_conf.add_argument("--allowlist", help="国内白名单文件（命中节点会单独成组）")
    p_conf.add_argument("inputs", nargs="+")

    args = parser.parse_args(argv)

    if args.command == "rank":
        nodes = load_nodes(args.inputs)
        stats = {}
        for log_path in args.log:
            stats.update(load_speed_log(log_path))
        ranked, kept = rank_nodes(
            nodes, stats,
            min_speed=args.min_speed, max_latency=args.max_latency,
        )
        print("测速结果：%d 个节点有数据，%d 个达标" % (len(stats), len(ranked)))
        if kept:
            print("最快：%s %.2f MB/s，最慢：%s %.2f MB/s" % (
                kept[0][2].get("name"), kept[0][0],
                kept[-1][2].get("name"), kept[-1][0],
            ))
        if not args.no_speed_name:
            speed_by_name = {strip_speed_name(item[2].get("name")): item[0] for item in kept}
            ranked = [with_speed_name(node, speed_by_name.get(strip_speed_name(node.get("name")))) for node in ranked]
        write_nodes(args.out, ranked)
        return 0 if ranked else 1

    nodes = load_nodes(args.inputs, drop_bad=getattr(args, "drop_bad", False))
    if not nodes:
        sys.stderr.write("ERROR: 没有解析出任何节点\n")
        return 1

    if args.command == "nodes":
        write_nodes(args.out, nodes)
        print("解析节点数：%d -> %s" % (len(nodes), args.out))
        return 0

    if args.target == "clash":
        allow_ids = load_allowlist(getattr(args, "allowlist", None))
        if allow_ids:
            hit = sum(1 for node in nodes if identity(node) in allow_ids)
            print("国内白名单命中：%d / %d" % (hit, len(nodes)))
        count = gen_clash(nodes, args.out, rule_mode=not args.no_rules, allowlist_ids=allow_ids)
    else:
        allow_ids = load_allowlist(getattr(args, "allowlist", None))
        if allow_ids:
            hit = sum(1 for node in nodes if identity(node) in allow_ids)
            print("国内白名单命中：%d / %d" % (hit, len(nodes)))
        count = gen_surfboard(nodes, args.out, allowlist_ids=allow_ids)
    if count <= 0:
        sys.stderr.write("ERROR: 生成的配置为空\n")
        return 1
    print("生成配置：%s（%d 个节点）" % (args.out, count))
    return 0


if __name__ == "__main__":
    sys.exit(main())
