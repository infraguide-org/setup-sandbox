# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License
"""Sandbox profile, for the bare-metal host set up by deploy/scripts/install.sh.

Runs on the sandbox itself, as root, not via run-testinfra (the sandbox is
not in server_conf of env.yaml). The venv setup-sandbox is active after login:

  py.test --hosts=local:// -v /infraguide/setup-sandbox/tests/testinfra/sandbox
"""
import pytest

# the storage of the VM disks (STORAGE="local" in scripts/create-vm)
VM_STORAGE_PATH = "/var/lib/vz"
MIN_FREE_BYTES = 10**12  # 1 TB

DOWNLOAD_PORT = 8443


def test_free_space(host):
    # e.g. "     Avail\n1234567890123\n" -> 1234567890123
    out = host.check_output(f"df -B1 --output=avail {VM_STORAGE_PATH}")
    free = int(out.splitlines()[-1])
    assert free >= MIN_FREE_BYTES, f"{VM_STORAGE_PATH}: {free / 10**12:.2f} TB free"


@pytest.mark.parametrize("name", ["pve-cluster", "pvedaemon", "pveproxy", "pvestatd"])
def test_proxmox_service_running(host, name):
    service = host.service(name)
    assert service.is_running
    assert service.is_enabled


def test_proxmox_web_ui(host):
    assert host.socket("tcp://0.0.0.0:8006").is_listening or \
        host.socket("tcp://:::8006").is_listening


def test_qm_list(host):
    # e.g. "VMID NAME STATUS MEM(MB) BOOTDISK(GB) PID", or nothing without VMs
    cmd = host.run("qm list")
    assert cmd.rc == 0, cmd.stderr


def test_download_service_running(host):
    service = host.service("download")
    assert service.is_running


def test_download_service_https(host):
    # the root is hidden (404), the keypair below the token is not touched:
    # fetching it would make check-download.sh stop the service
    code = host.check_output(
        f"curl -sk -o /dev/null -w '%{{http_code}}' https://127.0.0.1:{DOWNLOAD_PORT}/"
    )
    assert code == "404", f"https://127.0.0.1:{DOWNLOAD_PORT}/ answered {code}"
