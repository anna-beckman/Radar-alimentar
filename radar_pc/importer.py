"""Leitor/Importador de todos os formatos exportados pelo Radar Alimentar:
- JSON completo (colado ou arquivo .json)
- Pacote Completo (.zip)
- GeoJSON (.geojson)
- Planilhas CSV (.csv)
"""

from __future__ import annotations

import csv
import io
import json
import zipfile
from typing import Any, Dict, List, Tuple

from database import normalize_type_code


def _extract_address(addr: Any) -> Dict[str, str]:
    if not isinstance(addr, dict):
        return {
            "street": "",
            "block": "",
            "neighborhood": "",
            "city": "",
            "state": "",
            "formatted_address": "",
            "locality_label": "",
        }
    return {
        "street": str(addr.get("rua") or addr.get("street") or "").strip(),
        "block": str(addr.get("quadra") or addr.get("block") or "").strip(),
        "neighborhood": str(addr.get("bairro") or addr.get("neighborhood") or "").strip(),
        "city": str(addr.get("cidade") or addr.get("city") or "").strip(),
        "state": str(addr.get("estado") or addr.get("state") or "").strip(),
        "formatted_address": str(
            addr.get("endereco_completo") or addr.get("formatted_address") or ""
        ).strip(),
        "locality_label": str(addr.get("localidade") or addr.get("locality_label") or "").strip(),
    }


def _parse_note_dict(raw: Dict[str, Any], default_scope: str = "block") -> Dict[str, Any]:
    addr = _extract_address(raw.get("endereco"))
    coords = raw.get("coordenadas") if isinstance(raw.get("coordenadas"), dict) else {}
    scope = str(raw.get("escopo_codigo") or raw.get("scope") or default_scope).strip()
    if scope not in ("establishment", "street", "block"):
        escopo_txt = str(raw.get("escopo") or "").lower()
        if "estab" in escopo_txt:
            scope = "establishment"
        elif "rua" in escopo_txt:
            scope = "street"
        else:
            scope = "block"
    return {
        "scope": scope,
        "source_pin_id": raw.get("pin_id"),
        "establishment_name": str(
            raw.get("estabelecimento") or raw.get("establishment_name") or ""
        ).strip(),
        "title": str(raw.get("titulo") or raw.get("title") or "").strip(),
        "content": str(raw.get("conteudo") or raw.get("content") or "").strip(),
        "latitude": coords.get("latitude", raw.get("latitude")),
        "longitude": coords.get("longitude", raw.get("longitude")),
        "created_at": str(raw.get("criada_em") or raw.get("created_at") or ""),
        "updated_at": str(
            raw.get("atualizada_em") or raw.get("updated_at") or raw.get("criada_em") or ""
        ),
        **addr,
    }


def _parse_answers(raw_answers: Any) -> List[Dict[str, Any]]:
    if not isinstance(raw_answers, list):
        return []
    parsed: List[Dict[str, Any]] = []
    for idx, ans in enumerate(raw_answers):
        if not isinstance(ans, dict):
            continue
        parsed.append(
            {
                "question_order": int(ans.get("ordem") or ans.get("question_order") or (idx + 1)),
                "question_id": str(
                    ans.get("pergunta_id") or ans.get("question_id") or f"q_{idx + 1}"
                ),
                "question_text": str(ans.get("pergunta") or ans.get("question_text") or ""),
                "question_type": str(
                    ans.get("tipo_pergunta") or ans.get("question_type") or "texto"
                ),
                "answer_text": str(ans.get("resposta") or ans.get("answer_text") or ""),
            }
        )
    return parsed


def _parse_pin_dict(raw: Dict[str, Any]) -> Dict[str, Any]:
    addr = _extract_address(raw.get("endereco"))
    coords = raw.get("coordenadas") if isinstance(raw.get("coordenadas"), dict) else {}
    lat = coords.get("latitude", raw.get("latitude", 0.0))
    lng = coords.get("longitude", raw.get("longitude", 0.0))
    answers = _parse_answers(
        raw.get("respostas_questionario") or raw.get("respostas") or raw.get("answers")
    )
    embedded_notes: List[Dict[str, Any]] = []
    for note_list_key in ("notas", "notas_estabelecimento"):
        raw_notes = raw.get(note_list_key)
        if isinstance(raw_notes, list):
            for rn in raw_notes:
                if isinstance(rn, dict):
                    embedded_notes.append(_parse_note_dict(rn, default_scope="establishment"))

    return {
        "source_pin_id": raw.get("id") if raw.get("id") is not None else raw.get("pin_id"),
        "environment_name": str(
            raw.get("ambiente") or raw.get("environment_name") or raw.get("nome") or ""
        ).strip(),
        "type_code": normalize_type_code(
            str(raw.get("tipo_codigo") or raw.get("tipo") or raw.get("type_code") or "misto")
        ),
        "has_questionnaire": bool(raw.get("possui_questionario") or answers),
        "latitude": float(lat),
        "longitude": float(lng),
        "created_at": str(raw.get("registrado_em") or raw.get("created_at") or ""),
        "answers": answers,
        "embedded_notes": embedded_notes,
        **addr,
    }


def parse_json_payload(data: Any) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    pins: List[Dict[str, Any]] = []
    notes: List[Dict[str, Any]] = []
    tracks: List[Dict[str, Any]] = []

    if isinstance(data, dict) and data.get("type") == "FeatureCollection":
        return parse_geojson(data)

    if isinstance(data, dict):
        # 1. Estabelecimentos / Pins
        raw_pins = data.get("estabelecimentos_pins")
        if isinstance(raw_pins, list):
            for rp in raw_pins:
                if isinstance(rp, dict):
                    pins.append(_parse_pin_dict(rp))

        # Caso seja um JSON apenas de questionários (sem estabelecimentos_pins)
        if not pins and isinstance(data.get("questionarios"), list):
            for rq in data["questionarios"]:
                if isinstance(rq, dict):
                    pins.append(_parse_pin_dict(rq))

        # 2. Notas
        raw_notes = data.get("notas")
        if isinstance(raw_notes, dict):
            for key, default_scope in (
                ("por_estabelecimento", "establishment"),
                ("por_rua", "street"),
                ("por_quadra", "block"),
                ("todas", "block"),
            ):
                bucket = raw_notes.get(key)
                if isinstance(bucket, list):
                    for rn in bucket:
                        if isinstance(rn, dict):
                            notes.append(_parse_note_dict(rn, default_scope=default_scope))
        elif isinstance(raw_notes, list):
            for rn in raw_notes:
                if isinstance(rn, dict):
                    notes.append(_parse_note_dict(rn))

        # 3. Caminhos percorridos
        raw_tracks = data.get("caminhos_percorridos") or data.get("track_points")
        if isinstance(raw_tracks, list):
            for rt in raw_tracks:
                if not isinstance(rt, dict):
                    continue
                addr = _extract_address(rt.get("endereco"))
                coords = rt.get("coordenadas") if isinstance(rt.get("coordenadas"), dict) else {}
                lat = coords.get("latitude", rt.get("latitude"))
                lng = coords.get("longitude", rt.get("longitude"))
                if lat is None or lng is None:
                    continue
                tracks.append(
                    {
                        "latitude": float(lat),
                        "longitude": float(lng),
                        "recorded_at": str(
                            rt.get("registrado_em") or rt.get("recorded_at") or ""
                        ),
                        **addr,
                    }
                )

    elif isinstance(data, list):
        for item in data:
            if isinstance(item, dict) and ("ambiente" in item or "environment_name" in item):
                pins.append(_parse_pin_dict(item))

    return pins, notes, tracks


def parse_geojson(data: Dict[str, Any]) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    pins: List[Dict[str, Any]] = []
    notes: List[Dict[str, Any]] = []
    tracks: List[Dict[str, Any]] = []

    for feat in data.get("features") or []:
        if not isinstance(feat, dict):
            continue
        geom = feat.get("geometry") or {}
        props = feat.get("properties") or {}
        gtype = geom.get("type")
        coords = geom.get("coordinates") or []
        layer = str(props.get("camada") or "").lower()

        if gtype == "Point" and len(coords) >= 2:
            lng, lat = float(coords[0]), float(coords[1])
            if layer == "nota":
                notes.append(
                    _parse_note_dict(
                        {
                            **props,
                            "latitude": lat,
                            "longitude": lng,
                            "endereco": {
                                "quadra": props.get("quadra", ""),
                                "rua": props.get("rua", ""),
                                "bairro": props.get("bairro", ""),
                            },
                        }
                    )
                )
            else:
                pins.append(
                    {
                        "source_pin_id": props.get("pin_id") or props.get("id"),
                        "environment_name": str(props.get("ambiente") or "Ambiente").strip(),
                        "type_code": normalize_type_code(
                            str(props.get("tipo_codigo") or props.get("tipo") or "misto")
                        ),
                        "has_questionnaire": bool(props.get("possui_questionario")),
                        "latitude": lat,
                        "longitude": lng,
                        "street": str(props.get("rua") or "").strip(),
                        "block": str(props.get("quadra") or "").strip(),
                        "neighborhood": str(props.get("bairro") or "").strip(),
                        "city": str(props.get("cidade") or "").strip(),
                        "state": str(props.get("estado") or "").strip(),
                        "formatted_address": str(props.get("endereco") or "").strip(),
                        "locality_label": str(props.get("localidade") or "").strip(),
                        "created_at": str(props.get("registrado_em") or ""),
                        "answers": _parse_answers(props.get("respostas_questionario")),
                        "embedded_notes": [],
                    }
                )
        elif gtype == "LineString" and isinstance(coords, list):
            for idx, pt in enumerate(coords):
                if isinstance(pt, list) and len(pt) >= 2:
                    tracks.append(
                        {
                            "latitude": float(pt[1]),
                            "longitude": float(pt[0]),
                            "street": str(props.get("rua") or "").strip(),
                            "block": str(props.get("quadra") or "").strip(),
                            "neighborhood": "",
                            "city": "",
                            "state": "",
                            "formatted_address": "",
                            "locality_label": str(props.get("localidade") or "").strip(),
                            "recorded_at": str(props.get("inicio") or f"pt_{idx}"),
                        }
                    )

    return pins, notes, tracks


def parse_csv_bytes(raw_bytes: bytes, file_name: str = "") -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    text = raw_bytes.decode("utf-8-sig", errors="replace")
    sample = text[:2048]
    delimiter = ";" if sample.count(";") >= sample.count(",") else ","
    reader = csv.DictReader(io.StringIO(text), delimiter=delimiter)
    headers = {h.strip().lower() for h in (reader.fieldnames or []) if h}

    pins: List[Dict[str, Any]] = []
    notes: List[Dict[str, Any]] = []
    tracks: List[Dict[str, Any]] = []

    lower_name = file_name.lower()
    if "nota" in lower_name or "conteudo" in headers:
        for row in reader:
            notes.append(
                {
                    "scope": str(row.get("EscopoCodigo") or row.get("escopo_codigo") or "block"),
                    "establishment_name": str(row.get("Estabelecimento") or "").strip(),
                    "title": str(row.get("Titulo") or row.get("Título") or "").strip(),
                    "content": str(row.get("Conteudo") or row.get("Conteúdo") or "").strip(),
                    "block": str(row.get("Quadra") or "").strip(),
                    "street": str(row.get("Rua") or "").strip(),
                    "neighborhood": str(row.get("Bairro") or "").strip(),
                    "city": str(row.get("Cidade") or "").strip(),
                    "state": str(row.get("Estado") or "").strip(),
                    "formatted_address": str(row.get("Endereco") or "").strip(),
                    "created_at": str(row.get("CriadaEm") or row.get("Data") or ""),
                    "updated_at": str(row.get("AtualizadaEm") or row.get("Data") or ""),
                }
            )
    elif "caminho" in lower_name or "trajeto" in lower_name:
        for row in reader:
            lat = row.get("Latitude") or row.get("latitude")
            lng = row.get("Longitude") or row.get("longitude")
            if not lat or not lng:
                continue
            tracks.append(
                {
                    "latitude": float(str(lat).replace(",", ".")),
                    "longitude": float(str(lng).replace(",", ".")),
                    "block": str(row.get("Quadra") or "").strip(),
                    "street": str(row.get("Rua") or "").strip(),
                    "neighborhood": str(row.get("Bairro") or "").strip(),
                    "city": str(row.get("Cidade") or "").strip(),
                    "state": str(row.get("Estado") or "").strip(),
                    "formatted_address": "",
                    "locality_label": str(row.get("Localidade") or "").strip(),
                    "recorded_at": str(row.get("RegistradoEm") or row.get("DataHora") or ""),
                }
            )
    else:
        for row in reader:
            env = str(row.get("Ambiente") or row.get("ambiente") or "").strip()
            lat = row.get("Latitude") or row.get("latitude")
            lng = row.get("Longitude") or row.get("longitude")
            if not env or not lat or not lng:
                continue
            pins.append(
                {
                    "environment_name": env,
                    "type_code": normalize_type_code(
                        str(row.get("TipoCodigo") or row.get("Tipo") or "misto")
                    ),
                    "has_questionnaire": str(row.get("Questionario") or "").lower()
                    in ("sim", "true", "1"),
                    "latitude": float(str(lat).replace(",", ".")),
                    "longitude": float(str(lng).replace(",", ".")),
                    "block": str(row.get("Quadra") or "").strip(),
                    "street": str(row.get("Rua") or "").strip(),
                    "neighborhood": str(row.get("Bairro") or "").strip(),
                    "city": str(row.get("Cidade") or "").strip(),
                    "state": str(row.get("Estado") or "").strip(),
                    "formatted_address": str(row.get("Endereco") or "").strip(),
                    "locality_label": str(row.get("Localidade") or "").strip(),
                    "created_at": str(row.get("RegistradoEm") or row.get("DataHora") or ""),
                    "answers": [],
                    "embedded_notes": [],
                }
            )

    return pins, notes, tracks


def parse_uploaded_bytes(
    raw_bytes: bytes, file_name: str = ""
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    lower = file_name.lower()

    # 1. ZIP
    if lower.endswith(".zip") or raw_bytes[:4] == b"PK\x03\x04":
        with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
            names = zf.namelist()
            # Prioridade máxima: relatorio_completo.json dentro do ZIP
            for candidate in names:
                if candidate.lower().endswith("relatorio_completo.json"):
                    data = json.loads(zf.read(candidate).decode("utf-8-sig"))
                    return parse_json_payload(data)
            # Fallback: qualquer JSON ou GeoJSON dentro do ZIP
            for candidate in names:
                if candidate.lower().endswith(".json") or candidate.lower().endswith(".geojson"):
                    data = json.loads(zf.read(candidate).decode("utf-8-sig"))
                    return parse_json_payload(data)
            # Fallback 2: CSVs dentro do ZIP
            all_pins: List[Dict[str, Any]] = []
            all_notes: List[Dict[str, Any]] = []
            all_tracks: List[Dict[str, Any]] = []
            for candidate in names:
                if candidate.lower().endswith(".csv"):
                    p, n, t = parse_csv_bytes(zf.read(candidate), candidate)
                    all_pins.extend(p)
                    all_notes.extend(n)
                    all_tracks.extend(t)
            return all_pins, all_notes, all_tracks

    # 2. CSV
    if lower.endswith(".csv"):
        return parse_csv_bytes(raw_bytes, file_name)

    # 3. JSON / GeoJSON
    text = raw_bytes.decode("utf-8-sig").strip()
    data = json.loads(text)
    return parse_json_payload(data)
