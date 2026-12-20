# AT&T Fiber full bypass on OPNsense

Full bypass of an AT&T residential gateway (tested with **BGW210** and **OPNsense 26.7**) using `wpa_supplicant` EAP-TLS on the WAN. No netgraph. No Auth Bridge. ONT connects directly to OPNsense; the BGW can stay powered off as a cold spare.

```text
ONT → OPNsense WAN (EAP-TLS + MAC spoof + PCP 1)
         └─ LAN → house
```

This replaces the older pfSense / netgraph approach (see [MonkWho/pfatt](https://github.com/MonkWho/pfatt) for that lineage). The EAP / OpenSSL pieces build on community work in the [OPNsense forum](https://forum.opnsense.org/index.php?topic=41730.0) and projects like [owenthewizard/opnatt](https://github.com/owenthewizard/opnatt). The notes below focus on what breaks IPv6 after a cold reboot on OPNsense 26.x.

**Never commit PEMs, private keys, your real WAN MAC, DUID, serial number, or public IPs.**

---

## How it works

1. `wpa_supplicant` runs EAP-TLS on the WAN NIC using certs extracted from a residential gateway, with OpenSSL `SECLEVEL=0` and unsafe legacy renegotiation.
2. The WAN MAC is spoofed to the gateway WAN MAC AT&T expects for DHCP.
3. DHCP and DHCPv6 use VLAN priority **Background (1)** (`dhcpvlanprio` / `dhcp6vlanprio`).
4. DHCPv6 uses the AT&T **DUID-EN**, requests IA_NA + IA_PD (`/60`), and LAN tracks the WAN prefix.
5. An early syshook starts wpa, waits for `EAP state=SUCCESS`, then runs `configctl interface reconfigure wan` so DHCPv6 is not stuck soliciting before authorization.

---

## Prerequisites

- OPNsense 26.x (tested on 26.7) on amd64 with two physical NICs
- Console or LAN management access during cutover
- Residential gateway certs (`ca.pem`, `client.pem`, `private.pem`). Extraction tooling: [iwleonards/extract-mfg](https://github.com/iwleonards/extract-mfg). You are responsible for not bricking the gateway.
- Residential gateway **WAN MAC** and **serial** (for DUID-EN)

EAP-TLS authorizes the *device*, not the subscriber account. An authorized gateway's certs can authorize the link; service eligibility is separate (often tied to ONT / account).

---

## Setup

### 1. Install and assign interfaces

- WAN = NIC to ONT (example: `igb0`)
- LAN = house NIC with a static IPv4 you choose
- **Interfaces → Settings → Disable hardware VLAN filtering** = on

### 2. Set the DUID (critical)

**Interfaces → Settings → DHCP Unique Identifier** = your AT&T DUID-EN.

That maps to `OPNsense/Interfaces/settings/dhcp6_duid` and should appear in both `/var/db/dhcp6c_duid` and `/conf/dhcp6c_duid`.

Do **not** rely on `system.ipv6duid` alone. On 26.x, dhcp6c can ignore it and fall back to a DUID-LLT from the real NIC MAC, so Solicits never get Replies after reboot even when EAP and IPv4 work.

Helper: [`scripts/gen-duid.sh`](scripts/gen-duid.sh) (Pace / Motorola-Arris + serial → full DUID-EN string).

Verify:

```sh
php -r 'require_once "util.inc"; echo dhcp6c_duid_read(),"\n";'
```

Expect your DUID-EN, not a link-layer DUID.

### 3. WAN IPv4 / IPv6

| Setting | Value |
|---------|--------|
| IPv4 | DHCP |
| MAC | Spoof residential gateway **WAN** MAC |
| IPv6 | **DHCPv6** |
| Request only an IPv6 prefix | **Unchecked** (key must be **unset**, not empty string) |
| Prefix delegation size | **60** |
| Send IPv6 prefix hint | Checked |
| Use VLAN priority (IPv4) | Background **(1)** → config key **`dhcpvlanprio`** |
| Use VLAN priority (IPv6) | Background **(1)** → config key **`dhcp6vlanprio`** |

Wrong names such as `dhcpvlanpriority` / `dhcp6vlanpriority` do nothing. Everything looks configured; AT&T never answers.

Generated `/var/etc/dhcp6c.conf` should include `send ia-na`, `send ia-pd`, `prefix ::/60`, and `sla-len 4`.

### 4. LAN IPv6

- IPv6 = **Track interface** → WAN
- Prefix ID `0` is fine on OPNsense for a single LAN (unlike some older pfSense notes that avoided `0`)

### 5. Install EAP files

```text
/conf/wpa/ca.pem
/conf/wpa/client.pem
/conf/wpa/private.pem
/conf/wpa/openssl.conf          ← from conf/openssl.conf
/conf/wpa/wpa_supplicant.conf   ← from conf/wpa_supplicant.conf (set identity = WAN MAC)
```

```sh
chmod 600 /conf/wpa/*.pem
```

Copy [`scripts/early-04-wpa.sh`](scripts/early-04-wpa.sh) to:

```text
/usr/local/etc/rc.syshook.d/early/04-wpa
```

Edit `WAN_IF` and `RG_WAN_MAC` in the script. Also set `identity=` in `wpa_supplicant.conf` to the same MAC.

### 6. Staging vs cutover

| Phase | WAN cable | Early hook | VLAN prio | Manage via |
|-------|-----------|------------|-----------|------------|
| Staging | BGW LAN → WAN NIC | `chmod 644` (not executable) | Disabled | LAN or temporary WAN allow |
| Cutover | ONT → WAN NIC | `chmod +x` | Background (1) | **LAN only** |

### 7. Cutover checklist

- [ ] EAP SUCCESS / Authorized; WAN IPv4 public
- [ ] `dhcp6c_duid_read()` shows DUID-EN
- [ ] `pfctl -sr | grep "dhcpv6-server set ( prio 1 )"`
- [ ] `/var/etc/dhcp6c.conf` has ia-na + ia-pd + `::/60` / `sla-len 4`
- [ ] LAN has a `2600:…` GUA; `ping6` sourced from that GUA works
- [ ] Cold reboot: EAP + IPv4 + IPv6 all return

AT&T often will not answer ICMP to the WAN IA_NA. Judge IPv6 by the **LAN GUA**.

---

## OPNsense 26.x gotchas

These are the silent failures that burn the most time.

### 1) DUID where dhcp6c actually reads it

**Interfaces → Settings → DHCP Unique Identifier** (`dhcp6_duid`), plus both duid files. Not `system.ipv6duid` alone.

### 2) Exact VLAN priority field names

- `dhcpvlanprio` = `1`
- `dhcp6vlanprio` = `1`

Similar longer names are ignored.

### 3) Leave "Request only an IPv6 prefix" truly unset

An empty `dhcp6prefixonly` value can still suppress IA_NA in the PHP generator. Uncheck prefix-only if you want IA_NA + IA_PD.

### 4) Boot race before EAP is Authorized

dhcp6c can Solicit before EAP finishes. The early hook waits for `EAP state=SUCCESS`, then:

```sh
configctl interface reconfigure wan
```

### 5) Staging hook permissions

`chmod 644` while behind the BGW so the hook does not fight that path. `chmod +x` only when the WAN NIC is on the ONT.

### 6) Firmware updates hang (router-originated IPv6 is dead)

With `send ia-na` on, AT&T hands the router a WAN address (`2001:506:…::1/128`) that it never routes replies to. LAN clients are fine (they use the delegated `2600:…` prefix), but traffic the router itself starts (`pkg`, `fetch`, firmware checks) prefers IPv6, sources from that WAN address, and sits until it times out.

Check: `ping6 -S <WAN ia-na addr> 2001:4860:4860::8888` gets no replies, while sourcing from the LAN GUA does.

Fix (tested on 26.7.9_3): tick **Request only an IPv6 prefix** on WAN. `/var/etc/dhcp6c.conf` drops `send ia-na`, AT&T still returns the same `/60`, and router-originated IPv6 then works. Alternative: **System → Settings → General → Prefer IPv4 over IPv6**. This is a trade-off against gotcha 3: keep IA_NA only if you need it to match the BGW exactly.

### 7) Two router-advertisement daemons on the LAN

With LAN on **Track interface**, OPNsense auto-starts `radvd` (Managed + Other flags, i.e. DHCPv6) while the default dnsmasq also sends RAs (SLAAC). Clients get conflicting RAs and `radvd` logs `our AdvCurHopLimit on igb1 doesn't agree with fe80::…` (the other "router" is the box itself).

Check: `pgrep -lf 'radvd|dnsmasq'` shows both, and `grep enable-ra /usr/local/etc/dnsmasq.conf` is set.

Fix: **Interfaces → LAN → Track IPv6 Interface → Manual configuration → tick "Allow manual adjustment of DHCPv6 and Router Advertisements"** (`dhcpd6track6allowoverride`) and leave Router Advertisements disabled in **Services → Router Advertisements**. `radvd` stops, dnsmasq keeps sending RAs, and LAN IPv6 keeps working (clients may re-learn the default route within ~20 s).

---

## Config templates

See [`conf/`](conf/) and [`scripts/`](scripts/). Root shell on OPNsense is often **csh**; run scripts with `sh /path/to/script.sh`.

### Minimal early hook behavior

1. Bring WAN up and spoof MAC  
2. Start `wpa_supplicant` with `OPENSSL_CONF=/conf/wpa/openssl.conf`  
3. Background wait for EAP SUCCESS → `configctl interface reconfigure wan`

---

## Troubleshooting

| Symptom | Likely fix |
|---------|------------|
| `ca md too weak` / TLS fails | `openssl.conf` + `OPENSSL_CONF` + `SECLEVEL=0` |
| EAP OK, no WAN IPv4 | `dhcpvlanprio=1`, MAC spoof, VLAN hw filter off |
| dhcp6 Solicit forever | DUID location, `dhcp6vlanprio=1`, prefix hint `/60` |
| IPv6 dies after cold reboot | DUID + vlanprio keys + reconfigure-after-EAP |
| WAN `ping6` fails | Test from LAN GUA instead |
| Firmware check / `pkg update` hangs on IPv4-fine mirror | IA_NA address is unrouted; see gotcha 6 |
| `radvd` logs "AdvCurHopLimit … doesn't agree" | radvd and dnsmasq both sending RAs; see gotcha 7 |
| Hook runs while still on BGW | `chmod 644` the early hook until ONT cutover |

---

## Rollback

ONT → BGW again. Optionally point OPNsense WAN at BGW LAN, `chmod -x` the early hook, clear VLAN priority.

---

## References

- [OPNsense forum: AT&T fiber / wpa_supplicant](https://forum.opnsense.org/index.php?topic=41730.0)
- [OPNsense autorun / syshook](https://wiki.opnsense.org/development/backend/autorun.html)
- [Interfaces settings](https://docs.opnsense.org/manual/interfaces_settings.html)
- [owenthewizard/opnatt](https://github.com/owenthewizard/opnatt)
- Legacy pfSense / netgraph: [MonkWho/pfatt](https://github.com/MonkWho/pfatt)
- Cert extraction: [iwleonards/extract-mfg](https://github.com/iwleonards/extract-mfg)

## Credits

Community EAP / OpenSSL / early-hook patterns from the OPNsense forum thread above; DUID helper adapted from the classic pfatt `gen-duid.sh`; original pfatt lineage (aus → MonkWho and forks).
