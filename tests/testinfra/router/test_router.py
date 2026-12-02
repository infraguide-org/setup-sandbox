# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License
"""Router profile, for the server set up by scripts/infra/router.sh."""
import ipaddress
import json

import pytest

WAN_IF  = "eth0"
MGMT_IF = "mgmt0"
XTRN_IF = "xtrn0"


@pytest.fixture(scope="module")
def ruleset(host):
    with host.sudo():
        return host.check_output("nft list ruleset")


def test_internet_reachable(host):
    # ifconfig.io answers with the public IP of the caller
    cmd = host.run("curl -sS --max-time 10 ifconfig.io")
    assert cmd.rc == 0, cmd.stderr
    try:
        ipaddress.ip_address(cmd.stdout.strip())
    except ValueError:
        pytest.fail(f"curl ifconfig.io: {cmd.stdout!r}")


def test_ip_forward(host):
    assert host.sysctl("net.ipv4.ip_forward") == 1


def test_nftables_active(host):
    nftables = host.service("nftables")
    assert nftables.is_enabled
    # oneshot unit, "active (exited)" once the ruleset is loaded
    assert host.run("systemctl is-active nftables").stdout.strip() == "active"


def test_nat_masquerade(ruleset):
    assert f'oifname "{WAN_IF}" masquerade' in ruleset, ruleset


def test_forward_to_wan(ruleset):
    assert "ct state established,related accept" in ruleset, ruleset
    assert f'oifname "{WAN_IF}" accept' in ruleset, ruleset


def test_forward_mgmt_to_external(host, ruleset):
    # the lab reaches the floating IPs, the external networks not the lab
    ifaces = {iface for iface, _ in external_gateways(host)}
    if not ifaces:
        return
    rules = [line for line in ruleset.splitlines()
             if f'iifname "{MGMT_IF}" oifname' in line and "accept" in line]
    assert rules, ruleset
    for iface in ifaces:
        assert f'"{iface}"' in rules[0], f"{iface} missing in {rules[0]!r}"


def external_gateways(host):
    """Interface and gateway of each external network with addr and gateway,
    xtrn0.<vlan> for vlan networks, iface for flat ones (netaddr of the router)."""
    env  = json.loads(host.file("/etc/env.json").content_string)
    nets = env.get("external_network_conf") or {}
    for net in nets.values():
        if not net.get("addr") or not net.get("gateway"):
            continue
        cidr = ipaddress.ip_network(net["addr"])
        if net.get("vlan"):
            iface = f'{net.get("iface", XTRN_IF)}.{net["vlan"]}'
        else:
            iface = net.get("iface", "")
        yield iface, f'{net["gateway"]}/{cidr.prefixlen}'


def test_first_host_gateways(host):
    # every interface with an own address also holds the first host (.1)
    env = json.loads(host.file("/etc/env.json").content_string)
    for iface, conf in (env.get("netconf") or {}).items():
        if not conf.get("ip"):
            continue
        net  = ipaddress.ip_interface(conf["ip"]).network
        addr = f"{next(net.hosts())}/{net.prefixlen}"
        cmd  = host.run(f"ip -br addr show dev {iface}")
        assert cmd.rc == 0, f"{iface} missing: {cmd.stderr}"
        assert addr in cmd.stdout.split(), f"{iface}: {cmd.stdout!r}, expected {addr}"


def test_external_gateways(host):
    # no external_network_conf in /etc/env.json: nothing to check
    for iface, addr in external_gateways(host):
        cmd = host.run(f"ip -br addr show dev {iface}")
        assert cmd.rc == 0, f"{iface} missing: {cmd.stderr}"
        assert addr in cmd.stdout.split(), f"{iface}: {cmd.stdout!r}, expected {addr}"
