#!/bin/sh
# Generate an AT&T DUID-EN identifier string from residential gateway info.
# Paste the result into OPNsense: Interfaces → Settings → DHCP Unique Identifier

ascii2hex() { echo -n "$*" | awk 'BEGIN{for(n=0;n<256;n++)ord[sprintf("%c",n)]=n}{len=split($0,c,"");for(i=1;i<=len;i++)printf("%x",ord[c[i]])}'; }

printhexstring() { awk '{l=split($0,c,"");for(i=1;i<l-1;i=i+2)printf("%s:",substr($0,i,2));print(substr($0,l-1,2))}'; }

echo
echo "Step 1) Residential gateway information"
echo
while read -p " Manufacturer [1=Pace, 2=Motorola/Arris]: " mfg; do
 ([ "$mfg" = "1" ] || [ "$mfg" = "2" ]) && break
done
while read -p " Serial number: " serial; do [ -n "$serial" ] && break; done
echo

[ "$mfg" = "1" ] && mfg="00D09E" || mfg="001E46"

# Full DUID-EN = type(00:02) + en(00:00:0d:e9) + identifier
identifier_hex=$(ascii2hex "$mfg-$serial" | printhexstring)
duid="00:02:00:00:0d:e9:${identifier_hex}"

echo "Identifier (enterprise payload): ${identifier_hex}"
echo "Full DUID-EN to paste in OPNsense: ${duid}"
echo
cat << EOF
Step 2) In OPNsense web UI:

  Interfaces → Settings → DHCP Unique Identifier
  Paste the Full DUID-EN value above, then Apply.

Do not rely on system.ipv6duid alone. Confirm with:

  php -r 'require_once "util.inc"; echo dhcp6c_duid_read(),"\\n";'

Step 3) Configure WAN IPv6 as DHCPv6 (not prefix-only), PD size 60,
Send IPv6 prefix hint, VLAN priority Background (1) for IPv4 and IPv6,
and spoof the residential gateway WAN MAC on the WAN interface.

EOF
