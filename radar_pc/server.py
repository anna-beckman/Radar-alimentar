"""Servidor HTTP multi-thread do Radar Alimentar PC.

Atende simultaneamente:
- Dashboard Desktop (http://127.0.0.1:<porta>/)
- Página de envio para celular Android/iPhone via Hotspot (http://<IP>:<porta>/enviar)
- API REST (importação, CRUD, Undo/Redo, QR Code SVG, Hotspot e exportação)
"""

from __future__ import annotations

import json
import platform
import time
from datetime import datetime
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Optional
from urllib.parse import parse_qs, unquote, urlparse

from database import RadarDatabase
from exporter import (
    build_full_json,
    build_geojson,
    build_notes_csv,
    build_pins_csv,
    build_questionnaires_csv,
    build_tracks_csv,
    build_zip_bundle,
)
from importer import parse_json_payload, parse_uploaded_bytes
from network_helper import (
    discover_local_ips,
    load_environments_catalog,
    open_hotspot_settings,
)
from qr_svg import generate_qr_svg

MIME_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".svg": "image/svg+xml; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".png": "image/png",
    ".ico": "image/x-icon",
}


class RadarAppServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        db: RadarDatabase,
        base_dir: Path,
    ) -> None:
        self.db = db
        self.base_dir = base_dir
        self.web_dir = base_dir / "web"
        self.environments_catalog = load_environments_catalog(base_dir)
        self.last_mutation_ts = time.time()
        super().__init__(server_address, RadarRequestHandler)

    def mark_mutated(self) -> None:
        self.last_mutation_ts = time.time()


class RadarRequestHandler(BaseHTTPRequestHandler):
    server: RadarAppServer

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        # Mantém console limpo (especialmente importante em modo desktop nativo)
        return

    def _send_bytes(
        self,
        data: bytes,
        content_type: str,
        status: int = HTTPStatus.OK,
        extra_headers: Optional[Dict[str, str]] = None,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _send_json(self, obj: Any, status: int = HTTPStatus.OK) -> None:
        raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self._send_bytes(raw, "application/json; charset=utf-8", status=status)

    def _read_body(self, max_bytes: int = 120 * 1024 * 1024) -> bytes:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length < 0 or length > max_bytes:
            raise ValueError("Arquivo excede o limite máximo permitido (120 MB).")
        return self.rfile.read(length) if length > 0 else b""

    def _read_json_body(self) -> Any:
        raw = self._read_body()
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8-sig"))

    def _serve_web_file(self, rel_path: str) -> None:
        target = (self.server.web_dir / rel_path).resolve()
        if not str(target).startswith(str(self.server.web_dir.resolve())) or not target.is_file():
            self._send_json({"error": "Arquivo não encontrado."}, HTTPStatus.NOT_FOUND)
            return
        mime = MIME_TYPES.get(target.suffix.lower(), "application/octet-stream")
        self._send_bytes(target.read_bytes(), mime)

    def _query_filters(self, qs: Dict[str, list[str]]) -> Dict[str, Any]:
        batch_raw = (qs.get("batch_id") or [""])[0].strip()
        batch_id = int(batch_raw) if batch_raw.isdigit() else None
        return {
            "search": (qs.get("search") or [""])[0],
            "type_code": (qs.get("type_code") or [""])[0],
            "block": (qs.get("block") or [""])[0],
            "environment": (qs.get("environment") or [""])[0],
            "batch_id": batch_id,
        }

    # ---------- GET ----------

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)

        try:
            if path in ("/", "/index.html"):
                self._serve_web_file("dashboard.html")
                return
            if path in ("/enviar", "/mobile", "/upload"):
                self._serve_web_file("mobile_upload.html")
                return
            if path.startswith("/static/"):
                self._serve_web_file(path[len("/static/") :])
                return

            if path == "/api/network":
                port = self.server.server_address[1]
                ips = discover_local_ips()
                self._send_json(
                    {
                        "port": port,
                        "platform": platform.system(),
                        "ips": ips,
                        "primary_ip": ips[0]["ip"],
                        "upload_url": f"http://{ips[0]['ip']}:{port}/enviar",
                        "last_mutation_ts": self.server.last_mutation_ts,
                    }
                )
                return

            if path == "/api/qr.svg":
                port = self.server.server_address[1]
                ip = (qs.get("ip") or [""])[0].strip()
                if not ip:
                    ip = discover_local_ips()[0]["ip"]
                url = f"http://{ip}:{port}/enviar"
                svg = generate_qr_svg(url, module_size=7, border=3).encode("utf-8")
                self._send_bytes(svg, "image/svg+xml; charset=utf-8")
                return

            if path == "/api/ping":
                self._send_json(
                    {
                        "ok": True,
                        "last_mutation_ts": self.server.last_mutation_ts,
                    }
                )
                return

            if path == "/api/state":
                filters = self._query_filters(qs)
                state = self.server.db.get_full_state(**filters)
                state["catalog_environments"] = self.server.environments_catalog
                state["last_mutation_ts"] = self.server.last_mutation_ts
                self._send_json(state)
                return

            if path == "/api/history":
                self._send_json(self.server.db.get_history_status())
                return

            if path.startswith("/api/export/"):
                fmt = path[len("/api/export/") :].strip().lower()
                filters = self._query_filters(qs)
                state = self.server.db.get_full_state(**filters)
                stamp = datetime.now().strftime("%Y%m%d_%H%M%S")

                exports = {
                    "zip": (
                        build_zip_bundle(state),
                        "application/zip",
                        f"radar_alimentar_pc_{stamp}.zip",
                    ),
                    "json": (
                        build_full_json(state),
                        "application/json; charset=utf-8",
                        f"radar_alimentar_completo_{stamp}.json",
                    ),
                    "geojson": (
                        build_geojson(state),
                        "application/geo+json; charset=utf-8",
                        f"radar_alimentar_mapa_{stamp}.geojson",
                    ),
                    "pins.csv": (
                        build_pins_csv(state),
                        "text/csv; charset=utf-8",
                        f"estabelecimentos_pins_{stamp}.csv",
                    ),
                    "questionarios.csv": (
                        build_questionnaires_csv(state),
                        "text/csv; charset=utf-8",
                        f"questionarios_planilha_{stamp}.csv",
                    ),
                    "notas.csv": (
                        build_notes_csv(state),
                        "text/csv; charset=utf-8",
                        f"notas_campo_{stamp}.csv",
                    ),
                    "trajetos.csv": (
                        build_tracks_csv(state),
                        "text/csv; charset=utf-8",
                        f"caminhos_percorridos_{stamp}.csv",
                    ),
                }
                if fmt not in exports:
                    self._send_json({"error": "Formato de exportação inválido."}, HTTPStatus.BAD_REQUEST)
                    return
                content, mime, fname = exports[fmt]
                self._send_bytes(
                    content,
                    mime,
                    extra_headers={
                        "Content-Disposition": f'attachment; filename="{fname}"',
                    },
                )
                return

            self._send_json({"error": "Rota não encontrada."}, HTTPStatus.NOT_FOUND)
        except Exception as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.INTERNAL_SERVER_ERROR)

    # ---------- POST ----------

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)

        try:
            if path == "/api/hotspot/open":
                self._send_json(open_hotspot_settings())
                return

            if path == "/api/import-json":
                body = self._read_json_body()
                if isinstance(body, dict) and "raw_json" in body:
                    raw_text = str(body.get("raw_json") or "").strip()
                    if not raw_text:
                        self._send_json({"error": "Cole o JSON antes de enviar."}, HTTPStatus.BAD_REQUEST)
                        return
                    payload = json.loads(raw_text)
                    label = str(body.get("label") or "").strip()
                    source = str(body.get("source") or "wifi_json").strip()
                else:
                    payload = body
                    label = (qs.get("label") or [""])[0].strip()
                    source = (qs.get("source") or ["wifi_json"])[0].strip()

                pins, notes, tracks = parse_json_payload(payload)
                if not pins and not notes and not tracks:
                    self._send_json(
                        {
                            "error": "Nenhum dado reconhecido no JSON. Use 'Copiar JSON Completo' no app Radar Alimentar."
                        },
                        HTTPStatus.BAD_REQUEST,
                    )
                    return

                res = self.server.db.import_bundle(
                    pins=pins,
                    notes=notes,
                    track_points=tracks,
                    label=label,
                    source=source,
                    file_name="json_colado.json",
                )
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            if path == "/api/upload-file":
                raw = self._read_body()
                if not raw:
                    self._send_json({"error": "Arquivo vazio."}, HTTPStatus.BAD_REQUEST)
                    return
                file_name = unquote((qs.get("filename") or ["arquivo.zip"])[0]).strip()
                label = unquote((qs.get("label") or [""])[0]).strip()
                source = unquote((qs.get("source") or ["upload_file"])[0]).strip()

                pins, notes, tracks = parse_uploaded_bytes(raw, file_name=file_name)
                if not pins and not notes and not tracks:
                    self._send_json(
                        {
                            "error": f"Nenhum registro reconhecido em '{file_name}'. Envie um .ZIP, .JSON, .GeoJSON ou .CSV exportado pelo app."
                        },
                        HTTPStatus.BAD_REQUEST,
                    )
                    return

                res = self.server.db.import_bundle(
                    pins=pins,
                    notes=notes,
                    track_points=tracks,
                    label=label,
                    source=source,
                    file_name=file_name,
                )
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            if path == "/api/undo":
                res = self.server.db.undo()
                if res.get("ok"):
                    self.server.mark_mutated()
                self._send_json(res)
                return

            if path == "/api/redo":
                res = self.server.db.redo()
                if res.get("ok"):
                    self.server.mark_mutated()
                self._send_json(res)
                return

            if path == "/api/pins":
                body = self._read_json_body()
                res = self.server.db.create_pin(body)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res}, HTTPStatus.CREATED)
                return

            if path == "/api/notes":
                body = self._read_json_body()
                res = self.server.db.create_note(body)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res}, HTTPStatus.CREATED)
                return

            self._send_json({"error": "Rota não encontrada."}, HTTPStatus.NOT_FOUND)
        except json.JSONDecodeError as exc:
            self._send_json(
                {"error": f"JSON inválido: {exc.msg} (linha {exc.lineno})"},
                HTTPStatus.BAD_REQUEST,
            )
        except (ValueError, KeyError) as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.BAD_REQUEST)
        except Exception as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.INTERNAL_SERVER_ERROR)

    # ---------- PUT ----------

    def do_PUT(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path

        try:
            if path.startswith("/api/pins/"):
                pin_id = int(path[len("/api/pins/") :])
                body = self._read_json_body()
                res = self.server.db.update_pin(pin_id, body)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            if path.startswith("/api/notes/"):
                note_id = int(path[len("/api/notes/") :])
                body = self._read_json_body()
                res = self.server.db.update_note(note_id, body)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            self._send_json({"error": "Rota não encontrada."}, HTTPStatus.NOT_FOUND)
        except (ValueError, KeyError) as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.BAD_REQUEST)
        except Exception as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.INTERNAL_SERVER_ERROR)

    # ---------- DELETE ----------

    def do_DELETE(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path

        try:
            if path.startswith("/api/pins/"):
                pin_id = int(path[len("/api/pins/") :])
                res = self.server.db.delete_pin(pin_id)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            if path.startswith("/api/notes/"):
                note_id = int(path[len("/api/notes/") :])
                res = self.server.db.delete_note(note_id)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            if path.startswith("/api/batches/"):
                batch_id = int(path[len("/api/batches/") :])
                res = self.server.db.delete_batch(batch_id)
                self.server.mark_mutated()
                self._send_json({"ok": True, **res})
                return

            self._send_json({"error": "Rota não encontrada."}, HTTPStatus.NOT_FOUND)
        except (ValueError, KeyError) as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.BAD_REQUEST)
        except Exception as exc:
            self._send_json({"error": str(exc)}, HTTPStatus.INTERNAL_SERVER_ERROR)
