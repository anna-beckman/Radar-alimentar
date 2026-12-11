"""Utilitários de rede, detecção de Hotspot (Windows e Linux) e catálogo de ambientes."""

from __future__ import annotations

import ipaddress
import json
import os
import platform
import re
import socket
import subprocess
from pathlib import Path
from typing import Any, Dict, List

DEFAULT_ENVIRONMENTS = [
    {"nome": "Hortifrutis / Frutarias", "tipo": "saudavel", "questionario": False},
    {"nome": "Açougues", "tipo": "saudavel", "questionario": False},
    {"nome": "Peixarias", "tipo": "saudavel", "questionario": False},
    {"nome": "Feira livre", "tipo": "saudavel", "questionario": False},
    {"nome": "Mercados / Supermercados", "tipo": "misto", "questionario": False},
    {"nome": "Padarias", "tipo": "misto", "questionario": False},
    {"nome": "Restaurantes", "tipo": "misto", "questionario": False},
    {"nome": "Lanchonetes", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Bares", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Distribuidoras de bebidas", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Açaíterias", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Sorveterias", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Lojas de doces", "tipo": "nao_saudavel", "questionario": False},
    {"nome": "Quadras Poliesportivas / Ginásio", "tipo": "saudavel", "questionario": True},
    {"nome": "Praça", "tipo": "saudavel", "questionario": True},
    {"nome": "CRAS", "tipo": "saudavel", "questionario": True},
]


def load_environments_catalog(base_dir: Path) -> List[Dict[str, Any]]:
    candidates = [
        base_dir.parent / "radaralimentar" / "assets" / "data" / "ambientes.json",
        base_dir / "ambientes.json",
    ]
    for path in candidates:
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(data, list) and data:
                    return data
            except Exception:
                pass
    return DEFAULT_ENVIRONMENTS


def _is_usable_ipv4(ip_str: str) -> bool:
    try:
        ip = ipaddress.IPv4Address(ip_str)
    except ValueError:
        return False
    return not ip.is_loopback and not ip.is_link_local and not ip.is_unspecified


def _ip_priority(ip_str: str) -> int:
    # Hotspot nativo do Windows (ICS) usa 192.168.137.1; Linux NetworkManager usa 10.42.0.1
    if ip_str.startswith("192.168.137."):
        return 0
    if ip_str.startswith("10.42."):
        return 1
    if ip_str.startswith("192.168."):
        return 2
    if ip_str.startswith("10."):
        return 3
    if ip_str.startswith("172."):
        return 4
    return 5


def discover_local_ips() -> List[Dict[str, str]]:
    found: List[str] = []

    def add(ip: str) -> None:
        if _is_usable_ipv4(ip) and ip not in found:
            found.append(ip)

    # 1. Socket UDP sem tráfego real para descobrir interface principal
    for target in ("192.168.137.254", "10.42.0.254", "192.168.1.1", "8.8.8.8"):
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.connect((target, 80))
                add(s.getsockname()[0])
        except OSError:
            pass

    # 2. Comandos do sistema (Windows ipconfig / Linux ip addr)
    system = platform.system()
    if system == "Windows":
        try:
            out = subprocess.check_output(
                ["ipconfig"], text=True, errors="ignore", timeout=3
            )
            for match in re.findall(r"IPv4[^:]*:\s*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)", out):
                add(match)
        except Exception:
            pass
    else:
        try:
            out = subprocess.check_output(
                ["ip", "-4", "-o", "addr", "show"], text=True, errors="ignore", timeout=3
            )
            for match in re.findall(r"inet\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/", out):
                add(match)
        except Exception:
            pass

    # 3. Hostname lookup
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            add(info[4][0])
    except OSError:
        pass

    found.sort(key=_ip_priority)

    entries: List[Dict[str, str]] = []
    for ip in found:
        if ip.startswith("192.168.137."):
            label = f"{ip} (Hotspot Windows)"
        elif ip.startswith("10.42."):
            label = f"{ip} (Hotspot Linux)"
        else:
            label = f"{ip} (Rede Wi-Fi / Local)"
        entries.append({"ip": ip, "label": label})

    if not entries:
        entries.append({"ip": "127.0.0.1", "label": "127.0.0.1 (Local - ligue o Hotspot/Wi-Fi)"})
    return entries


def open_hotspot_settings() -> Dict[str, Any]:
    """Abre as configurações de Hotspot do Windows ou Linux (ou tenta ativar no Windows 10/11)."""
    system = platform.system()
    if system == "Windows":
        # Tenta ativar via WinRT (sem precisar de admin no Windows 10/11) e também abre Configurações
        ps_script = (
            "$ErrorActionPreference='SilentlyContinue';"
            "$profile=[Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime]::GetInternetConnectionProfile();"
            "if($profile){"
            "$mgr=[Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager,Windows.Networking.NetworkOperators,ContentType=WindowsRuntime]::CreateFromConnectionProfile($profile);"
            "if($mgr -and $mgr.TetheringOperationalState -ne 'On'){$mgr.StartTetheringAsync()|Out-Null}"
            "}"
        )
        try:
            subprocess.Popen(
                ["powershell", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps_script],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            pass
        try:
            os.startfile("ms-settings:network-mobilehotspot")  # type: ignore[attr-defined]
            return {
                "ok": True,
                "message": "Configurações de Hotspot Móvel do Windows abertas. Ative o Hotspot e clique em 'Atualizar IP'.",
            }
        except Exception as exc:
            return {
                "ok": False,
                "message": f"Abra manualmente: Configurações → Rede e Internet → Hotspot móvel ({exc})",
            }

    if system == "Linux":
        # Tenta abrir o painel Wi-Fi do GNOME/KDE para ligar o Hotspot
        for cmd in (
            ["gnome-control-center", "wifi"],
            ["kcmshell6", "kcm_networkmanagement"],
            ["nm-connection-editor"],
        ):
            try:
                subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                return {
                    "ok": True,
                    "message": "Painel de rede aberto. Ative o Ponto de Acesso (Hotspot) e clique em 'Atualizar IP'.",
                }
            except FileNotFoundError:
                continue
        return {
            "ok": False,
            "message": "Ative o Hotspot nas configurações de Wi-Fi do sistema (ou via: nmcli device wifi hotspot) e clique em 'Atualizar IP'.",
        }

    return {
        "ok": False,
        "message": "Ative o Compartilhamento de Internet / Hotspot nas configurações do sistema e clique em 'Atualizar IP'.",
    }
