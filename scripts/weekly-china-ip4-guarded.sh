#!/bin/sh
# Place at: /etc/homeproxy/scripts/weekly_china_ip4.sh (chmod +x)
# Crontab : 30 4 * * 1 /etc/homeproxy/scripts/weekly_china_ip4.sh
# Purpose : Update HomeProxy china_ip4.txt weekly, and ONLY reload fw4 when HomeProxy
#           is active AND OpenClash is NOT running (prevents flushing OpenClash fw4 hooks).

/etc/homeproxy/scripts/update_resources.sh china_ip4
rc=$?
if [ "$rc" -eq 0 ]; then
	if pgrep -f "sing-box-c.json" >/dev/null 2>&1 && ! pgrep -x clash >/dev/null 2>&1; then
		/etc/init.d/firewall reload >/dev/null 2>&1
		echo "$(date '+%Y-%m-%d %H:%M:%S') [CRON] china_ip4 updated and fw4 reloaded." >> /var/run/homeproxy/homeproxy.log
	else
		echo "$(date '+%Y-%m-%d %H:%M:%S') [CRON] china_ip4 updated (skipped fw4 reload: HomeProxy inactive)." >> /var/run/homeproxy/homeproxy.log
	fi
fi
