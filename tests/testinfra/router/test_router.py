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
    xtrn0.<vlan> for vlan networks, iface for flat ones."""
    env  = json.loads(host.file("/etc/env.json").content_string)
    nets = env.get("external_network_conf") or {}
    for net in nets.values():
        if not net.get("addr") or not net.get("gateway"):
            continue
        cidr = ipaddress.ip_network(net["addr"])
        yield external_iface(net), f'{net["gateway"]}/{cidr.prefixlen}'


def external_iface(net):
    """xtrn0.<vlan> for vlan networks, iface for flat ones."""
    if net.get("vlan"):
        return f'{net.get("iface", XTRN_IF)}.{net["vlan"]}'
    return net.get("iface", "")


def test_mgmt_gateway(host):
    # the router holds the first host (.1) of the management network
    env  = json.loads(host.file("/etc/env.json").content_string)
    net  = ipaddress.ip_interface(env["netconf"][MGMT_IF]["ip"]).network
    addr = f"{next(net.hosts())}/{net.prefixlen}"
    cmd  = host.run(f"ip -br addr show dev {MGMT_IF}")
    assert cmd.rc == 0, f"{MGMT_IF} missing: {cmd.stderr}"
    assert addr in cmd.stdout.split(), f"{MGMT_IF}: {cmd.stdout!r}, expected {addr}"


def test_external_gateways(host):
    # no external_network_conf in /etc/env.json: nothing to check
    for iface, addr in external_gateways(host):
        cmd = host.run(f"ip -br addr show dev {iface}")
        assert cmd.rc == 0, f"{iface} missing: {cmd.stderr}"
        assert addr in cmd.stdout.split(), f"{iface}: {cmd.stdout!r}, expected {addr}"


def external_nameservers(host):
    """Nameserver and the interfaces of the external networks that may reach
    it, from nameservers: of external_network_conf."""
    env  = json.loads(host.file("/etc/env.json").content_string)
    nets = env.get("external_network_conf") or {}
    dns  = {}
    for net in nets.values():
        if not net.get("addr") or not net.get("gateway"):
            continue
        for server in net.get("nameservers") or []:
            dns.setdefault(server, set()).add(external_iface(net))
    return dns


def test_forward_external_to_nameservers(host, ruleset):
    # DNS only, from the external networks to their nameservers, NATed
    for server, ifaces in external_nameservers(host).items():
        # nft prints a set with one element without braces
        rules = [line for line in ruleset.splitlines()
                 if "ip daddr" in line and server in line and "dport 53" in line]
        fwd = [line for line in rules if line.strip().endswith("accept")]
        nat = [line for line in rules if line.strip().endswith("masquerade")]
        assert fwd, f"no forward rule to {server}:\n{ruleset}"
        assert nat, f"no masquerade rule to {server}:\n{ruleset}"
        for iface in ifaces:
            assert f'"{iface}"' in fwd[0], f"{iface} missing in {fwd[0]!r}"


def test_nameservers_reachable(host):
    # the router itself has a leg in the network of the nameserver, answers
    # go back over it and not over the default route of the DNS server
    for server in external_nameservers(host):
        cmd = host.run(f"ip -4 route get {server}")
        assert cmd.rc == 0, cmd.stderr
        assert f" dev {WAN_IF} " not in cmd.stdout, f"{server} via WAN: {cmd.stdout!r}"
        cmd = host.run(f"dig +short +time=2 +tries=1 @{server} dns.lab.nfgd.net")
        assert cmd.rc == 0 and cmd.stdout.strip(), f"{server}: {cmd.stdout!r} {cmd.stderr!r}"
