from __future__ import annotations

import asyncio
import ipaddress
import logging
import platform
import shutil
import socket
import subprocess
from typing import Dict, List, Optional

from ..database import Database

logger = logging.getLogger(__name__)


class NetworkSetupService:
    """
    Manages Raspberry Pi 2 first-time setup wizard state and network configuration:
    - Detects Ethernet (eth0) & Wi-Fi (wlan0) status, IPv4, gateway, SSID, and DHCP/Static mode
    - Scans nearby Wi-Fi networks & connects via NetworkManager (`nmcli`)
    - Configures DHCP or Static IPv4 address / gateway / DNS safely
    - Checks Cloudflare Tunnel (`cloudflared`) systemd status
    - Gracefully runs in simulated mock mode on non-Linux / desktop environments
    """

    def __init__(self, db: Database, mock_mode: bool = False) -> None:
        self._db = db
        self._is_linux = platform.system().lower() == "linux"
        self._has_nmcli = self._is_linux and (shutil.which("nmcli") is not None)
        self._mock_mode = mock_mode or (not self._has_nmcli)

        # In-memory simulated network state for dev/testing off Raspberry Pi
        self._mock_interfaces: Dict[str, dict] = {
            "eth0": {
                "interface": "eth0",
                "type": "ethernet",
                "connected": True,
                "mode": "dhcp",
                "ip_cidr": "192.168.1.42/24",
                "gateway": "192.168.1.1",
                "dns": "1.1.1.1,8.8.8.8",
                "ssid": None,
            },
            "wlan0": {
                "interface": "wlan0",
                "type": "wifi",
                "connected": False,
                "mode": "dhcp",
                "ip_cidr": None,
                "gateway": None,
                "dns": None,
                "ssid": None,
            },
        }
        self._mock_wifi_list: List[dict] = [
            {"ssid": "FatherHome_WiFi", "signal": 88, "security": "WPA2", "active": False},
            {"ssid": "Home_5G_Mesh", "signal": 74, "security": "WPA2/WPA3", "active": False},
            {"ssid": "Guest_Network", "signal": 52, "security": "WPA2", "active": False},
        ]

    @property
    def is_mock(self) -> bool:
        return self._mock_mode

    def is_setup_completed(self) -> bool:
        return self._db.get_setting("setup_completed", "false") == "true"

    def set_setup_completed(self, completed: bool = True) -> bool:
        self._db.set_setting("setup_completed", "true" if completed else "false")
        self._db.add_event(
            category="system",
            action="setup_completed" if completed else "setup_reset",
            details=f"First-time setup wizard marked completed={completed}",
        )
        return completed

    def _run_cmd(self, cmd: List[str], use_sudo: bool = False, timeout: int = 20) -> subprocess.CompletedProcess[str]:
        full_cmd = (["sudo", "-n"] + cmd) if (use_sudo and shutil.which("sudo")) else cmd
        return subprocess.run(
            full_cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )

    def _check_cloudflared_status(self) -> str:
        if self._mock_mode:
            return "mock_ready"
        if not shutil.which("cloudflared"):
            return "not_installed"
        if shutil.which("systemctl"):
            res = self._run_cmd(["systemctl", "is-active", "cloudflared"], use_sudo=False, timeout=5)
            out = (res.stdout or "").strip()
            if out == "active":
                return "active"
            return out or "inactive"
        return "installed"

    def _check_internet(self) -> bool:
        if self._mock_mode:
            return any(iface["connected"] for iface in self._mock_interfaces.values())
        try:
            with socket.create_connection(("1.1.1.1", 443), timeout=2.0):
                return True
        except OSError:
            return False

    def _read_linux_interface(self, iface: str, iface_type: str) -> dict:
        info = {
            "interface": iface,
            "type": iface_type,
            "connected": False,
            "mode": "dhcp",
            "ip_cidr": None,
            "gateway": None,
            "dns": None,
            "ssid": None,
        }
        res = self._run_cmd(
            ["nmcli", "-t", "-f", "GENERAL.STATE,GENERAL.CONNECTION,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "device", "show", iface],
            timeout=8,
        )
        if res.returncode != 0:
            return info

        conn_name: Optional[str] = None
        dns_list: List[str] = []
        for line in res.stdout.splitlines():
            if ":" not in line:
                continue
            k, v = line.split(":", 1)
            k = k.strip()
            v = v.strip()
            if k == "GENERAL.STATE" and v.startswith("100"):
                info["connected"] = True
            elif k == "GENERAL.CONNECTION" and v and v != "--":
                conn_name = v
            elif k.startswith("IP4.ADDRESS") and v and not info["ip_cidr"]:
                info["ip_cidr"] = v
            elif k == "IP4.GATEWAY" and v and v != "--":
                info["gateway"] = v
            elif k.startswith("IP4.DNS") and v:
                dns_list.append(v)

        if dns_list:
            info["dns"] = ",".join(dns_list)
        if iface_type == "wifi" and conn_name:
            info["ssid"] = conn_name

        if conn_name:
            m_res = self._run_cmd(["nmcli", "-g", "ipv4.method", "connection", "show", conn_name], timeout=5)
            method = (m_res.stdout or "").strip().lower()
            info["mode"] = "static" if method == "manual" else "dhcp"

        return info

    async def get_status(self) -> dict:
        return await asyncio.to_thread(self._get_status_sync)

    def _get_status_sync(self) -> dict:
        if self._mock_mode:
            interfaces = list(self._mock_interfaces.values())
        else:
            interfaces = [
                self._read_linux_interface("eth0", "ethernet"),
                self._read_linux_interface("wlan0", "wifi"),
            ]

        return {
            "setup_completed": self.is_setup_completed(),
            "mock_mode": self._mock_mode,
            "hostname": socket.gethostname(),
            "internet_online": self._check_internet(),
            "cloudflared_status": self._check_cloudflared_status(),
            "interfaces": interfaces,
        }

    async def scan_wifi(self) -> List[dict]:
        return await asyncio.to_thread(self._scan_wifi_sync)

    def _scan_wifi_sync(self) -> List[dict]:
        if self._mock_mode:
            active_ssid = self._mock_interfaces["wlan0"].get("ssid")
            return [
                {**item, "active": item["ssid"] == active_ssid}
                for item in self._mock_wifi_list
            ]

        res = self._run_cmd(
            ["nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY,ACTIVE", "dev", "wifi", "list", "--rescan", "yes"],
            use_sudo=True,
            timeout=15,
        )
        if res.returncode != 0:
            # Fallback without sudo in case current user has NetworkManager permissions
            res = self._run_cmd(
                ["nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY,ACTIVE", "dev", "wifi", "list"],
                use_sudo=False,
                timeout=12,
            )

        by_ssid: Dict[str, dict] = {}
        for line in (res.stdout or "").splitlines():
            parts = line.split(":")
            if len(parts) < 4:
                continue
            ssid = parts[0].strip()
            if not ssid:
                continue
            try:
                signal = int(parts[1].strip() or "0")
            except ValueError:
                signal = 0
            security = parts[2].strip() or "OPEN"
            active = parts[3].strip().lower() == "yes"

            existing = by_ssid.get(ssid)
            if existing is None or signal > existing["signal"] or active:
                by_ssid[ssid] = {
                    "ssid": ssid,
                    "signal": signal,
                    "security": security,
                    "active": active,
                }

        return sorted(by_ssid.values(), key=lambda x: (x["active"], x["signal"]), reverse=True)

    async def connect_wifi(self, ssid: str, password: str = "") -> dict:
        clean_ssid = ssid.strip()
        if not clean_ssid:
            raise ValueError("Wi-Fi SSID cannot be empty")
        return await asyncio.to_thread(self._connect_wifi_sync, clean_ssid, password)

    def _connect_wifi_sync(self, ssid: str, password: str) -> dict:
        if self._mock_mode:
            self._mock_interfaces["wlan0"].update(
                {
                    "connected": True,
                    "ssid": ssid,
                    "mode": "dhcp",
                    "ip_cidr": "192.168.1.88/24",
                    "gateway": "192.168.1.1",
                    "dns": "1.1.1.1,8.8.8.8",
                }
            )
            self._db.add_event(
                category="system",
                action="wifi_connected",
                details=f"[MOCK] Connected wlan0 to Wi-Fi '{ssid}'",
            )
            return {"status": "connected", "ssid": ssid, "mock": True}

        cmd = ["nmcli", "dev", "wifi", "connect", ssid, "ifname", "wlan0"]
        if password:
            cmd.extend(["password", password])
        res = self._run_cmd(cmd, use_sudo=True, timeout=25)
        if res.returncode != 0:
            err = (res.stderr or res.stdout or "Failed to connect to Wi-Fi").strip()
            raise RuntimeError(err)

        self._db.add_event(
            category="system",
            action="wifi_connected",
            details=f"Connected wlan0 to Wi-Fi '{ssid}'",
        )
        return {"status": "connected", "ssid": ssid, "mock": False}

    async def configure_ip(
        self,
        interface: str,
        mode: str,
        ip_cidr: Optional[str] = None,
        gateway: Optional[str] = None,
        dns: Optional[str] = None,
    ) -> dict:
        iface = interface.strip().lower()
        if iface not in ("eth0", "wlan0"):
            raise ValueError("Interface must be 'eth0' or 'wlan0'")
        mode_norm = mode.strip().lower()
        if mode_norm not in ("dhcp", "static"):
            raise ValueError("Mode must be 'dhcp' or 'static'")

        clean_dns = ""
        if mode_norm == "static":
            if not ip_cidr or "/" not in ip_cidr:
                raise ValueError("Static IP must include prefix length, e.g. 192.168.1.50/24")
            # Validate IPv4 interface and gateway using stdlib ipaddress
            ipaddress.IPv4Interface(ip_cidr.strip())
            if not gateway:
                raise ValueError("Gateway IP is required for static mode")
            ipaddress.IPv4Address(gateway.strip())
            if dns and dns.strip():
                dns_parts = [d.strip() for d in dns.replace(" ", ",").split(",") if d.strip()]
                for d in dns_parts:
                    ipaddress.IPv4Address(d)
                clean_dns = ",".join(dns_parts)
            else:
                clean_dns = "1.1.1.1,8.8.8.8"

        return await asyncio.to_thread(
            self._configure_ip_sync,
            iface,
            mode_norm,
            ip_cidr.strip() if ip_cidr else None,
            gateway.strip() if gateway else None,
            clean_dns or None,
        )

    def _configure_ip_sync(
        self,
        iface: str,
        mode: str,
        ip_cidr: Optional[str],
        gateway: Optional[str],
        dns: Optional[str],
    ) -> dict:
        if self._mock_mode:
            target = self._mock_interfaces[iface]
            target["mode"] = mode
            target["connected"] = True
            if mode == "static":
                target["ip_cidr"] = ip_cidr
                target["gateway"] = gateway
                target["dns"] = dns
            else:
                target["ip_cidr"] = "192.168.1.42/24" if iface == "eth0" else "192.168.1.88/24"
                target["gateway"] = "192.168.1.1"
                target["dns"] = "1.1.1.1,8.8.8.8"
            self._db.add_event(
                category="system",
                action="ip_configured",
                details=f"[MOCK] Set {iface} to {mode.upper()} ({target['ip_cidr']})",
            )
            return {"status": "applied", "interface": iface, "mode": mode, "mock": True}

        # Find active NetworkManager connection profile for this interface
        conn_res = self._run_cmd(["nmcli", "-g", "GENERAL.CONNECTION", "device", "show", iface], timeout=8)
        conn_name = (conn_res.stdout or "").strip()
        if not conn_name or conn_name == "--":
            raise RuntimeError(
                f"No active NetworkManager profile found on {iface}. Connect cable or Wi-Fi first."
            )

        if mode == "dhcp":
            mod = self._run_cmd(
                [
                    "nmcli",
                    "connection",
                    "modify",
                    conn_name,
                    "ipv4.method",
                    "auto",
                    "ipv4.addresses",
                    "",
                    "ipv4.gateway",
                    "",
                    "ipv4.dns",
                    "",
                ],
                use_sudo=True,
                timeout=15,
            )
        else:
            mod = self._run_cmd(
                [
                    "nmcli",
                    "connection",
                    "modify",
                    conn_name,
                    "ipv4.method",
                    "manual",
                    "ipv4.addresses",
                    ip_cidr or "",
                    "ipv4.gateway",
                    gateway or "",
                    "ipv4.dns",
                    dns or "1.1.1.1,8.8.8.8",
                ],
                use_sudo=True,
                timeout=15,
            )

        if mod.returncode != 0:
            raise RuntimeError((mod.stderr or mod.stdout or "Failed updating IP config").strip())

        up = self._run_cmd(["nmcli", "connection", "up", conn_name], use_sudo=True, timeout=20)
        if up.returncode != 0:
            raise RuntimeError((up.stderr or up.stdout or "Failed reactivating connection").strip())

        self._db.add_event(
            category="system",
            action="ip_configured",
            details=f"Set {iface} ({conn_name}) to {mode.upper()} ({ip_cidr or 'auto'})",
        )
        return {"status": "applied", "interface": iface, "mode": mode, "mock": False}
