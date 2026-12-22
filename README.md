# HomeProxy vs OpenClash 深度实战：架构对比、单臂旁路由配置与双引擎热切换指南

> 面向 OpenWrt / ImmortalWrt 旁路由玩家，深入对比 **HomeProxy（sing-box 内核）** 与 **OpenClash（Mihomo 内核）** 的底层流量路径、DNS 机制、内存/CPU 实测表现，并提供 **双引擎共存（主力运行 + 备用 0 占用休眠）与一键切换脚本**。

[![sing-box](https://img.shields.io/badge/HomeProxy-sing--box%201.14%2B-blue)](https://github.com/immortalwrt/homeproxy)
[![Mihomo](https://img.shields.io/badge/OpenClash-Mihomo-purple)](https://github.com/vernesong/OpenClash)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

---

## 目录

1. [核心架构差异：Real-IP + nftables vs Fake-IP + 用户态分流](#1-核心架构差异real-ip--nftables-vs-fake-ip--用户态分流)
2. [什么场景选 HomeProxy，什么场景留 OpenClash？](#2-什么场景选-homeproxy什么场景留-openclash)
3. [单臂旁路由统一底层前提（防回环、防泄露）](#3-单臂旁路由统一底层前提防回环防泄露)
4. [HomeProxy 生产级 UCI 配置模板（客户端 + 远程 SOCKS5 回连服务端）](#4-homeproxy-生产级-uci-配置模板客户端--远程-socks5-回连服务端)
5. [OpenClash 休眠态双引擎共存与一键切换](#5-openclash-休眠态双引擎共存与一键切换)
6. [常见故障排错速查](#6-常见故障排错速查)

---

## 1. 核心架构差异：Real-IP + nftables vs Fake-IP + 用户态分流

```mermaid
flowchart TB
    subgraph HP["HomeProxy (sing-box · Real-IP 模式)"]
      direction LR
      C1["终端请求"] --> D1["dnsmasq -> sing-box :5333<br/>返回真实 IP (无 Fake-IP)"]
      C1 --> F1["内核 fw4 nftables"]
      F1 -- "匹配大陆 IP 集合" --> DIRECT1["内核直接转发至主路由<br/>(0 用户态拷贝)"]
      F1 -- "非大陆 IP" --> SB1["sing-box-c<br/>TCP :5331 / UDP :5332"]
      SB1 --> OUT1["海外代理节点"]
    end

    subgraph OC["OpenClash (Mihomo · Fake-IP 模式)"]
      direction LR
      C2["终端请求"] --> D2["dnsmasq -> Mihomo :7874<br/>返回 Fake-IP 198.18.x.x"]
      C2 --> F2["nftables 重定向"]
      F2 --> MH["Mihomo 用户态核心 :7892<br/>按策略组/域名规则分流"]
      MH -- "DIRECT" --> DIRECT2["主路由直连"]
      MH -- "策略组" --> OUT2["多地区分流节点<br/>(AI / 流媒体 / 游戏)"]
    end
```

### 关键维度对比（基于 2GB RAM ARM 旁路由真机实测）

| 维度 | HomeProxy (`sing-box`) | OpenClash (`Mihomo`) |
| :--- | :--- | :--- |
| **空闲内存占用** | **~57 MB**（`ujail` 沙盒隔离） | ~130 MB |
| **高负载峰值内存** | **~83 MB** | ~130+ MB |
| **打开句柄 (FDs)** | **~88** | ~244 |
| **国内直连路径** | 内核 `nftables` 直接绕行，不进用户态 | 需经用户态内核匹配规则后再直连 |
| **DNS 兼容性** | **Real-IP**，对电视/NAS/游戏机/抓包极友好 | Fake-IP 需客户端配合刷新缓存 |
| **多地区策略组分流** | 偏极简（适合 1–3 个自建主力节点直出） | **极强**（支持复杂机场订阅、自动测速、按 App/流媒体精细分流） |

---

## 2. 什么场景选 HomeProxy，什么场景留 OpenClash？

- **日常主力推荐 `HomeProxy`**：如果你主要使用 **1–3 台自建干净节点**（如 Reality / AnyTLS / CF-WS），追求极致低延迟、低内存、国内流量完全走内核直通、极简稳定。
- **按需切回 `OpenClash`**：当你需要接入 **大型机场订阅**、做 **Netflix / Disney+ / AI / 游戏多地区自动策略组分流** 或细粒度规则面板时。
- **最佳实践**：**两个都装在旁路由上，平时只开 HomeProxy，将 OpenClash 设为彻底禁用（0 MB RAM、0% CPU、0 定时任务）**，需要时一条命令 10 秒热切换。

---

## 3. 单臂旁路由统一底层前提（防回环、防泄露）

无论使用 HomeProxy 还是 OpenClash，单臂旁路由（主路由如爱快/原厂路由 + 旁路由同网段）均需满足：

1. **主路由侧**：DHCP 静态分配给需要代理的设备下发 `网关 = 旁路由 IP`、`DNS = 旁路由 IP`；普通 IoT/家电继续走主路由，彻底隔离风险。
2. **旁路由侧**：
   - 关闭旁路由 LAN 口 DHCP / RA / DHCPv6；
   - 防火墙开启 LAN `masquerade`（IP 动态伪装），避免异步路由丢包；
   - **关闭软件/硬件 Flow Offloading**（流量卸载会绕过透明代理钩子导致流量断流或无法代理）；
   - 关闭 IPv6（防止未接管 IPv6 流量造成 DNS/IP 泄露）。

---

## 4. HomeProxy 生产级 UCI 配置模板（客户端 + 远程 SOCKS5 回连服务端）

参见脱敏模板 [`configs/homeproxy-example.uci`](configs/homeproxy-example.uci)，包含两部分：
1. **客户端模式（`bypass_mainland_china`）**：透明代理局域网海外流量（TCP Redirect `:5331` / UDP TProxy `:5332` / DNS `:5333` / Mixed `:5330`），导入标准 `vless-reality`、`anytls`、`vless-ws-tls (CF)` 节点；
2. **服务端模式（远程内网回连）**：启用独立的 `sing-box-s` 实例监听带认证的 SOCKS5（例如 `0.0.0.0:7891`），配合主路由端口映射（如公网 `TCP 60001 -> 旁路由:7891`），即可在异地安全回连家中内网设备（无需暴露内网大量端口）。

> **安全提示**：公网映射回连端口务必仅放行 **TCP**、使用高强度随机用户名密码，并尽量配合 DDNS + 防火墙限流。

---

## 5. OpenClash 休眠态双引擎共存与一键切换

使用 [`scripts/switch-engine.sh`](scripts/switch-engine.sh) 可以在同一台 OpenWrt/ImmortalWrt 旁路由上安全互斥切换，绝不会出现两套 `nftables` / `dnsmasq` 规则互相打架：

```sh
# 切换为 HomeProxy 主力（彻底停用并禁用 OpenClash）
sh scripts/switch-engine.sh homeproxy

# 切换为 OpenClash 主力（彻底停用并禁用 HomeProxy）
sh scripts/switch-engine.sh openclash

# 查看当前运行引擎与进程内存状态
sh scripts/switch-engine.sh status
```

---

## 6. 常见故障排错速查

1. **海外域名被污染（解析出无效 IP）**：
   - 检查 `uci get dhcp.@dnsmasq[0].confdir` 是否为 `/tmp/dnsmasq.d`；
   - 确认 `/tmp/dnsmasq.d/dnsmasq-homeproxy.conf` 已生成且包含 `no-resolv` 与 `server=127.0.0.1#5333`。
2. **`fw4 check` 报 `elements = { all }`**：
   - 执行 `uci delete homeproxy.config.routing_port && uci commit homeproxy`。
3. **验证分流是否生效**：
   ```sh
   # 1. 国内直连验证（应返回本机运营商公网 IP）
   curl -s --max-time 5 https://myip.ipip.net

   # 2. 海外代理验证（应返回 HTTP 204）
   curl -s -o /dev/null -w "Google HTTP=%{http_code} dns=%{time_namelookup}s total=%{time_total}s\n" https://www.google.com/generate_204
   ```

---

## License

[MIT License](LICENSE) — 仅用于合法网络运维、家庭实验室与技术研究。
