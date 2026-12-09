#!/bin/bash
# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License
##############################################################################
# Router: everything that comes in on any interface except WAN_IF and MGMT_IF
# is forwarded to WAN_IF and NATed behind its address.
# * it holds the gateway (.1) of the management network, the lab reaches the
#   external networks over it (scripts/infra/external-routes.sh)
# * it holds the gateway of each network of external_network_conf (env.yaml),
#   one netplan file per network type: flat and vlan
# * MGMT_IF reaches the external networks, not the other way
# * an external network with nameservers: reaches them (DNS only), NATed behind
#   the router, so the answer comes back over it and not over the default
#   route of the DNS server
# /etc/env.json comes from create-vm: netconf (own addresses) and
# external_network_conf (env: of the router in server_conf)
# All networks are /24, the script relies on it.

##############################################################################
# settings
set -e

##############################################################################
# variables
WAN_IF="eth0"
MGMT_IF="mgmt0"
XTRN_IF="xtrn0"
ENV_JSON="/etc/env.json"
RENAME_CONF_FILE="/etc/netplan/70-lab-rename-ifaces.yaml"
NETPLAN_DIR="/etc/netplan"

##############################################################################
# packages

# no dialogs (debconf, needrestart) and no reading from stdin: the script itself
# comes through the pipe of "curl | bash" and must not be consumed by apt
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

apt-get update
apt-get install -y nftables jq </dev/null

##############################################################################
# IP forwarding, persistent and right now
cat > /etc/sysctl.d/90-router.conf <<SYSCTL
net.ipv4.ip_forward = 1
SYSCTL
sysctl --system >/dev/null

##############################################################################
# Network config with netplan

# netplan id of a renamed interface, e.g. pblc1 -> eth1, from the rename file
# of create-vm: "ethN:" stands 3 lines above "set-name:"
netplan_id() {
  local ifname="$1"
  grep -B3 "set-name: \"$ifname\"" "$RENAME_CONF_FILE" | grep -o '^ *eth[0-9]*' | tr -d ' '
}

# netplan file with one section (ethernets, vlans), none without entries
netplan_file() {
  local file="$1" section="$2" entries="$3"
  rm -f "$file"
  if [ -n "$entries" ]; then
    printf 'network:\n  version: 2\n  %s:\n%s\n' "$section" "$entries" > "$file"
    chmod 600 "$file"
  fi
}

# management: the gateway (.1), e.g. mgmt0: 10.14.0.2/24 -> 10.14.0.1/24
MGMT_IP=$(jq -r --arg mgmt "$MGMT_IF" '.netconf[$mgmt].ip' "$ENV_JSON")
cat > "$NETPLAN_DIR/80-router-mgmt.yaml" <<YAML
network:
  version: 2
  ethernets:
    $(netplan_id "$MGMT_IF"):
      addresses: [${MGMT_IP%.*}.1/24]
YAML
chmod 600 "$NETPLAN_DIR/80-router-mgmt.yaml"

# flat external networks: the gateway on their iface, e.g. pblc1: 10.30.0.1/24
FLAT_YAML=$(jq -r '.external_network_conf[] | select(.vlan | not) | "\(.iface) \(.gateway)"' "$ENV_JSON" |
  while read -r iface gateway; do
    cat <<YAML
    $(netplan_id "$iface"):
      addresses: [${gateway}/24]
YAML
  done)
netplan_file "$NETPLAN_DIR/80-router-flat.yaml" ethernets "$FLAT_YAML"

# vlan external networks: the gateway on XTRN_IF.<vlan>,
# e.g. xtrn0.3010: 10.30.10.1/24
VLAN_YAML=$(jq -r '.external_network_conf[] | select(.vlan) | "\(.vlan) \(.gateway)"' "$ENV_JSON" |
  while read -r vlan gateway; do
    cat <<YAML
    ${XTRN_IF}.${vlan}:
      id: ${vlan}
      link: $(netplan_id "$XTRN_IF")
      addresses: [${gateway}/24]
      dhcp4: false
      dhcp6: false
      link-local: []
YAML
  done)
netplan_file "$NETPLAN_DIR/80-router-vlan.yaml" vlans "$VLAN_YAML"

# a broken file stops here, before it touches the running network
netplan generate
netplan apply

##############################################################################
# Firewall / NAT

# interfaces of the external networks as an nftables set, e.g.
# "pblc1", "xtrn0.3010": iface for flat networks, XTRN_IF.<vlan> for vlan ones
EXT_IFS=$(jq -r --arg xtrn "$XTRN_IF" '
  [.external_network_conf[] | if .vlan then "\($xtrn).\(.vlan)" else .iface end]
  | map("\"\(.)\"") | join(", ")' "$ENV_JSON"
)

# management may reach the external networks
MGMT_RULE=""
if [ -n "$EXT_IFS" ]; then
  MGMT_RULE="iifname \"${MGMT_IF}\" oifname { ${EXT_IFS} } accept"
fi

# the external networks with nameservers: reach them
DNS_IFS=$(jq -r --arg xtrn "$XTRN_IF" '
  [.external_network_conf[] | select(.nameservers)
   | if .vlan then "\($xtrn).\(.vlan)" else .iface end]
  | map("\"\(.)\"") | join(", ")' "$ENV_JSON"
)
DNS_SERVERS=$(jq -r '[.external_network_conf[].nameservers // [] | .[]] | unique | join(", ")' "$ENV_JSON")
DNS_RULE=""
DNS_NAT=""
if [ -n "$DNS_SERVERS" ]; then
  DNS_RULE="iifname { ${DNS_IFS} } ip daddr { ${DNS_SERVERS} } meta l4proto { tcp, udp } th dport 53 accept"
  DNS_NAT="ip daddr { ${DNS_SERVERS} } meta l4proto { tcp, udp } th dport 53 masquerade"
fi

cat > /etc/nftables.conf <<NFT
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
        # the external networks reach their nameservers (DNS only)
        ${DNS_RULE}
    }
    chain output {
        type filter hook output priority filter;
    }
}

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat;
        oifname "${WAN_IF}" masquerade
        ${DNS_NAT}
    }
}
NFT

nft -c -f /etc/nftables.conf
systemctl enable  nftables
systemctl restart nftables
