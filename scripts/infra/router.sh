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
# Every interface with an own address also gets the first host (.1) of its
# network, e.g. MGMT_IF: 10.14.0.2 (own) and 10.14.0.1 (gateway)
# NETPLAN_EXT holds only these additional addresses, the own ones stay in the
# file of cloud-init; netplan appends the address lists of both files
WAN_IF="eth0"
MGMT_IF="mgmt0"
XTRN_IF="xtrn0"
NETPLAN_EXT="/etc/netplan/80-router-external.yaml"

# no dialogs (debconf, needrestart) and no reading from stdin: the script itself
# comes through the pipe of "curl | bash" and must not be consumed by apt
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

##############################################################################
# Gateways of the external networks, external_network_conf of env.yaml comes
# from create-vm through /etc/env.json (env: of the router in server_conf)
# python3 with yaml is always there, cloud-init depends on it
# stdout: the interfaces of the external networks, for the nftables rule
EXT_IFS=$(python3 - "$XTRN_IF" "$MGMT_IF" "$NETPLAN_EXT" <<'PY'
import ipaddress, json, os, sys, yaml

xtrn_if, mgmt_if, netplan_ext = sys.argv[1:4]
env     = json.load(open("/etc/env.json"))
nets    = env.get("external_network_conf") or {}
# own addresses of the router per interface, e.g. pblc0: 10.30.0.2/24
own     = {i: c.get("ip") for i, c in (env.get("netconf") or {}).items()}
rename  = yaml.safe_load(open("/etc/netplan/70-lab-rename-ifaces.yaml"))
# netplan ids (eth2, ...) of the renamed interfaces (pblc0, xtrn0, ...)
ids = {v["set-name"]: k for k, v in rename["network"]["ethernets"].items()}

ethernets, vlans, ifaces = {}, {}, set()

def add(iface, addr):
    """Additional address on a renamed interface, next to the own address
    from the file of cloud-init."""
    addrs = ethernets.setdefault(ids[iface], {"addresses": []})["addresses"]
    if addr not in addrs:
        addrs.append(addr)
    ifaces.add(iface)

# the first host (.1) of every network with an own address, the gateway of
# that network for the others, e.g. mgmt0: 10.14.0.2/24 and 10.14.0.1/24
for iface, addr in own.items():
    if not addr or iface not in ids:
        continue
    ip    = ipaddress.ip_interface(addr)
    first = next(ip.network.hosts())
    add(iface, f"{first}/{ip.network.prefixlen}")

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
        ifaces.add(iface)
        continue

    # flat network: the gateway next to the own address
    iface = net.get("iface", "")
    if iface not in ids:
        sys.exit(f"{name}: {iface or 'iface'} is not an interface of the router")
    add(iface, gw)

network = {"version": 2}
if ethernets:
    network["ethernets"] = ethernets
if vlans:
    network["vlans"] = vlans

with open(netplan_ext, "w") as f:
    os.fchmod(f.fileno(), 0o600)
    yaml.safe_dump({"network": network}, f, sort_keys=False)
# management may reach them, but is not one of them
print(",".join(f'"{i}"' for i in sorted(ifaces - {mgmt_if})))
PY
)

# a broken file stops here, before it touches the running network
netplan generate
netplan apply

# management may reach the external networks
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
