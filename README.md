# HomeProxy vs OpenClash 深度实战：架构对比、单臂旁路由配置与双引擎热切换指南

> 面向 OpenWrt / ImmortalWrt 旁路由玩家，深入对比 **HomeProxy（sing-box 内核）** 与 **OpenClash（Mihomo 内核）** 的底层流量路径、DNS 机制、内存/CPU 实测表现，并提供 **双引擎共存（主力运行 + 备用 0 占用休眠）与一键切换脚本**。

[![sing-box](https://img.shields.io/badge/HomeProxy-sing--box%201.14%2B-blue)](https://github.com/immortalwrt/homeproxy)
[![Mihomo](https://img.shields.io/badge/OpenClash-Mihomo-purple)](https://github.com/vernesong/OpenClash)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> **2026-12-26 终极实战升级（AI Bot / SRE 必读）**：新增 **[`docs/ULTIMATE-DUAL-ENGINE-SOP.md`](docs/ULTIMATE-DUAL-ENGINE-SOP.md)**（含 15 条黄金配置清单、40+ 项全维度对抗验收基线、TCP 53 劫持优先级 `-105` 补丁、OpenClash `memconservative` 压至 **75.9 MB** 与 `bypass_gateway_compatible='0'` 实测提速 **+453%**、`sniffer` 唯一事实源防 Ruby YAML 锚点坑钩子、双引擎 cron 守卫锁与双机 1:1 克隆脚本）及脱敏模板 **[`configs/openclash-perfect-template.yaml`](configs/openclash-perfect-template.yaml)**。

---

## 目录

0. [⭐ 终极双引擎完美配置 SOP（AI Bot / 生产速查）](docs/ULTIMATE-DUAL-ENGINE-SOP.md)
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
| **空闲内存占用** | **~57 MB**（`ujail` 沙盒隔离） | **~75–78 MB**（`memconservative` + `.mrs` 精简优化后；默认 `standard` 约 130 MB） |
| **高负载峰值内存** | **~83 MB** | ~130+ MB |
| **打开句柄 (FDs)** | **~88** | ~244 |
| **国内直连路径** | 内核 `nftables` 直接绕行，不进用户态 | 需经用户态内核匹配规则后再直连 |
| **DNS 兼容性** | **Real-IP**，对电视/NAS/游戏机/抓包极友好 | Fake-IP 需客户端配合刷新缓存 |
| **多地区策略组分流** | 偏极简（适合 1–3 个自建主力节点直出） | **极强**（支持复杂机场订阅、自动测速、按 App/流媒体精细分流） |

### 晚高峰同机同节点官方 Speedtest 实测（斐讯 N1 · 500M/50M 宽带）

| 引擎与模式 | 协议 | 下载 (Mbps) | 上传 (Mbps) | 丢包 | 关键结论 |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **HomeProxy (`Redirect+TProxy`)** | **AnyTLS (美西 A)** | **`263.8`** | **`48.4`** | `0%` | ARM A53 上 AnyTLS 无 Vision 开销 + 连接池，吞吐最高 |
| **HomeProxy (`Redirect+TProxy`)** | **AnyTLS (美西 B)** | **`180.0`** | **`49.1`** | `0.4%` | 同节点比 OpenClash 快 ~30%，比 Reality 快 ~22% |
| **HomeProxy (`TUN` 模式)** | AnyTLS (美西 B) | `90.3` | `48.2` | `-` | **直接腰斩！** ARM 软路由务必避开 TUN，坚持 `Redirect+TProxy` |
| **HomeProxy (`Redirect+TProxy`)** | Reality (美西 C) | **`122.1`** | **`54.0`** | `0%` | 开启 `BBR + fq + 16MB` 内核调优后较默认 (`69.8M`) 提速 **+75%** |
| **OpenClash (`Mihomo fake-ip`)** | Reality (美西 C) | `121.5` | `48.5` | `-` | 与 HomeProxy 基本持平，内存多占 ~33 MB |
| **OpenClash (`Mihomo fake-ip`)** | AnyTLS (美西 B) | `137.9` | `47.4` | `-` | 略低于 HomeProxy 同节点 |
| **OpenClash (`Mihomo fake-ip`)** | **Hysteria2 (gecko)** | **`143.8`** | **`52.8`** | `0%` | UDP 抗晚高峰能力强，是 OpenClash 相比 HomeProxy 的独特优势 |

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
   - **单网口旁路由 500M+ 满速关键（`lan.masq='0'` vs `'1'`）**：
     - 若主路由（如爱快 iKuai）支持同网段非对称回包，**建议关闭 `lan.masq='0'` + `drop_invalid='0'` + `fullcone='0'` + `mtu_fix='0'`**，并配置全接口 `send_redirects=0` 与 `nf_conntrack_tcp_be_liberal=1`。这样国内直连回程流量直接「主路由 → 终端」绕过旁路由，彻底消除单网口双倍流量引发的 RX FIFO 溢出（实测国内测速从 `140M` 恢复到 `500M+` 满速，且 HomeProxy 与 OpenClash 均完美兼容）；
     - 仅当主路由严格丢弃非对称回包时，才开启 `lan.masq='1'`。
   - **内核网络调优**：加载 `sch_fq` 并配置 `default_qdisc=fq` + `bbr` + `16MB` socket 缓冲区 + `tcp_mtu_probing=1` + `tcp_ecn=0`（防止 iOS/Android 手机上传在 PPPoE 环境下触发 ECN/PMTU 黑洞跌至 `< 1 Mbps`）；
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

### 配套生产模板与自动化脚本（2026-12-26 终版）

- **[`docs/ULTIMATE-DUAL-ENGINE-SOP.md`](docs/ULTIMATE-DUAL-ENGINE-SOP.md)**：双引擎终极配置、12 大源码级深坑复盘与 40+ 项对抗压测基线；
- **[`configs/openclash-perfect-template.yaml`](configs/openclash-perfect-template.yaml)**：OpenClash / Mihomo 生产脱敏完整模板（`memconservative` + `nameserver-policy` + `sniffer parse-pure-ip: true` + 前缀隔离与优选剔除）；
- **[`scripts/openclash-sniffer-preserve.sh`](scripts/openclash-sniffer-preserve.sh)**：OpenClash `sniffer` 唯一事实源保真钩子（解决 `yml_change.sh` 覆写与 Ruby Psych 4+ YAML 锚点坑）；
- **[`scripts/weekly-china-ip4-guarded.sh`](scripts/weekly-china-ip4-guarded.sh)**：HomeProxy 每周 `china_ip4` 守卫版更新脚本（避免周一凌晨 `firewall reload` 冲掉运行中的 OpenClash）；
- **[`scripts/switch-engine.sh`](scripts/switch-engine.sh)**：双引擎安全互斥热切换脚本（同步开关 `homeproxy.server.enabled` 避免 `7891` 端口冲突）；
- **[`scripts/sync-dual-n1.sh`](scripts/sync-dual-n1.sh)**：双 N1 1:1 跨站点配置同步与 SHA256 校验脚本。

---

## License

[MIT License](LICENSE) — 仅用于合法网络运维、家庭实验室与技术研究。
