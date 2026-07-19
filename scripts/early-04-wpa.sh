#!/bin/sh
# Install as /usr/local/etc/rc.syshook.d/early/04-wpa
# chmod +x on ONT cutover; chmod 644 while staging behind the BGW LAN.
#
# Replace WAN_IF and RG_WAN_MAC before use.

WAN_IF="igb0"
RG_WAN_MAC="xx:xx:xx:xx:xx:xx"

/sbin/ifconfig "${WAN_IF}" up
/sbin/ifconfig "${WAN_IF}" link "${RG_WAN_MAC}"
/usr/bin/killall wpa_supplicant 2>/dev/null
env OPENSSL_CONF=/conf/wpa/openssl.conf \
  /usr/local/sbin/wpa_supplicant -Dwired -i "${WAN_IF}" -B \
  -c /conf/wpa/wpa_supplicant.conf

(
  i=0
  while [ "$i" -lt 30 ]; do
    i=$((i + 1))
    sleep 2
    if /usr/local/sbin/wpa_cli -i "${WAN_IF}" status 2>/dev/null | /usr/bin/grep -q "EAP state=SUCCESS"; then
      sleep 2
      /usr/local/sbin/configctl interface reconfigure wan >/dev/null 2>&1
      exit 0
    fi
  done
) &
