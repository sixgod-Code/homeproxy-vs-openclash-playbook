#!/bin/sh
# Safe 1:1 Proxy Config Sync between Two ImmortalWrt Side-Routers (e.g., Site-A -> Site-B)
# Preserves target node's /etc/config/network (IP), /etc/config/system (hostname), and SSH host keys.
# Usage: sh sync-dual-n1.sh <SRC_IP> <DST_IP> [DST_SOCKS_LABEL]
# Example: sh sync-dual-n1.sh 192.168.1.3 192.168.1.2 "SiteB-SOCKS5-7891"

set -e

SRC="${1:?Usage: $0 <SRC_IP> <DST_IP> [DST_SOCKS_LABEL]}"
DST="${2:?Usage: $0 <SRC_IP> <DST_IP> [DST_SOCKS_LABEL]}"
LABEL="${3:-Remote-SOCKS5-7891}"
TMP_TAR="/tmp/n1_proxy_sync_$$.tar.gz"
OC_YAML_NAME=$(ssh -o BatchMode=yes "root@$SRC" "basename \$(uci -q get openclash.config.config_path)")

echo "[1/5] Packing dual-engine config bundle from $SRC (YAML: $OC_YAML_NAME)..."
ssh -o BatchMode=yes "root@$SRC" "tar -czf - -C / \
  etc/init.d/dnsmasq \
  etc/config/homeproxy \
  etc/homeproxy/scripts/generate_client.uc \
  etc/homeproxy/scripts/weekly_china_ip4.sh \
  etc/homeproxy/resources/china_ip4.txt \
  etc/homeproxy/resources/china_ip4.ver \
  etc/config/openclash \
  etc/openclash/config/$OC_YAML_NAME \
  etc/openclash/custom/openclash_custom_overwrite.sh \
  etc/openclash/proxy_provider \
  etc/openclash/rule_provider \
  etc/openclash/Country.mmdb \
  etc/openclash/china_ip_route.ipset \
  etc/openclash/china_ip6_route.ipset \
  etc/openclash/history \
  etc/crontabs/root" > "$TMP_TAR"

echo "[2/5] Backing up & cleaning legacy files on $DST..."
ssh -o BatchMode=yes "root@$DST" '
  set -e
  mkdir -p /root/backup-before-sync
  cp -a /etc/config/homeproxy /etc/config/openclash /etc/config/dhcp /etc/init.d/dnsmasq /root/backup-before-sync/ 2>/dev/null || true
  /etc/init.d/homeproxy stop 2>/dev/null || true
  /etc/init.d/homeproxy disable 2>/dev/null || true
  rm -f /etc/openclash/GeoIP.dat /etc/openclash/GeoSite.dat /etc/openclash/ASN.mmdb
  rm -rf /etc/openclash/proxy_provider/* /etc/openclash/rule_provider/*
'

echo "[3/5] Extracting bundle to $DST (preserving network/system/hostname)..."
ssh -o BatchMode=yes "root@$DST" "tar -xzf - -C /" < "$TMP_TAR"
rm -f "$TMP_TAR"

echo "[4/5] Applying target-specific settings & restarting services on $DST..."
ssh -o BatchMode=yes "root@$DST" "
  set -e
  chmod +x /etc/init.d/dnsmasq /etc/homeproxy/scripts/weekly_china_ip4.sh /etc/openclash/custom/openclash_custom_overwrite.sh
  chmod 600 /etc/crontabs/root
  uci set homeproxy.socks_lan.label='$LABEL'
  uci commit homeproxy
  uci set dhcp.@dnsmasq[0].min_cache_ttl='300'
  uci set dhcp.@dnsmasq[0].use_stale_cache='300'
  uci set dhcp.@dnsmasq[0].filter_aaaa='1'
  uci commit dhcp
  /etc/init.d/dnsmasq restart
  /etc/init.d/cron enable && /etc/init.d/cron restart
  /etc/init.d/openclash enable && /etc/init.d/openclash restart
"

echo "[5/5] Verifying SHA256 parity across $SRC and $DST..."
for h in "$SRC" "$DST"; do
  echo "--- $h ---"
  ssh -o BatchMode=yes "root@$h" "sha256sum /etc/openclash/config/$OC_YAML_NAME /etc/openclash/custom/openclash_custom_overwrite.sh /etc/homeproxy/scripts/generate_client.uc /etc/homeproxy/scripts/weekly_china_ip4.sh /etc/init.d/dnsmasq /etc/crontabs/root"
done
