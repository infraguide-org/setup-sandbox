#!/usr/bin/env bash
# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License

set -e

# Routes to the external networks (floating IPs) via the router, it holds the
# first host (.1) of the management network. external_network_conf comes from
# create-vm through /etc/env.json (env: of the server in server_conf), without
# it nothing changes. Called by the deployment / manager script of a lab.
MGMT_IF="mgmt0"
NETPLAN_ROUTES="/etc/netplan/80-lab-external-routes.yaml"

python3 - "$MGMT_IF" "$NETPLAN_ROUTES" <<'PY'
import ipaddress, json, os, sys, yaml

mgmt_if, netplan_routes = sys.argv[1:3]
env    = json.load(open("/etc/env.json"))
nets   = env.get("external_network_conf") or {}
own    = (env.get("netconf") or {}).get(mgmt_if, {}).get("ip")
rename = yaml.safe_load(open("/etc/netplan/70-lab-rename-ifaces.yaml"))
# netplan id (eth1, ...) of the renamed management interface
ids    = {v["set-name"]: k for k, v in rename["network"]["ethernets"].items()}

if not nets:
    sys.exit(0)
if not own or mgmt_if not in ids:
    sys.exit(f"{mgmt_if}: no address or not an interface of this VM")

via    = str(next(ipaddress.ip_interface(own).network.hosts()))
# the same networks as router.sh, only those with addr and gateway
routes = [{"to": str(ipaddress.ip_network(net["addr"])), "via": via}
          for net in nets.values() if net.get("addr") and net.get("gateway")]
if not routes:
    sys.exit(0)

network = {"version": 2, "ethernets": {ids[mgmt_if]: {"routes": routes}}}
with open(netplan_routes, "w") as f:
    os.fchmod(f.fileno(), 0o600)
    yaml.safe_dump({"network": network}, f, sort_keys=False)
PY

if [ -f "$NETPLAN_ROUTES" ]; then
  netplan generate
  netplan apply
fi
