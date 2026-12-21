# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License
"""Sandbox profile: the VMs match server_conf of the lab, merged by
scripts/get-config from conf/env/.

The expected values are built the same way as in print-create-env-commands
and create-vm: VMID 1000 + id, name hostname.domain, cores and memory,
the additional disks from scsi1 on, one network card per network.

qm is slow, so it runs once per VM (qm config) and once for all (qm list),
the tests share the results.
"""
import pathlib
import re
import subprocess
import sys

import pytest
import yaml

NFGD_HOME = pathlib.Path(__file__).resolve().parents[3]
ID_START_FROM = 1000

ENV = yaml.safe_load(subprocess.check_output(
    [sys.executable, NFGD_HOME / "scripts" / "get-config", NFGD_HOME / "conf" / "env"]
))
# server_conf by hostname -> one entry per server with its hostname,
# e.g. {dns: {id: 10, ...}} -> [{hostname: dns, id: 10, ...}]
SERVERS = [{"hostname": hostname, **server} for hostname, server in ENV["server_conf"].items()]


# qm config of each VM, e.g. {1010: {"cores": "2", ...}}, filled on first use
VM_CONFIGS = {}


@pytest.fixture(scope="module")
def vm_status(host):
    """status of all VMs from one qm list, e.g.
    " 1010 dns.lab.nfgd.net running 2048 16.00 1234" -> {1010: "running"}"""
    lines = host.check_output("qm list").splitlines()[1:]
    return {int(line.split()[0]): line.split()[2] for line in lines}


@pytest.fixture
def vm_config(host, server):
    """qm config as a dict, e.g. "cores: 2" -> {"cores": "2"}"""
    vmid = ID_START_FROM + server["id"]
    if vmid not in VM_CONFIGS:
        cmd = host.run(f"qm config {vmid}")
        assert cmd.rc == 0, f"VM {vmid} ({server['hostname']}): {cmd.stderr}"
        VM_CONFIGS[vmid] = dict(
            line.split(": ", 1) for line in cmd.stdout.splitlines() if ": " in line
        )
    return VM_CONFIGS[vmid]


@pytest.mark.parametrize("server", SERVERS, ids=lambda s: s["hostname"])
def test_vm_running(vm_status, server):
    vmid = ID_START_FROM + server["id"]
    assert vm_status.get(vmid) == "running", f"VM {vmid}: {vm_status.get(vmid, 'missing')}"


@pytest.mark.parametrize("server", SERVERS, ids=lambda s: s["hostname"])
def test_vm_name(vm_config, server):
    assert vm_config["name"] == f"{server['hostname']}.{server['domain']}"


@pytest.mark.parametrize("server", SERVERS, ids=lambda s: s["hostname"])
def test_vm_cpu_ram(vm_config, server):
    assert int(vm_config["cores"]) == server.get("cpu", 1)
    assert int(vm_config["memory"]) == server.get("ram", 2048)


@pytest.mark.parametrize("server", SERVERS, ids=lambda s: s["hostname"])
def test_vm_disks(vm_config, server):
    # env.yaml: only the size, e.g. "8:ext4:/var/lib/docker" -> 8
    expected = [int(str(d).split(":")[0]) for d in server.get("disks") or []]

    # qm config: scsi1 and up, e.g. "local:1003/vm-1003-disk-1.qcow2,size=8G" -> 8
    slots = sorted(int(k[4:]) for k in vm_config if re.fullmatch(r"scsi[1-9][0-9]*", k))
    sizes = [int(re.search(r"size=(\d+)G", vm_config[f"scsi{n}"]).group(1)) for n in slots]

    assert sizes == expected


@pytest.mark.parametrize("server", SERVERS, ids=lambda s: s["hostname"])
def test_vm_networks(vm_config, server):
    # env.yaml: mac from the position of the network in the sorted network_conf
    # and the id, bridge br<iface>, e.g. management, id 10 -> bc:24:11:99:02:0a brmgmt0
    networks = ENV["network_conf"]
    net_keys = sorted(networks)
    expected = {
        (f"bc:24:11:99:{net_keys.index(n):02x}:{server['id']:02x}", f"br{networks[n]['iface']}")
        for n in server.get("networks", [])
        if n in networks
    }

    # qm config: e.g. "net1: virtio=BC:24:11:99:02:0A,bridge=brmgmt0" -> (mac, bridge);
    # the card on vmbr0 comes from the template (eth0), not from env.yaml
    actual = set()
    for key, value in vm_config.items():
        if re.fullmatch(r"net\d+", key):
            fields = dict(f.split("=", 1) for f in value.split(","))
            if fields["bridge"] != "vmbr0":
                actual.add((fields["virtio"].lower(), fields["bridge"]))

    assert actual == expected
