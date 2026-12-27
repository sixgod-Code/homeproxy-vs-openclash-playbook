# 单臂旁路由双引擎终极配置与避坑 SOP（AI Bot & SRE 唯一参考蓝图）

> **文档定位**：本文档沉淀自 **斐讯 N1（Amlogic S905D / 4C A53 / 2GB RAM / ImmortalWrt k6.12）单臂旁路由** 上对 **OpenClash（Mihomo Fake-IP）** 与 **HomeProxy（sing-box Real-IP）** 历时多轮的 **40+ 项全维度对抗压测与源码级审计**。
>
> **面向读者**：后续运维工程师或 **AI Agent / Bot** 读取本文档后，可直接对照「黄金参数清单」核查、修复、调优并验收出**零泄露、不降速、极低内存、双引擎和平共存、双机可 1:1 克隆**的最完美生产状态。

---

## 0. AI Bot 快速核查总表（Golden State Checklist）

任何自动化巡检或新建配置，**必须同时满足以下 17 条黄金标准**：

| # | 作用域 | 黄金配置标准 | 未达标时的典型症状 |
| :-: | :--- | :--- | :--- |
| 1 | `dnsmasq` | `/etc/init.d/dnsmasq` 劫持规则为 **`priority -105` + `meta l4proto { tcp, udp } th dport 53`** | 仅劫持 UDP 53 且优先级 `-95` 时，TCP 53 查 `114.114.114.114` 拿回污染 IP 并泄露 AAAA；查 `8.8.8.8` 绕过分流 |
| 2 | `dnsmasq` | `filter_aaaa='1'`、`min_cache_ttl='300'`、`use_stale_cache='300'`、`dhcp.lan.ignore='1'` | `min_cache_ttl=3600` 会让 DDNS/高动态 CDN 变更后卡旧 IP 达 1 小时 |
| 3 | `单臂内核` | `lan.masq='0'`、`drop_invalid='0'`、`fullcone='0'`、`mtu_fix='0'`、`send_redirects=0`、`tcp_be_liberal=1` | 单网口双进双出引发 RX FIFO 溢出，国内直连被腰斩 |
| 4 | `内核拥塞` | `BBR + fq + 16MB socket buffer + netdev_max_backlog=4096 + tcp_ecn=0 + tcp_mtu_probing=1` + `eth0` Ring `1024` + IRQ 绑 `CPU3` + **RPS `7` + XPS `7`（CPU0–2）** + RFS `4096/32768` | 手机端上传卡死 `< 1 Mbps`、跨洋高延迟单流跑不满、单核 TX/RX 突发抖动 |
| 5 | `OpenClash` | **`bypass_gateway_compatible='0'`**（配合第 3 条单臂内核参数） | 开启后会插入 `openclash_post masquerade`，实测国内直连带宽直接折半甚至跌 5 倍 |
| 6 | `OpenClash` | `geodata_loader='memconservative'`，清理未用的 `GeoIP.dat`/`GeoSite.dat`/`ASN.mmdb` 与旧无后缀规则 | 内存多占 50+ MB、eMMC 浪费 38+ MB 僵尸文件 |
| 7 | `OpenClash` | `proxy-providers` 必加 **`override.additional-prefix`** 且 **`exclude-filter: "(?i)优选-"`**，`lazy: true`、`interval: 600` | 同名 CF 优选节点互相覆盖、地区正则大面积打偏/空组、深夜 3 分钟全量轮询耗 CPU 与 VPS 流量 |
| 8 | `OpenClash` | `dns.nameserver-policy` 必包含 **`"rule-set:oc-cn-domain,AppleCN-Domain"` → 国内 DoH** | Fake-IP 跳过国内域名后找不到策略，退回海外 `nameserver` 查真实 IP，平白多 250ms 且绕美 |
| 9 | `OpenClash` | 仅在防火墙层 `disable_udp_quic='1'` + `china_ip_route='1'` 拒绝非大陆 UDP 443，**删除规则顶部的全局 UDP 443 REJECT** | 顶部全局拦截会把 B 站/微信/抖音等国内 QUIC 一刀切全杀 |
| 10 | `OpenClash` | **Google FCM (`mtalk.google.com` / `5228-5230`) 走代理**，不误杀 `wns.windows.com`，禁用过宽 `DOMAIN-KEYWORD` | 国内直连 `5228` 易被 RST/丢包导致安卓后台推送断联 |
| 11 | `OpenClash` | `sniffer` 设 **`parse-pure-ip: true` + `route-only: true`**，UCI 设 `enable_meta_sniffer_custom='0'` + 保真钩子 `openclash_custom_overwrite.sh`（用 `-rYAML` 加载锚点） | `yml_change.sh` 启动时会把主 YAML 的 `sniffer` 抹回默认模板；普通 `YAML.load_file` 会因 YAML 锚点静默失败 |
| 12 | `OpenClash` | `external-controller: 0.0.0.0:9090` 必配 **24 位强随机 `secret`**，`socks-port: 7891` 带强鉴权 | 默认弱口令暴露在局域网管理面 |
| 13 | `HomeProxy` | `generate_client.uc` 补 `ip_is_private: true` + `rule_set: ["geosite-cn","geoip-cn"]` → `direct-out`；`china-dns` 对齐 `ipv4_only` | 显式连 `mixed:5330` 访问国内全绕美（且易撞 VPS 防回国超时） |
| 14 | `HomeProxy` | 固定 IP 的 VPS 节点（如 AnyTLS/Reality）**`address` 直填公网 IP、`tls_sni` 保留域名** | 依赖国内 DoH 解析海外小众域名偶发 `SERVFAIL` 导致代理短时断联 |
| 15 | `双引擎互斥` | 切 OpenClash 必同步停 `homeproxy.server.enabled='0'`（释放 `7891`）；`weekly_china_ip4.sh` 必加守卫锁 | `7891` 端口冲突导致启动失败；周一凌晨定时 `firewall reload` 冲掉运行中 OpenClash 的 `fw4` 钩子 |
| 16 | `OpenClash` | 清理 `/etc/openclash/custom/*.list` 中的 Windows `\r` (`0x0d`) 换行符，并补齐国产手机/厂商直连域名（`heytapdl.com`/`allawntech.com`/`miui.com`/`hicloud.com`/`pddpic.com` 等） | `dnsmasq_openclash_chnroute_pass.conf` 出现 `services.googleapis.cn\r` 导致 `nftset` 放行静默失效；国产系统域名漏进 `MATCH,国外` 绕美解析失败导致手机卡转圈 |
| 17 | `主路由协同` | 单 AP 分频 SSID 主路由关闭 `ap_roaming` 与 `perfer_5g`；静态 DHCP 同时填满 `dns1` 与 `dns2` 为旁路由 IP；无外网 IPv6 时关闭内网 IPv6 RA | 弱信号边缘（`-78 ~ -86 dBm`）误触发踢下线/重连；Android/ColorOS 单 DNS 下自动强塞 `114.114.114.114`；局域网持续收到无效 IPv6 RA 噪声 |

---

## 1. 底层共用基座：DNS 劫持优先级陷阱与根治

### 坑点根因（实测击穿）
ImmortalWrt 默认 `/etc/init.d/dnsmasq` 的 DNS 劫持规则存在**两个隐蔽缺陷**：
1. 仅匹配 `udp dport 53`，**漏掉了 `tcp dport 53`**；
2. 链优先级为 `priority -95`（`dstnat + 5`），**晚于 `fw4 dstnat`（`priority -100`）**。

实测后果：
- 客户端向 `114.114.114.114:53 (TCP)` 查海外域名 → `fw4` 放行国内 IP → 穿透到国内明文 DNS → **拿到 GFW 污染 IP（如 `185.45.5.35`）并绕过 `filter-AAAA` 泄露假 IPv6（`2001::1`）**；
- 客户端向 `8.8.8.8:53 (TCP)` 查国内域名 → 在 `-100` 被代理抢先劫走 → 绕去海外 DNS 拿回香港/海外 CDN IP。

### 根治方案（持久化 + 0 断连热生效）
将 `/etc/init.d/dnsmasq` 中的劫持链优先级提前至 **`-105`（`dstnat - 5`，早于 `fw4`）** 并同时匹配 TCP 与 UDP：

```sh
cp -a /etc/init.d/dnsmasq /etc/init.d/dnsmasq.bak
sed -i 's/priority -95; policy accept;/priority -105; policy accept;/' /etc/init.d/dnsmasq
sed -i 's/meta nfproto { ipv4, ipv6 } udp dport 53 counter redirect to :$dns_port/meta nfproto { ipv4, ipv6 } meta l4proto { tcp, udp } th dport 53 counter redirect to :$dns_port/' /etc/init.d/dnsmasq

# 收敛缓存 TTL，避免 DDNS/CDN 切 IP 后卡旧记录 1 小时
uci set dhcp.@dnsmasq[0].min_cache_ttl='300'
uci set dhcp.@dnsmasq[0].use_stale_cache='300'
uci set dhcp.@dnsmasq[0].filter_aaaa='1'
uci commit dhcp
/etc/init.d/dnsmasq restart
```

验证结果：执行 `nft list table inet dnsmasq` 应仅见唯一一条干净规则：
```nft
table inet dnsmasq {
	chain prerouting {
		type nat hook prerouting priority dstnat - 5; policy accept;
		meta nfproto { ipv4, ipv6 } meta l4proto { tcp, udp } th dport 53 counter redirect to :53 comment "DNSMASQ HIJACK"
	}
}
```
向 `8.8.8.8`、`1.1.1.1`、`114.114.114.114`、`223.5.5.5` 的 UDP 53 与 TCP 53 发起查询，全部在 **3–12ms** 被 N1 拦截，0 污染、0 AAAA 泄露。

---

## 2. OpenClash (Mihomo) 终极精修与 8 大深坑根治

完整脱敏生产模板见 [`../configs/openclash-perfect-template.yaml`](../configs/openclash-perfect-template.yaml)。

### 2.1 `bypass_gateway_compatible='1'` 导致单臂国内直连严重降速
- **现象**：开启 OpenClash 旁路由兼容模式后，会在 `fw4 srcnat` 注入 `openclash_post` 链并对所有非本机源做 `masquerade`，导致国内下行流量全部双进双出绕单臂 N1 一圈。
- **同源 50MB 实测铁证**（同一 Wi-Fi 客户端、同一 N1 硬件）：
  - `bypass_gateway_compatible='1'`：清华源 **`117.0 Mbps`** ｜ 华为云（同一 CDN IP）**`46.5 Mbps`**
  - `bypass_gateway_compatible='0'`：清华源 **`223.3 Mbps`**（**+91%**） ｜ 华为云 **`257.2 Mbps`**（**+453%**，跑满 Wi-Fi 单流）
- **结论**：只要已按第 0 节配置好单臂内核参数（`lan.masq='0'`、`drop_invalid='0'`、`send_redirects=0`、`tcp_be_liberal=1`）且主路由支持非对称回包（如爱快 iKuai / OpenWrt / 华硕），**务必关闭 `bypass_gateway_compatible='0'`**。

### 2.2 Fake-IP + `oc-cn-domain` 缺失 `nameserver-policy` 的隐性 DNS 绕路坑
- **根因**：OpenClash 开启 `china_ip_route='1'` + `china_ip_route_domain_source='mrs'` 后，会自动向 `fake-ip-filter` 注入 `rule-set:oc-cn-domain`（让中国域名直接返回真实 IP）。但此时还处于 DNS 阶段，未进入 `rules` 路由匹配；若 `dns.nameserver-policy` 里只手写了十几个国内站点而未写 `rule-set:oc-cn-domain`，所有其余国内域名在跳过 Fake-IP 后都会落入默认海外 `nameserver`（`8.8.8.8`/`1.1.1.1`）解析，不仅延迟飙到 250ms+，还极易拿到海外 CDN IP 导致国内站绕美！
- **根治**：在 `dns.nameserver-policy` 中直接加入：
  ```yaml
  nameserver-policy:
    "rule-set:oc-cn-domain,AppleCN-Domain":
      - https://223.5.5.5/dns-query
      - 223.5.5.5
  ```
  同时删掉手动重复定义的 `China-Domain.mrs`（直接复用 OpenClash 自动生成的 `oc-cn-domain.mrs`，且确保其 URL 走加速镜像，省去一份 520KB 内存树）。实测 `deepseek.com`、`kimi.moonshot.cn`、`12306.cn` 等全部在 **4–15ms** 返回本地最优真实 IP。

### 2.3 `sniffer` 唯一事实源方案与 Ruby YAML 锚点坑
- **选型结论**：Fake-IP 模式下**应启用 `parse-pure-ip: true` + `route-only: true`**（常规走 DNS 的连接不触发纯 IP 嗅探，几乎零开销；仅对极少数硬编码 IP 的 App 做 SNI/Host 嗅探分流）。
- **源码级坑点**：OpenClash 的 `/usr/share/openclash/yml_change.sh`（第 558–573 行）每次启动都会**强行重写 `Value['sniffer']`**——开启 `enable_meta_sniffer` 会用内置默认模板覆盖主 YAML，关闭则会强制把 `sniffer.enable` 置为 `false`。
- **Ruby 3.x Psych 4+ 隐藏坑**：若在自定义脚本里直接写 `ruby -ryaml -e 'YAML.load_file(...)'`，遇到主 YAML 中的 `&anchor` / `*alias` 锚点会直接抛出 `Psych::AliasesNotEnabled`！
- **优雅根治**：
  1. UCI 固定 `enable_meta_sniffer='1'`、`enable_meta_sniffer_pure_ip='1'`、`enable_meta_sniffer_custom='0'`；
  2. 将 [`../scripts/openclash-sniffer-preserve.sh`](../scripts/openclash-sniffer-preserve.sh) 放入 `/etc/openclash/custom/openclash_custom_overwrite.sh`，使用 OpenClash 内置库 **`ruby -ryaml -rYAML -I "/usr/share/openclash"`** 在启动阶段把源 `config_path` 中的 `sniffer:` 块原封不动还原到运行态配置中。从此只需维护一份主 YAML！

### 2.4 节点污染、地区正则错配与内存极限压控（`130 MB → 75 MB`）
- **自建节点订阅清洗**：`byJoey/dun` 等一键脚本默认附带 21 个同名 `优选-*` CF-WS 节点。多台 VPS 同时作 `proxy-providers` 时必须：
  1. 每个 provider 加 `override.additional-prefix`（如 `US-LA-`、`US-SEA-`、`GCP-USW-`）；
  2. 加 `exclude-filter: "(?i)优选-"` 过滤掉垃圾同名 CF 节点；
  3. 地区分组正则覆盖自建节点前缀关键词，避免主力节点掉进 `其他` 组或业务组指到空组（空组会兜底为 `REJECT` 或 `DIRECT`）。
- **N1 2GB 内存极致瘦身（实测 VmRSS 仅 `75.9–77.6 MB`）**：
  - `uci set openclash.config.geodata_loader='memconservative'` 且 YAML 同步设 `geodata-loader: memconservative`；
  - 所有 `url-test` 组改 `lazy: true`、`interval: 600`（杜绝深夜空跑轮询耗 CPU 和刷 GCP 免费机流量）；
  - 当全部规则已迁至 `.mrs` + `Country.mmdb`（212 KB）时，直接删除未启用的 `GeoIP.dat`（15.9 MB）、`GeoSite.dat`（11.2 MB）、`ASN.mmdb`（8.7 MB）及旧无后缀纯文本 `rule_provider` 和废弃 `proxy_provider`，**直接释放 ~38 MB eMMC 空间**（整个 `/etc/openclash` 仅 `15.1 MB`）。

### 2.5 规则精准修正清单
- **删除**顶部全局 `AND,((DST-PORT,443),(NETWORK,UDP)),REJECT` → 改由 UCI `disable_udp_quic='1'` + `china_ip_route='1'` 在 `fw4` 防火墙层仅拒绝 `ip daddr != @china_ip_route` 的 UDP 443，**保住国内 QUIC**；
- **修正** Google FCM：`DOMAIN-SUFFIX,mtalk.google.com,Google` + `DST-PORT,5228-5230,Google`（国内直连 `5228` 极易丢包断推送）；
- **删除** 误伤规则：`DOMAIN-KEYWORD,cursor,...`（保留精确 `cursor.sh`/`cursor.com`）与 `DOMAIN-SUFFIX,wns.windows.com,REJECT`；
- **关闭** `ntp.enable: false` / `write-to-system: false`（避免与 OpenWrt 自带 `sysntpd` 重复争抢）。

### 2.6 实网排查挖出的 3 个隐蔽稳定性坑（CRLF / 国产厂商域名漏代理 / 主路由协同）
1. **OpenClash `custom/*.list` 自带 `\r` (`0x0d`) 导致 `dnsmasq nftset` 规则失效**：
   - 部分安装包默认 `/etc/openclash/custom/openclash_custom_chnroute_pass.list`（及 `chnroute6_pass.list`）含 CRLF，生成 `/tmp/dnsmasq.d/dnsmasq_openclash_chnroute_pass.conf` 时会把 `0x0d` 直接拼进域名（如 `nftset=/services.googleapis.cn\r/inet#fw4#china_ip_route_pass`），导致前几条 Google Play 放行规则永远匹配不到。
   - **修复**：`sed -i 's/\r$//' /etc/openclash/custom/*.list`，重启 OpenClash 后用 `hexdump -C /tmp/dnsmasq.d/dnsmasq_openclash_chnroute_pass.conf` 确认 0 处 `0d`。
2. **国产手机厂商系统域名未命中 `oc-cn-domain` 漏进海外代理卡死**：
   - 实测 OPPO/ColorOS 的 `mdp-appconf-cn.heytapdl.com` 等国内专用域名若未收录在 `oc-cn-domain`，会落入 `MATCH,国外` 绕去海外节点，而海外 DNS 解析返回空结果并挂起 10 秒～数分钟，手机端体感类似“突然断网转圈”。
   - **修复**：在主 YAML 的 `nameserver-policy`、`fake-ip-filter` 与 `rules` 三处同步补齐 OPPO/小米/华为/Vivo/拼多多常见系统域名直连（已内置于 [`../configs/openclash-perfect-template.yaml`](../configs/openclash-perfect-template.yaml)）。
3. **主路由（以爱快 iKuai 为例）与旁路由协同防抖动 3 件套**：
   - 单台路由器且 2.4G/5G 独立 SSID 时，**关闭 `ap_roaming`（AP 漫游）与 `perfer_5g`（5G 优先）**，避免终端在 `-78 ~ -86 dBm` 边缘被误踢重连；
   - 给走旁路由的静态 DHCP 设备**同时将 `dns1` 和 `dns2` 都填为旁路由 IP**，阻止 Android/ColorOS 在仅下发单 DNS 时自动塞入 `114.114.114.114`；
   - 外网已关 IPv6 时，务必同步关闭主路由 **LAN 口 IPv6 RA**（避免局域网持续广播无效 `mtu 1440` RA 包）；
   - N1 `eth0` 在 `/etc/rc.local` 持久化 `smp_affinity=8`（IRQ→CPU3）+ `rps_cpus=7` + `xps_cpus=7`（软中断收发均分给 CPU0–2）+ `rps_flow_cnt=4096` + `rps_sock_flow_entries=32768`。

---

## 3. HomeProxy (sing-box) 4 大隐藏补丁（休眠随时可用）

即使以 OpenClash 为主力，也建议将休眠态 HomeProxy 同步打好以下 4 个补丁，确保随时一键切回即达满分：

1. **修复 `mixed:5330` 及“国内域名解析到海外 IP”绕美问题**：
   - 原生 `bypass_mainland_china` 模式下，`/etc/homeproxy/scripts/generate_client.uc` 虽然加载了 `geosite-cn`/`geoip-cn` 规则集，却未在 `route.rules` 中写入直连分流，导致显式连 `5330` 代理访问国内站全走海外（撞 VPS 防回国直接超时）。
   - 在 `generate_client.uc` 的 `if (routing_mode === 'bypass_mainland_china')` 中补充：
     ```javascript
     if (length(proxy_domain_list))
       push(config.route.rules, { rule_set: 'proxy-domain', action: 'route', outbound: 'main-out' });
     push(config.route.rules, { ip_is_private: true, action: 'route', outbound: 'direct-out' });
     push(config.route.rules, { rule_set: ['geosite-cn', 'geoip-cn'], action: 'route', outbound: 'direct-out' });
     ```
   - 同步将 `china-dns` 规则策略改为 `(ipv6_support !== '1') ? 'ipv4_only' : 'prefer_ipv6'`，消除关闭 IPv6 时的冗余 AAAA 查询。
2. **固定 IP 节点直填 IP + 保留 `tls_sni`**：
   - 仅动态 IP 节点（如临时 IP 的免费云主机）保留域名；固定公网 IP 节点直接将 `address` 设为 IP 并保留 `tls_sni` 原域名，彻底杜绝上游国内 DoH 偶发 `SERVFAIL` 导致的代理短时中断。
3. **双引擎安全守卫版每周 `china_ip4` 更新**：
   - 使用 [`../scripts/weekly-china-ip4-guarded.sh`](../scripts/weekly-china-ip4-guarded.sh) 挂入 `crontab`（`30 4 * * 1`，避开 OpenClash `04:00`/`05:00` 定时窗口）。仅当 `sing-box-c` 运行且 `clash` 未运行时才执行 `firewall reload`，杜绝冲掉 OpenClash 的 `fw4` 规则。
4. **`7891` 端口严格互斥**：
   - 切换至 OpenClash 时必须同时关闭 `homeproxy.server.enabled='0'`（已集成至最新版 [`../scripts/switch-engine.sh`](../scripts/switch-engine.sh)）。

---

## 4. 全维度对抗验收清单与实测基线

完成配置后，按以下 6 个维度逐项压测验收（所有基线均来自斐讯 N1 真实实测）：

| 维度 | 验收命令 / 场景 | 合格基线（N1 实测值） |
| :--- | :--- | :--- |
| **1. DNS 零泄露 & 双 53 劫持** | 向 `8.8.8.8`/`1.1.1.1`/`114.114.114.114`/`223.5.5.5` 分别发 **UDP 53 & TCP 53** 查 `google.com`、`x.com`、`baidu.com`（A & AAAA）；查 `o-o.myaddr.l.google.com TXT` | 全部 3–12ms 被拦；国内真 IP、海外干净 IP/Fake-IP；**AAAA 100% 为空**；海外递归出口为美西 Cloudflare（零国内 DNS 泄露） |
| **2. L3/L4 UDP TPROXY & QUIC** | 测海外 NTP 123（`162.159.200.1`）、海外 STUN（`stun.cloudflare.com:3478` / `stun.l.google.com:19302`）、国内 STUN（`stun.miwifi.com:3478`）、海外 UDP 443 QUIC | 海外 STUN 反射 IP 等于代理节点 IP（零 UDP 泄露）；国内 STUN 反射宽带家宽 IP；`QUIC REJECT` 仅拦非大陆 UDP 443 |
| **3. Path MTU & 全端口穿透** | `ping -f -l 1472` 测 LAN/CN/OS；连 `github.com:22`、`smtp.gmail.com:587`、非标端口 `8080`/`55555` | 全路径 **1500 完整 MTU**；SSH/SMTP/非标端口全通 |
| **4. 吞吐 & Bufferbloat** | 国内 50MB 直连测速 + 海外单流/4 流下载 + 5MB POST 上传（`speed.cloudflare.com/__up`）+ 满载同步 Ping 网关/223.5.5.5 | 国内 Wi-Fi 单流 **`223–257 Mbps`**；海外上传 **`15–50 Mbps`** 无卡死；满载 Ping 223.5.5.5 均值增幅 **`< 1 ms`**；`eth0` RX/TX 丢包 **`+0/+0`** |
| **5. 100 并发风暴** | 瞬时发起 50 海外 HTTPS + 50 国内 HTTPS 并发请求 | **`100/100` 全通（`< 2s`）**、`conntrack < 1000/65536`、Load `0.00`、温度 `44°C`、日志 0 报错 |
| **6. 回连端口安全** | 测 `7891` 无认证 / 错密码 / 正确凭证连内网主路由 + 国内站 + 海外站；测 `7893`/`5330` 国内与海外分流 | 无认证/错密码 `< 50ms` 秒拒；有效凭证内网直通、国内走家宽、海外走代理 |

---

## 5. 双 N1 1:1 跨站点克隆同步 SOP

当你有两台同型号旁路由（例如 `Site-A: .3` 主力与 `Site-B: .2` 异地备机）时，使用 [`../scripts/sync-dual-n1.sh`](../scripts/sync-dual-n1.sh) 执行零误差同步：

- **自动同步**：`/etc/init.d/dnsmasq`、HomeProxy 完整加固配置与脚本、OpenClash 终版配置 + 保真钩子 + `proxy_provider` + `rule_provider/*.mrs` + `Country.mmdb` + 策略记忆 DB (`history/*.db`)、`/etc/crontabs/root`；
- **严格隔离保留（绝不覆盖）**：目标机 `/etc/config/network`（静态 IP）、`/etc/config/system`（主机名）、`dhcp.lan.ignore='1'`、SSH host key；
- **强一致性校验**：同步后对 6 个核心配置文件做双机 `sha256sum` 比对（必须 100% 字节级一致），并对目标机的 `9090` API、DNS UDP/TCP、`7891`/`7893` 逐一实测验收后再安全 `sync && poweroff` 带往异地部署。
