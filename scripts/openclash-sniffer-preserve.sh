#!/bin/sh
# Place at: /etc/openclash/custom/openclash_custom_overwrite.sh (chmod +x)
# Purpose : Make your source YAML (uci openclash.config.config_path) the single source of truth
#           for the `sniffer` block, preventing yml_change.sh from overwriting it on restart.
# Note    : Uses OpenClash's `-rYAML -I /usr/share/openclash` wrapper so Ruby 3+ Psych 4
#           properly loads YAML anchors (&anchor / *alias) without Psych::AliasesNotEnabled.

. /usr/share/openclash/ruby.sh
. /usr/share/openclash/log.sh
. /lib/functions.sh

LOG_TIP "Start Running Custom Overwrite Scripts..."
CONFIG_FILE="$1"
SRC_CONFIG=$(uci -q get openclash.config.config_path)

if [ -n "$SRC_CONFIG" ] && [ -f "$SRC_CONFIG" ]; then
	ruby -ryaml -rYAML -I "/usr/share/openclash" -E UTF-8 -e '
	  src = YAML.load_file(ARGV[0])
	  dst = YAML.load_file(ARGV[1])
	  if src && dst && src["sniffer"]
	    dst["sniffer"] = src["sniffer"]
	    File.open(ARGV[1], "w") { |f| YAML.dump(dst, f) }
	  end
	' "$SRC_CONFIG" "$CONFIG_FILE" >> /tmp/openclash.log 2>&1
fi

LOG_TIP "Custom Overwrite Scripts Finished."
exit 0
