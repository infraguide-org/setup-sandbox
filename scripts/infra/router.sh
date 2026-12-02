#!/bin/bash
# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License

set -e

# Router: everything that comes in on any interface except WAN_IF and MGMT_IF
# is forwarded to WAN_IF and NATed behind its address. The router holds the
# gateway of each network of external_network_conf (env.yaml), reachable from
# MGMT_IF:
# * vlan networks: on XTRN_IF.<vlan>
# * flat networks: on their iface, next to the own address of the router
WAN_IF="eth0"
MGMT_IF="mgmt0"
XTRN_IF="xtrn0"
NETPLAN_EXT="/etc/netplan/80-router-external.yaml"
# "<iface> <addr>" per line, what has to be up after netplan apply
EXPECTED="/run/router-external.expected"

# no dialogs (debconf, needrestart) and no reading from stdin: the script itself
# comes through the pipe of "curl | bash" and must not be consumed by apt
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

##############################################################################
# Gateways of the external networks, external_network_conf of env.yaml comes
# from create-vm through /etc/env.json (env: of the router in server_conf)
# python3 with yaml is always there, cloud-init depends on it
python3 - "$XTRN_IF" "$NETPLAN_EXT" "$EXPECTED" <<'PY'
import ipaddress, json, os, sys, yaml

xtrn_if, netplan_ext, expected = sys.argv[1:4]
env     = json.load(open("/etc/env.json"))
nets    = env.get("external_network_conf") or {}
# own addresses of the router per interface, e.g. pblc0: 10.30.0.2/24
own     = {i: c.get("ip") for i, c in (env.get("netconf") or {}).items()}
rename  = yaml.safe_load(open("/etc/netplan/70-lab-rename-ifaces.yaml"))
# netplan ids (eth2, ...) of the renamed interfaces (pblc0, xtrn0, ...)
ids = {v["set-name"]: k for k, v in rename["network"]["ethernets"].items()}

ethernets, vlans, up = {}, {}, []
for name, net in nets.items():
    # without a range or a gateway there is nothing to route
    if not net.get("addr") or not net.get("gateway"):
        print(f"{name}: no addr or gateway, skipped", file=sys.stderr)
        continue
    cidr = ipaddress.ip_network(net["addr"])
    gw   = f"{net['gateway']}/{cidr.prefixlen}"
    if ipaddress.ip_address(net["gateway"]) not in cidr:
        sys.exit(f"{name}: gateway {net['gateway']} not in {net['addr']}")

    if net.get("vlan"):
        parent = net.get("iface", xtrn_if)
        iface  = f"{parent}.{net['vlan']}"
        if parent not in ids:
            sys.exit(f"{name}: {parent} is not an interface of the router")
        vlans[iface] = {
            "id":         int(net["vlan"]),
            "link":       ids[parent],
            "addresses":  [gw],
            "dhcp4":      False,
            "dhcp6":      False,
            "link-local": [],
        }
        up.append((iface, gw))
        continue

    # flat network: the complete list, own address and gateway, so the result
    # does not depend on how netplan merges it with the file of cloud-init
    iface = net.get("iface", "")
    if iface not in ids:
        sys.exit(f"{name}: {iface or 'iface'} is not an interface of the router")
    addrs = ethernets.setdefault(ids[iface], {"addresses": []})["addresses"]
    for addr in (own.get(iface), gw):
        if addr and addr not in addrs:
            addrs.append(addr)
            up.append((iface, addr))

network = {"version": 2}
if ethernets:
    network["ethernets"] = ethernets
if vlans:
    network["vlans"] = vlans

with open(netplan_ext, "w") as f:
    os.fchmod(f.fileno(), 0o600)
    yaml.safe_dump({"network": network}, f, sort_keys=False)
with open(expected, "w") as f:
    f.writelines(f"{iface} {addr}\n" for iface, addr in up)
PY

# a broken file stops here, before it touches the running network
netplan generate
netplan apply

# every address has to be up, the gateways for the others and the own ones
sleep 2
while read -r iface addr; do
  if ! ip -br addr show dev "$iface" 2>/dev/null | grep -qw "$addr"; then
    echo "Error: $addr not on $iface after netplan apply" >&2
    ip -br addr >&2
    exit 1
  fi
done < "$EXPECTED"

# interfaces of the external networks, management may reach them
EXT_IFS=$(cut -d' ' -f1 "$EXPECTED" | sort -u | sed 's/.*/"&"/' | paste -sd, -)
MGMT_RULE=""
if [ -n "$EXT_IFS" ]; then
  MGMT_RULE="iifname \"${MGMT_IF}\" oifname { ${EXT_IFS} } accept"
fi

apt-get update
apt-get install -y nftables </dev/null

##############################################################################
# IP forwarding, persistent and right now
cat > /etc/sysctl.d/90-router.conf <<EOF
net.ipv4.ip_forward = 1
EOF
sysctl --system >/dev/null

##############################################################################
# Firewall / NAT
cat > /etc/nftables.conf <<EOF
#!/usr/sbin/nft -f

flush ruleset

table inet filter {
    chain input {
        type filter hook input priority filter;
    }
    chain forward {
        type filter hook forward priority filter; policy drop;
        # answers to connections opened from inside
        ct state established,related accept
        # all interfaces except WAN and management may go out via WAN
        iifname != { "lo", "${WAN_IF}", "${MGMT_IF}" } oifname "${WAN_IF}" accept
        # the lab reaches the external networks (floating IPs), not the other way
        ${MGMT_RULE}
    }
    chain output {
        type filter hook output priority filter;
    }
}

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat;
        oifname "${WAN_IF}" masquerade
    }
}
EOF

nft -c -f /etc/nftables.conf
systemctl enable  nftables
systemctl restart nftables
