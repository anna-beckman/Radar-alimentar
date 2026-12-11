"""Banco de dados SQLite local do Radar Alimentar PC com mesclagem sem duplicatas
e histórico completo de Desfazer (Ctrl+Z) / Refazer (Ctrl+Y).
"""

from __future__ import annotations

import json
import math
import sqlite3
import threading
import unicodedata
import zlib
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

MAX_HISTORY_ENTRIES = 50

TYPE_LABELS = {
    "saudavel": "Saudável",
    "misto": "Misto",
    "nao_saudavel": "Não saudável",
}


def normalize_text(value: str) -> str:
    text = unicodedata.normalize("NFKD", (value or "").strip().lower())
    return "".join(ch for ch in text if not unicodedata.combining(ch))


def normalize_type_code(raw: str) -> str:
    norm = normalize_text(raw).replace(" ", "_").replace("-", "_")
    if norm == "saudavel":
        return "saudavel"
    if norm in ("nao_saudavel", "naosaudavel", "insalubre"):
        return "nao_saudavel"
    return "misto"


def type_label_for(code: str) -> str:
    return TYPE_LABELS.get(normalize_type_code(code), "Misto")


def compose_locality(block: str, street: str, neighborhood: str = "", city: str = "") -> str:
    parts = [p.strip() for p in (block, street) if p and p.strip()]
    if not parts and neighborhood and neighborhood.strip():
        parts.append(neighborhood.strip())
    if not parts and city and city.strip():
        parts.append(city.strip())
    return ", ".join(parts)


def compose_formatted_address(
    street: str, block: str, neighborhood: str, city: str, state: str, fallback: str = ""
) -> str:
    parts: List[str] = []
    if block.strip():
        parts.append(block.strip())
    if street.strip():
        parts.append(street.strip())
    if neighborhood.strip() and normalize_text(neighborhood) != normalize_text(block):
        parts.append(neighborhood.strip())
    if city.strip():
        parts.append(f"{city.strip()} - {state.strip()}" if state.strip() else city.strip())
    return ", ".join(parts) if parts else fallback.strip()


def haversine_meters(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1 = math.radians(lat1)
    p2 = math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def _pin_dedup_key(env: str, lat: float, lng: float, created_at: str) -> str:
    return f"{normalize_text(env)}|{lat:.5f}|{lng:.5f}|{(created_at or '')[:19]}"


def _track_dedup_key(lat: float, lng: float, recorded_at: str) -> str:
    return f"{lat:.6f}|{lng:.6f}|{(recorded_at or '')[:19]}"


def _note_dedup_key(scope: str, title: str, content: str, created_at: str, target: str) -> str:
    return (
        f"{normalize_text(scope)}|{normalize_text(target)}|"
        f"{normalize_text(title)}|{normalize_text(content)}|{(created_at or '')[:19]}"
    )


class RadarDatabase:
    def __init__(self, db_path: str | Path) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA foreign_keys = ON;")
        self._init_schema()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS import_batches (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    label TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL DEFAULT 'upload',
                    file_name TEXT NOT NULL DEFAULT '',
                    imported_at TEXT NOT NULL,
                    pins_added INTEGER NOT NULL DEFAULT 0,
                    tracks_added INTEGER NOT NULL DEFAULT 0,
                    notes_added INTEGER NOT NULL DEFAULT 0
                );

                CREATE TABLE IF NOT EXISTS pins (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    batch_id INTEGER,
                    source_pin_id INTEGER,
                    environment_name TEXT NOT NULL,
                    type_code TEXT NOT NULL,
                    type_label TEXT NOT NULL,
                    has_questionnaire INTEGER NOT NULL DEFAULT 0,
                    latitude REAL NOT NULL,
                    longitude REAL NOT NULL,
                    street TEXT NOT NULL DEFAULT '',
                    block TEXT NOT NULL DEFAULT '',
                    neighborhood TEXT NOT NULL DEFAULT '',
                    city TEXT NOT NULL DEFAULT '',
                    state TEXT NOT NULL DEFAULT '',
                    formatted_address TEXT NOT NULL DEFAULT '',
                    locality_label TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    dedup_key TEXT NOT NULL UNIQUE,
                    FOREIGN KEY (batch_id) REFERENCES import_batches(id) ON DELETE SET NULL
                );

                CREATE TABLE IF NOT EXISTS questionnaire_answers (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    pin_id INTEGER NOT NULL,
                    question_order INTEGER NOT NULL DEFAULT 1,
                    question_id TEXT NOT NULL DEFAULT '',
                    question_text TEXT NOT NULL DEFAULT '',
                    question_type TEXT NOT NULL DEFAULT 'texto',
                    answer_text TEXT NOT NULL DEFAULT '',
                    FOREIGN KEY (pin_id) REFERENCES pins(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS notes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    batch_id INTEGER,
                    scope TEXT NOT NULL DEFAULT 'block',
                    pin_id INTEGER,
                    establishment_name TEXT NOT NULL DEFAULT '',
                    title TEXT NOT NULL DEFAULT '',
                    content TEXT NOT NULL DEFAULT '',
                    street TEXT NOT NULL DEFAULT '',
                    block TEXT NOT NULL DEFAULT '',
                    neighborhood TEXT NOT NULL DEFAULT '',
                    city TEXT NOT NULL DEFAULT '',
                    state TEXT NOT NULL DEFAULT '',
                    formatted_address TEXT NOT NULL DEFAULT '',
                    latitude REAL,
                    longitude REAL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    dedup_key TEXT NOT NULL UNIQUE,
                    FOREIGN KEY (batch_id) REFERENCES import_batches(id) ON DELETE SET NULL,
                    FOREIGN KEY (pin_id) REFERENCES pins(id) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS track_points (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    batch_id INTEGER,
                    latitude REAL NOT NULL,
                    longitude REAL NOT NULL,
                    street TEXT NOT NULL DEFAULT '',
                    block TEXT NOT NULL DEFAULT '',
                    neighborhood TEXT NOT NULL DEFAULT '',
                    city TEXT NOT NULL DEFAULT '',
                    state TEXT NOT NULL DEFAULT '',
                    formatted_address TEXT NOT NULL DEFAULT '',
                    locality_label TEXT NOT NULL DEFAULT '',
                    recorded_at TEXT NOT NULL,
                    dedup_key TEXT NOT NULL UNIQUE,
                    FOREIGN KEY (batch_id) REFERENCES import_batches(id) ON DELETE SET NULL
                );

                CREATE TABLE IF NOT EXISTS history_stack (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    description TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    before_blob BLOB NOT NULL,
                    after_blob BLOB NOT NULL
                );

                CREATE TABLE IF NOT EXISTS history_cursor (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    current_id INTEGER NOT NULL DEFAULT 0
                );

                INSERT OR IGNORE INTO history_cursor (id, current_id) VALUES (1, 0);
                """
            )

    # ---------- Snapshot & Undo / Redo ----------

    def _capture_snapshot(self) -> bytes:
        tables = (
            "import_batches",
            "pins",
            "questionnaire_answers",
            "notes",
            "track_points",
        )
        payload: Dict[str, List[Dict[str, Any]]] = {}
        for table in tables:
            rows = self._conn.execute(f"SELECT * FROM {table} ORDER BY id ASC").fetchall()
            payload[table] = [dict(r) for r in rows]
        raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        return zlib.compress(raw, level=6)

    def _restore_snapshot(self, blob: bytes) -> None:
        payload = json.loads(zlib.decompress(blob).decode("utf-8"))
        self._conn.execute("PRAGMA foreign_keys = OFF;")
        try:
            for table in (
                "questionnaire_answers",
                "notes",
                "track_points",
                "pins",
                "import_batches",
            ):
                self._conn.execute(f"DELETE FROM {table}")

            for table in (
                "import_batches",
                "pins",
                "questionnaire_answers",
                "notes",
                "track_points",
            ):
                rows = payload.get(table, [])
                if not rows:
                    continue
                cols = list(rows[0].keys())
                placeholders = ", ".join("?" for _ in cols)
                col_list = ", ".join(cols)
                self._conn.executemany(
                    f"INSERT INTO {table} ({col_list}) VALUES ({placeholders})",
                    [[row[c] for c in cols] for row in rows],
                )
        finally:
            self._conn.execute("PRAGMA foreign_keys = ON;")

    def _record_history(self, description: str, before_blob: bytes, after_blob: bytes) -> None:
        cur_id = self._conn.execute(
            "SELECT current_id FROM history_cursor WHERE id = 1"
        ).fetchone()["current_id"]

        # Descarta ramo de refazer após nova edição
        self._conn.execute("DELETE FROM history_stack WHERE id > ?", (cur_id,))

        now = datetime.now().isoformat(timespec="seconds")
        cur = self._conn.execute(
            "INSERT INTO history_stack (description, created_at, before_blob, after_blob) "
            "VALUES (?, ?, ?, ?)",
            (description, now, before_blob, after_blob),
        )
        new_id = cur.lastrowid
        self._conn.execute(
            "UPDATE history_cursor SET current_id = ? WHERE id = 1", (new_id,)
        )

        # Limita o tamanho do histórico mantendo as últimas MAX_HISTORY_ENTRIES ações
        count = self._conn.execute("SELECT COUNT(*) AS c FROM history_stack").fetchone()["c"]
        if count > MAX_HISTORY_ENTRIES:
            overflow = count - MAX_HISTORY_ENTRIES
            self._conn.execute(
                "DELETE FROM history_stack WHERE id IN ("
                "SELECT id FROM history_stack ORDER BY id ASC LIMIT ?)",
                (overflow,),
            )

    def _run_with_history(self, description: str, fn) -> Any:
        with self._lock:
            before_blob = self._capture_snapshot()
            try:
                result = fn()
                after_blob = self._capture_snapshot()
                self._record_history(description, before_blob, after_blob)
                self._conn.commit()
                return result
            except Exception:
                self._conn.rollback()
                raise

    def get_history_status(self) -> Dict[str, Any]:
        with self._lock:
            cur_id = self._conn.execute(
                "SELECT current_id FROM history_cursor WHERE id = 1"
            ).fetchone()["current_id"]
            undo_row = self._conn.execute(
                "SELECT id, description, created_at FROM history_stack "
                "WHERE id <= ? ORDER BY id DESC LIMIT 1",
                (cur_id,),
            ).fetchone()
            redo_row = self._conn.execute(
                "SELECT id, description, created_at FROM history_stack "
                "WHERE id > ? ORDER BY id ASC LIMIT 1",
                (cur_id,),
            ).fetchone()
            items = self._conn.execute(
                "SELECT id, description, created_at FROM history_stack "
                "ORDER BY id DESC LIMIT 25"
            ).fetchall()
            return {
                "current_id": cur_id,
                "can_undo": undo_row is not None,
                "undo_description": undo_row["description"] if undo_row else "",
                "can_redo": redo_row is not None,
                "redo_description": redo_row["description"] if redo_row else "",
                "entries": [
                    {
                        "id": r["id"],
                        "description": r["description"],
                        "created_at": r["created_at"],
                        "applied": r["id"] <= cur_id,
                    }
                    for r in items
                ],
            }

    def undo(self) -> Dict[str, Any]:
        with self._lock:
            cur_id = self._conn.execute(
                "SELECT current_id FROM history_cursor WHERE id = 1"
            ).fetchone()["current_id"]
            row = self._conn.execute(
                "SELECT id, description, before_blob FROM history_stack "
                "WHERE id <= ? ORDER BY id DESC LIMIT 1",
                (cur_id,),
            ).fetchone()
            if row is None:
                return {"ok": False, "message": "Nada para desfazer.", "history": self.get_history_status()}

            prev = self._conn.execute(
                "SELECT id FROM history_stack WHERE id < ? ORDER BY id DESC LIMIT 1",
                (row["id"],),
            ).fetchone()
            next_cursor = prev["id"] if prev else 0

            self._restore_snapshot(row["before_blob"])
            self._conn.execute(
                "UPDATE history_cursor SET current_id = ? WHERE id = 1", (next_cursor,)
            )
            self._conn.commit()
            return {
                "ok": True,
                "description": row["description"],
                "message": f"Desfeito: {row['description']}",
                "history": self.get_history_status(),
            }

    def redo(self) -> Dict[str, Any]:
        with self._lock:
            cur_id = self._conn.execute(
                "SELECT current_id FROM history_cursor WHERE id = 1"
            ).fetchone()["current_id"]
            row = self._conn.execute(
                "SELECT id, description, after_blob FROM history_stack "
                "WHERE id > ? ORDER BY id ASC LIMIT 1",
                (cur_id,),
            ).fetchone()
            if row is None:
                return {"ok": False, "message": "Nada para refazer.", "history": self.get_history_status()}

            self._restore_snapshot(row["after_blob"])
            self._conn.execute(
                "UPDATE history_cursor SET current_id = ? WHERE id = 1", (row["id"],)
            )
            self._conn.commit()
            return {
                "ok": True,
                "description": row["description"],
                "message": f"Refeito: {row['description']}",
                "history": self.get_history_status(),
            }

    # ---------- Importação com mesclagem sem duplicatas ----------

    def import_bundle(
        self,
        *,
        pins: List[Dict[str, Any]],
        notes: List[Dict[str, Any]],
        track_points: List[Dict[str, Any]],
        label: str = "",
        source: str = "upload",
        file_name: str = "",
    ) -> Dict[str, Any]:
        clean_label = label.strip() or file_name.strip() or f"Coleta {datetime.now().strftime('%d/%m %H:%M')}"

        def _op() -> Dict[str, Any]:
            now = datetime.now().isoformat(timespec="seconds")
            cur = self._conn.execute(
                "INSERT INTO import_batches (label, source, file_name, imported_at) "
                "VALUES (?, ?, ?, ?)",
                (clean_label, source, file_name, now),
            )
            batch_id = cur.lastrowid

            pins_added = 0
            pins_skipped = 0
            tracks_added = 0
            tracks_skipped = 0
            notes_added = 0
            notes_skipped = 0

            # Mapeamento de source_pin_id -> local pin_id para associar notas
            source_pin_map: Dict[int, int] = {}

            for item in pins:
                env = str(item.get("environment_name") or "").strip()
                if not env:
                    continue
                lat = float(item.get("latitude", 0.0))
                lng = float(item.get("longitude", 0.0))
                created_at = str(item.get("created_at") or now)
                type_code = normalize_type_code(str(item.get("type_code") or item.get("type_label") or "misto"))
                type_lbl = type_label_for(type_code)
                street = str(item.get("street") or "").strip()
                block = str(item.get("block") or "").strip()
                neighborhood = str(item.get("neighborhood") or "").strip()
                city = str(item.get("city") or "").strip()
                state = str(item.get("state") or "").strip()
                formatted = compose_formatted_address(
                    street, block, neighborhood, city, state, str(item.get("formatted_address") or "")
                )
                locality = str(item.get("locality_label") or "").strip() or compose_locality(
                    block, street, neighborhood, city
                )
                answers = item.get("answers") or []
                has_q = 1 if (item.get("has_questionnaire") or len(answers) > 0) else 0
                src_id = item.get("source_pin_id")
                dkey = _pin_dedup_key(env, lat, lng, created_at)

                existing = self._conn.execute(
                    "SELECT id FROM pins WHERE dedup_key = ?", (dkey,)
                ).fetchone()
                if existing is not None:
                    pins_skipped += 1
                    if src_id is not None:
                        source_pin_map[int(src_id)] = existing["id"]
                    continue

                pcur = self._conn.execute(
                    """
                    INSERT INTO pins (
                        batch_id, source_pin_id, environment_name, type_code, type_label,
                        has_questionnaire, latitude, longitude, street, block, neighborhood,
                        city, state, formatted_address, locality_label, created_at, dedup_key
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        batch_id,
                        int(src_id) if src_id is not None else None,
                        env,
                        type_code,
                        type_lbl,
                        has_q,
                        lat,
                        lng,
                        street,
                        block,
                        neighborhood,
                        city,
                        state,
                        formatted,
                        locality,
                        created_at,
                        dkey,
                    ),
                )
                local_pin_id = pcur.lastrowid
                pins_added += 1
                if src_id is not None:
                    source_pin_map[int(src_id)] = local_pin_id

                for idx, ans in enumerate(answers):
                    self._conn.execute(
                        """
                        INSERT INTO questionnaire_answers (
                            pin_id, question_order, question_id, question_text,
                            question_type, answer_text
                        ) VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (
                            local_pin_id,
                            int(ans.get("question_order") or (idx + 1)),
                            str(ans.get("question_id") or f"q_{idx + 1}"),
                            str(ans.get("question_text") or ""),
                            str(ans.get("question_type") or "texto"),
                            str(ans.get("answer_text") or ""),
                        ),
                    )

                # Notas embutidas no pin
                for embedded_note in item.get("embedded_notes") or []:
                    notes.append({**embedded_note, "local_pin_id": local_pin_id})

            for pt in track_points:
                lat = float(pt.get("latitude", 0.0))
                lng = float(pt.get("longitude", 0.0))
                recorded_at = str(pt.get("recorded_at") or now)
                street = str(pt.get("street") or "").strip()
                block = str(pt.get("block") or "").strip()
                neighborhood = str(pt.get("neighborhood") or "").strip()
                city = str(pt.get("city") or "").strip()
                state = str(pt.get("state") or "").strip()
                formatted = compose_formatted_address(
                    street, block, neighborhood, city, state, str(pt.get("formatted_address") or "")
                )
                locality = str(pt.get("locality_label") or "").strip() or compose_locality(
                    block, street, neighborhood, city
                )
                dkey = _track_dedup_key(lat, lng, recorded_at)
                existing = self._conn.execute(
                    "SELECT id FROM track_points WHERE dedup_key = ?", (dkey,)
                ).fetchone()
                if existing is not None:
                    tracks_skipped += 1
                    continue

                self._conn.execute(
                    """
                    INSERT INTO track_points (
                        batch_id, latitude, longitude, street, block, neighborhood,
                        city, state, formatted_address, locality_label, recorded_at, dedup_key
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        batch_id,
                        lat,
                        lng,
                        street,
                        block,
                        neighborhood,
                        city,
                        state,
                        formatted,
                        locality,
                        recorded_at,
                        dkey,
                    ),
                )
                tracks_added += 1

            for n in notes:
                content = str(n.get("content") or "").strip()
                title = str(n.get("title") or "").strip()
                if not content and not title:
                    continue
                scope = str(n.get("scope") or "block").strip()
                if scope not in ("establishment", "street", "block"):
                    scope = "block"
                created_at = str(n.get("created_at") or now)
                updated_at = str(n.get("updated_at") or created_at)
                street = str(n.get("street") or "").strip()
                block = str(n.get("block") or "").strip()
                neighborhood = str(n.get("neighborhood") or "").strip()
                city = str(n.get("city") or "").strip()
                state = str(n.get("state") or "").strip()
                formatted = compose_formatted_address(
                    street, block, neighborhood, city, state, str(n.get("formatted_address") or "")
                )
                est_name = str(n.get("establishment_name") or "").strip()
                local_pin_id = n.get("local_pin_id")
                if local_pin_id is None and n.get("source_pin_id") is not None:
                    local_pin_id = source_pin_map.get(int(n["source_pin_id"]))
                lat = n.get("latitude")
                lng = n.get("longitude")
                target = est_name or street or block or formatted
                dkey = _note_dedup_key(scope, title, content, created_at, target)

                existing = self._conn.execute(
                    "SELECT id FROM notes WHERE dedup_key = ?", (dkey,)
                ).fetchone()
                if existing is not None:
                    notes_skipped += 1
                    continue

                self._conn.execute(
                    """
                    INSERT INTO notes (
                        batch_id, scope, pin_id, establishment_name, title, content,
                        street, block, neighborhood, city, state, formatted_address,
                        latitude, longitude, created_at, updated_at, dedup_key
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        batch_id,
                        scope,
                        local_pin_id,
                        est_name,
                        title,
                        content,
                        street,
                        block,
                        neighborhood,
                        city,
                        state,
                        formatted,
                        float(lat) if lat is not None else None,
                        float(lng) if lng is not None else None,
                        created_at,
                        updated_at,
                        dkey,
                    ),
                )
                notes_added += 1

            self._conn.execute(
                "UPDATE import_batches SET pins_added = ?, tracks_added = ?, notes_added = ? "
                "WHERE id = ?",
                (pins_added, tracks_added, notes_added, batch_id),
            )

            return {
                "batch_id": batch_id,
                "label": clean_label,
                "pins_added": pins_added,
                "pins_skipped": pins_skipped,
                "tracks_added": tracks_added,
                "tracks_skipped": tracks_skipped,
                "notes_added": notes_added,
                "notes_skipped": notes_skipped,
            }

        desc = f"Importou '{clean_label}'"
        result = self._run_with_history(desc, _op)
        result["history"] = self.get_history_status()
        return result

    # ---------- CRUD com Undo / Redo ----------

    def create_pin(self, data: Dict[str, Any]) -> Dict[str, Any]:
        env = str(data.get("environment_name") or "").strip()
        if not env:
            raise ValueError("Nome do ambiente é obrigatório.")

        def _op() -> Dict[str, Any]:
            now = datetime.now().isoformat(timespec="seconds")
            lat = float(data.get("latitude", 0.0))
            lng = float(data.get("longitude", 0.0))
            type_code = normalize_type_code(str(data.get("type_code") or "misto"))
            type_lbl = type_label_for(type_code)
            street = str(data.get("street") or "").strip()
            block = str(data.get("block") or "").strip()
            neighborhood = str(data.get("neighborhood") or "").strip()
            city = str(data.get("city") or "").strip()
            state = str(data.get("state") or "").strip()
            formatted = compose_formatted_address(street, block, neighborhood, city, state)
            locality = compose_locality(block, street, neighborhood, city)
            answers = data.get("answers") or []
            has_q = 1 if len(answers) > 0 else 0
            dkey = _pin_dedup_key(env, lat, lng, f"{now}_{id(data)}")

            cur = self._conn.execute(
                """
                INSERT INTO pins (
                    batch_id, source_pin_id, environment_name, type_code, type_label,
                    has_questionnaire, latitude, longitude, street, block, neighborhood,
                    city, state, formatted_address, locality_label, created_at, dedup_key
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    None,
                    None,
                    env,
                    type_code,
                    type_lbl,
                    has_q,
                    lat,
                    lng,
                    street,
                    block,
                    neighborhood,
                    city,
                    state,
                    formatted,
                    locality,
                    now,
                    dkey,
                ),
            )
            pin_id = cur.lastrowid
            for idx, ans in enumerate(answers):
                self._conn.execute(
                    """
                    INSERT INTO questionnaire_answers (
                        pin_id, question_order, question_id, question_text,
                        question_type, answer_text
                    ) VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (
                        pin_id,
                        int(ans.get("question_order") or (idx + 1)),
                        str(ans.get("question_id") or f"q_{idx + 1}"),
                        str(ans.get("question_text") or ""),
                        str(ans.get("question_type") or "texto"),
                        str(ans.get("answer_text") or ""),
                    ),
                )
            return {"id": pin_id}

        res = self._run_with_history(f"Adicionou pin '{env}'", _op)
        res["history"] = self.get_history_status()
        return res

    def update_pin(self, pin_id: int, data: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            existing = self._conn.execute(
                "SELECT * FROM pins WHERE id = ?", (pin_id,)
            ).fetchone()
            if existing is None:
                raise KeyError(f"Pin #{pin_id} não encontrado.")
            old_env = existing["environment_name"]

        def _op() -> Dict[str, Any]:
            env = str(data.get("environment_name", existing["environment_name"])).strip()
            type_code = normalize_type_code(str(data.get("type_code", existing["type_code"])))
            type_lbl = type_label_for(type_code)
            lat = float(data.get("latitude", existing["latitude"]))
            lng = float(data.get("longitude", existing["longitude"]))
            street = str(data.get("street", existing["street"])).strip()
            block = str(data.get("block", existing["block"])).strip()
            neighborhood = str(data.get("neighborhood", existing["neighborhood"])).strip()
            city = str(data.get("city", existing["city"])).strip()
            state = str(data.get("state", existing["state"])).strip()
            formatted = compose_formatted_address(street, block, neighborhood, city, state)
            locality = compose_locality(block, street, neighborhood, city)

            answers = data.get("answers")
            has_q = existing["has_questionnaire"]
            if answers is not None:
                self._conn.execute(
                    "DELETE FROM questionnaire_answers WHERE pin_id = ?", (pin_id,)
                )
                for idx, ans in enumerate(answers):
                    self._conn.execute(
                        """
                        INSERT INTO questionnaire_answers (
                            pin_id, question_order, question_id, question_text,
                            question_type, answer_text
                        ) VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (
                            pin_id,
                            int(ans.get("question_order") or (idx + 1)),
                            str(ans.get("question_id") or f"q_{idx + 1}"),
                            str(ans.get("question_text") or ""),
                            str(ans.get("question_type") or "texto"),
                            str(ans.get("answer_text") or ""),
                        ),
                    )
                has_q = 1 if len(answers) > 0 else 0

            self._conn.execute(
                """
                UPDATE pins
                SET environment_name = ?, type_code = ?, type_label = ?,
                    has_questionnaire = ?, latitude = ?, longitude = ?,
                    street = ?, block = ?, neighborhood = ?, city = ?, state = ?,
                    formatted_address = ?, locality_label = ?
                WHERE id = ?
                """,
                (
                    env,
                    type_code,
                    type_lbl,
                    has_q,
                    lat,
                    lng,
                    street,
                    block,
                    neighborhood,
                    city,
                    state,
                    formatted,
                    locality,
                    pin_id,
                ),
            )
            return {"id": pin_id}

        res = self._run_with_history(f"Editou pin '{old_env}'", _op)
        res["history"] = self.get_history_status()
        return res

    def delete_pin(self, pin_id: int) -> Dict[str, Any]:
        with self._lock:
            existing = self._conn.execute(
                "SELECT environment_name FROM pins WHERE id = ?", (pin_id,)
            ).fetchone()
            if existing is None:
                raise KeyError(f"Pin #{pin_id} não encontrado.")
            env = existing["environment_name"]

        def _op() -> Dict[str, Any]:
            self._conn.execute("DELETE FROM pins WHERE id = ?", (pin_id,))
            return {"deleted": pin_id}

        res = self._run_with_history(f"Excluiu pin '{env}'", _op)
        res["history"] = self.get_history_status()
        return res

    def create_note(self, data: Dict[str, Any]) -> Dict[str, Any]:
        content = str(data.get("content") or "").strip()
        title = str(data.get("title") or "").strip()
        if not content and not title:
            raise ValueError("Informe o conteúdo da nota.")

        def _op() -> Dict[str, Any]:
            now = datetime.now().isoformat(timespec="seconds")
            scope = str(data.get("scope") or "block").strip()
            if scope not in ("establishment", "street", "block"):
                scope = "block"
            pin_id = data.get("pin_id")
            est_name = str(data.get("establishment_name") or "").strip()
            street = str(data.get("street") or "").strip()
            block = str(data.get("block") or "").strip()
            neighborhood = str(data.get("neighborhood") or "").strip()
            city = str(data.get("city") or "").strip()
            state = str(data.get("state") or "").strip()
            formatted = compose_formatted_address(street, block, neighborhood, city, state)
            dkey = _note_dedup_key(scope, title, content, f"{now}_{id(data)}", est_name or street or block)

            cur = self._conn.execute(
                """
                INSERT INTO notes (
                    batch_id, scope, pin_id, establishment_name, title, content,
                    street, block, neighborhood, city, state, formatted_address,
                    latitude, longitude, created_at, updated_at, dedup_key
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    None,
                    scope,
                    int(pin_id) if pin_id else None,
                    est_name,
                    title,
                    content,
                    street,
                    block,
                    neighborhood,
                    city,
                    state,
                    formatted,
                    data.get("latitude"),
                    data.get("longitude"),
                    now,
                    now,
                    dkey,
                ),
            )
            return {"id": cur.lastrowid}

        label = title or content[:28]
        res = self._run_with_history(f"Adicionou nota '{label}'", _op)
        res["history"] = self.get_history_status()
        return res

    def update_note(self, note_id: int, data: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            existing = self._conn.execute(
                "SELECT * FROM notes WHERE id = ?", (note_id,)
            ).fetchone()
            if existing is None:
                raise KeyError(f"Nota #{note_id} não encontrada.")
            label = existing["title"] or existing["content"][:28]

        def _op() -> Dict[str, Any]:
            now = datetime.now().isoformat(timespec="seconds")
            scope = str(data.get("scope", existing["scope"])).strip()
            if scope not in ("establishment", "street", "block"):
                scope = existing["scope"]
            title = str(data.get("title", existing["title"])).strip()
            content = str(data.get("content", existing["content"])).strip()
            street = str(data.get("street", existing["street"])).strip()
            block = str(data.get("block", existing["block"])).strip()
            neighborhood = str(data.get("neighborhood", existing["neighborhood"])).strip()
            city = str(data.get("city", existing["city"])).strip()
            state = str(data.get("state", existing["state"])).strip()
            est_name = str(data.get("establishment_name", existing["establishment_name"])).strip()
            formatted = compose_formatted_address(street, block, neighborhood, city, state)

            self._conn.execute(
                """
                UPDATE notes
                SET scope = ?, establishment_name = ?, title = ?, content = ?,
                    street = ?, block = ?, neighborhood = ?, city = ?, state = ?,
                    formatted_address = ?, updated_at = ?
                WHERE id = ?
                """,
                (
                    scope,
                    est_name,
                    title,
                    content,
                    street,
                    block,
                    neighborhood,
                    city,
                    state,
                    formatted,
                    now,
                    note_id,
                ),
            )
            return {"id": note_id}

        res = self._run_with_history(f"Editou nota '{label}'", _op)
        res["history"] = self.get_history_status()
        return res

    def delete_note(self, note_id: int) -> Dict[str, Any]:
        with self._lock:
            existing = self._conn.execute(
                "SELECT title, content FROM notes WHERE id = ?", (note_id,)
            ).fetchone()
            if existing is None:
                raise KeyError(f"Nota #{note_id} não encontrada.")
            label = existing["title"] or existing["content"][:28]

        def _op() -> Dict[str, Any]:
            self._conn.execute("DELETE FROM notes WHERE id = ?", (note_id,))
            return {"deleted": note_id}

        res = self._run_with_history(f"Excluiu nota '{label}'", _op)
        res["history"] = self.get_history_status()
        return res

    def delete_batch(self, batch_id: int) -> Dict[str, Any]:
        with self._lock:
            existing = self._conn.execute(
                "SELECT label FROM import_batches WHERE id = ?", (batch_id,)
            ).fetchone()
            if existing is None:
                raise KeyError(f"Coleta #{batch_id} não encontrada.")
            label = existing["label"]

        def _op() -> Dict[str, Any]:
            self._conn.execute("DELETE FROM pins WHERE batch_id = ?", (batch_id,))
            self._conn.execute("DELETE FROM notes WHERE batch_id = ?", (batch_id,))
            self._conn.execute("DELETE FROM track_points WHERE batch_id = ?", (batch_id,))
            self._conn.execute("DELETE FROM import_batches WHERE id = ?", (batch_id,))
            return {"deleted_batch": batch_id}

        res = self._run_with_history(f"Removeu coleta '{label}'", _op)
        res["history"] = self.get_history_status()
        return res

    # ---------- Consultas ----------

    def get_full_state(
        self,
        *,
        search: str = "",
        type_code: str = "",
        block: str = "",
        environment: str = "",
        batch_id: Optional[int] = None,
    ) -> Dict[str, Any]:
        with self._lock:
            batches = [
                dict(r)
                for r in self._conn.execute(
                    "SELECT * FROM import_batches ORDER BY id DESC"
                ).fetchall()
            ]
            all_pins = [
                dict(r)
                for r in self._conn.execute(
                    "SELECT * FROM pins ORDER BY created_at DESC, id DESC"
                ).fetchall()
            ]
            all_answers = [
                dict(r)
                for r in self._conn.execute(
                    "SELECT * FROM questionnaire_answers ORDER BY pin_id ASC, question_order ASC, id ASC"
                ).fetchall()
            ]
            all_notes = [
                dict(r)
                for r in self._conn.execute(
                    "SELECT * FROM notes ORDER BY updated_at DESC, id DESC"
                ).fetchall()
            ]
            all_tracks = [
                dict(r)
                for r in self._conn.execute(
                    "SELECT * FROM track_points ORDER BY recorded_at ASC, id ASC"
                ).fetchall()
            ]

            ans_by_pin: Dict[int, List[Dict[str, Any]]] = {}
            for a in all_answers:
                ans_by_pin.setdefault(a["pin_id"], []).append(a)

            notes_by_pin: Dict[int, List[Dict[str, Any]]] = {}
            for n in all_notes:
                if n["pin_id"] is not None:
                    notes_by_pin.setdefault(n["pin_id"], []).append(n)

            for p in all_pins:
                p["answers"] = ans_by_pin.get(p["id"], [])
                p["notes"] = notes_by_pin.get(p["id"], [])
                p["has_questionnaire"] = bool(p["has_questionnaire"] or p["answers"])

            # Opções de filtro (sempre sobre todos os dados)
            available_blocks = sorted(
                {p["block"] for p in all_pins if p["block"]}
                | {t["block"] for t in all_tracks if t["block"]}
                | {n["block"] for n in all_notes if n["block"]},
                key=lambda s: normalize_text(s),
            )
            available_envs = sorted(
                {p["environment_name"] for p in all_pins if p["environment_name"]},
                key=lambda s: normalize_text(s),
            )

            # Aplica filtros
            q = normalize_text(search)
            filtered_pins = []
            for p in all_pins:
                if batch_id is not None and p["batch_id"] != batch_id:
                    continue
                if type_code and p["type_code"] != type_code:
                    continue
                if block and normalize_text(p["block"]) != normalize_text(block):
                    continue
                if environment and normalize_text(p["environment_name"]) != normalize_text(environment):
                    continue
                if q:
                    hay = normalize_text(
                        " ".join(
                            [
                                p["environment_name"],
                                p["type_label"],
                                p["block"],
                                p["street"],
                                p["neighborhood"],
                                p["city"],
                                p["formatted_address"],
                                " ".join(
                                    f"{a['question_text']} {a['answer_text']}"
                                    for a in p["answers"]
                                ),
                            ]
                        )
                    )
                    if not all(tok in hay for tok in q.split()):
                        continue
                filtered_pins.append(p)

            filtered_pin_ids = {p["id"] for p in filtered_pins}

            filtered_notes = []
            for n in all_notes:
                if batch_id is not None and n["batch_id"] != batch_id:
                    continue
                if block and normalize_text(n["block"]) != normalize_text(block):
                    continue
                if q:
                    hay = normalize_text(
                        " ".join(
                            [
                                n["title"],
                                n["content"],
                                n["establishment_name"],
                                n["block"],
                                n["street"],
                                n["neighborhood"],
                            ]
                        )
                    )
                    if not all(tok in hay for tok in q.split()):
                        continue
                if (type_code or environment) and n["scope"] == "establishment":
                    if n["pin_id"] not in filtered_pin_ids:
                        continue
                filtered_notes.append(n)

            filtered_tracks = []
            for t in all_tracks:
                if batch_id is not None and t["batch_id"] != batch_id:
                    continue
                if block and normalize_text(t["block"]) != normalize_text(block):
                    continue
                if q:
                    hay = normalize_text(f"{t['block']} {t['street']} {t['neighborhood']}")
                    if not all(tok in hay for tok in q.split()):
                        continue
                filtered_tracks.append(t)

            # Distância total (segmentando gaps > 120m ou > 10min)
            total_distance = 0.0
            for i in range(1, len(filtered_tracks)):
                prev_t = filtered_tracks[i - 1]
                cur_t = filtered_tracks[i]
                d = haversine_meters(
                    prev_t["latitude"], prev_t["longitude"], cur_t["latitude"], cur_t["longitude"]
                )
                if d <= 150.0:
                    total_distance += d

            # Estatísticas de questionários
            question_stats: Dict[str, Dict[str, Any]] = {}
            q_pins = [p for p in filtered_pins if p["answers"]]
            for p in q_pins:
                for a in p["answers"]:
                    key = a["question_text"].strip() or a["question_id"]
                    stat = question_stats.setdefault(
                        key,
                        {
                            "question_text": key,
                            "question_type": a["question_type"],
                            "total": 0,
                            "counts": {},
                            "open_responses": [],
                        },
                    )
                    ans_text = (a["answer_text"] or "").strip()
                    if not ans_text:
                        continue
                    stat["total"] += 1
                    if a["question_type"] == "texto":
                        stat["open_responses"].append(
                            {
                                "pin_id": p["id"],
                                "environment_name": p["environment_name"],
                                "locality": p["locality_label"],
                                "answer": ans_text,
                            }
                        )
                    else:
                        stat["counts"][ans_text] = stat["counts"].get(ans_text, 0) + 1

            summary = {
                "total_pins": len(filtered_pins),
                "saudaveis": sum(1 for p in filtered_pins if p["type_code"] == "saudavel"),
                "mistos": sum(1 for p in filtered_pins if p["type_code"] == "misto"),
                "nao_saudaveis": sum(1 for p in filtered_pins if p["type_code"] == "nao_saudavel"),
                "total_questionarios": len(q_pins),
                "total_notas": len(filtered_notes),
                "total_quadras": len({p["block"] for p in filtered_pins if p["block"]}),
                "total_pontos_trajeto": len(filtered_tracks),
                "distancia_metros": round(total_distance, 1),
            }

            return {
                "summary": summary,
                "pins": filtered_pins,
                "notes": filtered_notes,
                "track_points": filtered_tracks,
                "batches": batches,
                "question_stats": list(question_stats.values()),
                "filters": {
                    "blocks": available_blocks,
                    "environments": available_envs,
                },
                "history": self.get_history_status(),
            }
