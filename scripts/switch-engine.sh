#!/bin/sh
# Safe Mutually-Exclusive Switcher between HomeProxy (sing-box) and OpenClash (Mihomo)
# Ensures zero port conflict on shared SOCKS5 port (e.g. 7891) and clean dnsmasq/fw4 handoff.
# Usage: sh switch-engine.sh [homeproxy|openclash|status]

set -e

ACTION="${1:-status}"

show_status() {
  echo "=== ENGINE STATUS ==="
  echo "HomeProxy main_node     : $(uci -q get homeproxy.config.main_node || echo 'unset')"
  echo "HomeProxy server.enabled: $(uci -q get homeproxy.server.enabled || echo '0')"
  echo "OpenClash enable        : $(uci -q get openclash.config.enable || echo 'unset')"
  echo "=== RUNNING PROCESSES ==="
  ps w | grep -E 'sing-box|clash|mihomo' | grep -v grep || echo "(none)"
  echo "=== MEMORY ==="
  free -h
}

case "$ACTION" in
  homeproxy)
    echo "[1/3] Stopping & disabling OpenClash..."
    if [ -x /etc/init.d/openclash ]; then
      uci set openclash.config.enable='0'
      uci commit openclash
      /etc/init.d/openclash stop 2>/dev/null || true
      /etc/init.d/openclash disable 2>/dev/null || true
    fi
    echo "[2/3] Enabling & starting HomeProxy (client + SOCKS5 server)..."
    uci set dhcp.@dnsmasq[0].confdir='/tmp/dnsmasq.d'
    uci commit dhcp
    uci set homeproxy.server.enabled='1'
    uci commit homeproxy
    /etc/init.d/homeproxy enable
    /etc/init.d/dnsmasq restart
    fw4 check
    /etc/init.d/homeproxy restart
    echo "[3/3] Switched to HomeProxy!"
    sleep 2
    show_status
    ;;
  openclash)
    echo "[1/3] Stopping & disabling HomeProxy (including SOCKS5 server on 7891)..."
    if [ -x /etc/init.d/homeproxy ]; then
      uci set homeproxy.server.enabled='0'
      uci commit homeproxy
      /etc/init.d/homeproxy stop 2>/dev/null || true
      /etc/init.d/homeproxy disable 2>/dev/null || true
    fi
    rm -f /tmp/dnsmasq.d/dnsmasq-homeproxy.conf
    echo "[2/3] Enabling & starting OpenClash..."
    uci set openclash.config.enable='1'
    uci commit openclash
    /etc/init.d/openclash enable
    /etc/init.d/dnsmasq restart
    /etc/init.d/openclash start
    echo "[3/3] Switched to OpenClash!"
    sleep 3
    show_status
    ;;
  status)
    show_status
    ;;
  *)
    echo "Usage: $0 [homeproxy|openclash|status]"
    exit 1
    ;;
esac
