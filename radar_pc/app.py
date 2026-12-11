"""Ponto de entrada do Radar Alimentar PC (Desktop Nativo Windows & Linux).

- Sobe o servidor HTTP local na rede (para receber do Android/iPhone via Hotspot ou USB).
- Abre a interface em janela desktop nativa:
  1. pywebview (Edge WebView2 no Windows / GTK no Linux), se instalado;
  2. Microsoft Edge / Chrome / Chromium em App Mode (--app=...), janela limpa sem barra de endereço;
  3. Navegador padrão como fallback.
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import socket
import subprocess
import sys
import threading
import time
import webbrowser
from pathlib import Path
from typing import Optional

from database import RadarDatabase
from network_helper import discover_local_ips
from server import RadarAppServer


def resolve_base_dir() -> Path:
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        return Path(sys._MEIPASS)  # type: ignore[attr-defined]
    return Path(__file__).resolve().parent


def resolve_data_dir() -> Path:
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent / "dados"
    return Path(__file__).resolve().parent / "dados"


def find_free_port(preferred: int = 8080) -> int:
    for port in (preferred, 8081, 8088, 8765, 0):
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind(("0.0.0.0", port))
                return s.getsockname()[1]
        except OSError:
            continue
    return preferred


def _find_app_mode_browser() -> Optional[str]:
    system = platform.system()
    if system == "Windows":
        program_files = [
            os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)"),
            os.environ.get("ProgramFiles", r"C:\Program Files"),
            os.environ.get("LOCALAPPDATA", ""),
        ]
        rel_paths = [
            r"Microsoft\Edge\Application\msedge.exe",
            r"Google\Chrome\Application\chrome.exe",
            r"BraveSoftware\Brave-Browser\Application\brave.exe",
        ]
        for base in program_files:
            if not base:
                continue
            for rel in rel_paths:
                cand = Path(base) / rel
                if cand.is_file():
                    return str(cand)
        for name in ("msedge", "chrome"):
            found = shutil.which(name)
            if found:
                return found
        return None

    # Linux / macOS
    for cmd in (
        "google-chrome",
        "google-chrome-stable",
        "chromium",
        "chromium-browser",
        "microsoft-edge",
        "brave-browser",
    ):
        found = shutil.which(cmd)
        if found:
            return found
    return None


def launch_desktop_window(url: str, data_dir: Path, force_browser: bool = False) -> Optional[subprocess.Popen]:
    # 1. Tenta pywebview (janela 100% nativa WebView2 no Windows / WebKit no Linux)
    if not force_browser:
        try:
            import webview  # type: ignore

            webview.create_window(
                "Radar Alimentar PC — CAISANMapper",
                url,
                width=1280,
                height=820,
                min_size=(900, 620),
            )
            webview.start()
            return None
        except Exception:
            pass

    # 2. Tenta abrir em App Mode (janela limpa sem barra de abas/endereço, igual app nativo!)
    if not force_browser:
        browser_exe = _find_app_mode_browser()
        if browser_exe:
            profile_dir = data_dir / "desktop_profile"
            profile_dir.mkdir(parents=True, exist_ok=True)
            cmd = [
                browser_exe,
                f"--app={url}",
                "--window-size=1280,840",
                f"--user-data-dir={profile_dir}",
            ]
            try:
                return subprocess.Popen(
                    cmd,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except Exception:
                pass

    # 3. Fallback: navegador padrão
    webbrowser.open(url)
    return None


def main() -> None:
    parser = argparse.ArgumentParser(description="Radar Alimentar PC (Desktop & Hotspot Receiver)")
    parser.add_argument("--port", type=int, default=8080, help="Porta HTTP local (padrão: 8080)")
    parser.add_argument(
        "--browser",
        action="store_true",
        help="Abrir no navegador padrão em vez de janela desktop standalone",
    )
    parser.add_argument(
        "--headless",
        action="store_true",
        help="Rodar apenas o servidor sem abrir janela",
    )
    args = parser.parse_args()

    base_dir = resolve_base_dir()
    data_dir = resolve_data_dir()
    db_path = data_dir / "radar_pc.db"

    port = find_free_port(args.port)
    db = RadarDatabase(db_path)
    httpd = RadarAppServer(("0.0.0.0", port), db=db, base_dir=base_dir)

    server_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    server_thread.start()

    local_url = f"http://127.0.0.1:{port}/"
    ips = discover_local_ips()
    print("=" * 64)
    print("  Radar Alimentar PC — CAISANMapper")
    print(f"  Painel no PC:       {local_url}")
    print(f"  Envio pelo celular: http://{ips[0]['ip']}:{port}/enviar")
    print(f"  Banco de dados:     {db_path}")
    print("  Pressione Ctrl+C para encerrar.")
    print("=" * 64)

    try:
        if args.headless:
            while True:
                time.sleep(1)
        else:
            proc = launch_desktop_window(local_url, data_dir, force_browser=args.browser)
            if proc is not None:
                # Mantém o servidor vivo enquanto a janela desktop estiver aberta
                proc.wait()
            else:
                # Se usou navegador padrão (sem processo acoplado) ou pywebview encerrou:
                if args.browser:
                    while True:
                        time.sleep(1)
    except KeyboardInterrupt:
        pass
    finally:
        httpd.shutdown()
        httpd.server_close()
        db.close()


if __name__ == "__main__":
    main()
