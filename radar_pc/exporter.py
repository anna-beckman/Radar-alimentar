"""Exportador consolidado do Radar Alimentar PC (CSV Excel PT-BR, JSON, GeoJSON e ZIP)."""

from __future__ import annotations

import csv
import io
import json
import zipfile
from datetime import datetime
from typing import Any, Dict, List

from database import haversine_meters


def _csv_bytes(headers: List[str], rows: List[List[Any]]) -> bytes:
    buf = io.StringIO()
    writer = csv.writer(buf, delimiter=";", quoting=csv.QUOTE_MINIMAL)
    writer.writerow(headers)
    for row in rows:
        writer.writerow(["" if v is None else str(v) for v in row])
    # UTF-8 com BOM para abrir acentos perfeitamente no Excel do Windows
    return ("\ufeff" + buf.getvalue()).encode("utf-8")


def build_pins_csv(state: Dict[str, Any]) -> bytes:
    headers = [
        "ID",
        "Ambiente",
        "Tipo",
        "TipoCodigo",
        "Questionario",
        "Quadra",
        "Rua",
        "Bairro",
        "Cidade",
        "Estado",
        "Latitude",
        "Longitude",
        "RegistradoEm",
        "QtdNotas",
    ]
    rows = []
    for p in state["pins"]:
        rows.append(
            [
                p["id"],
                p["environment_name"],
                p["type_label"],
                p["type_code"],
                "Sim" if p["has_questionnaire"] else "Não",
                p["block"],
                p["street"],
                p["neighborhood"],
                p["city"],
                p["state"],
                f"{p['latitude']:.6f}",
                f"{p['longitude']:.6f}",
                p["created_at"],
                len(p.get("notes", [])),
            ]
        )
    return _csv_bytes(headers, rows)


def build_questionnaires_csv(state: Dict[str, Any]) -> bytes:
    q_pins = [p for p in state["pins"] if p.get("answers")]
    question_cols: List[str] = []
    for p in q_pins:
        for a in p["answers"]:
            label = (a["question_text"] or a["question_id"]).strip()
            if label and label not in question_cols:
                question_cols.append(label)

    headers = [
        "PinID",
        "Ambiente",
        "Tipo",
        "Quadra",
        "Rua",
        "Latitude",
        "Longitude",
        "RegistradoEm",
        *question_cols,
        "NotasEstabelecimento",
    ]
    rows = []
    for p in q_pins:
        ans_map = {
            (a["question_text"] or a["question_id"]).strip(): a["answer_text"]
            for a in p["answers"]
        }
        note_txt = " | ".join(
            f"{n['title']}: {n['content']}" if n["title"] else n["content"]
            for n in p.get("notes", [])
        )
        rows.append(
            [
                p["id"],
                p["environment_name"],
                p["type_label"],
                p["block"],
                p["street"],
                f"{p['latitude']:.6f}",
                f"{p['longitude']:.6f}",
                p["created_at"],
                *[ans_map.get(col, "") for col in question_cols],
                note_txt,
            ]
        )
    return _csv_bytes(headers, rows)


def build_notes_csv(state: Dict[str, Any]) -> bytes:
    headers = [
        "ID",
        "Escopo",
        "Estabelecimento",
        "Quadra",
        "Rua",
        "Titulo",
        "Conteudo",
        "CriadaEm",
        "AtualizadaEm",
    ]
    scope_labels = {
        "establishment": "Estabelecimento",
        "street": "Rua",
        "block": "Quadra",
    }
    rows = []
    for n in state["notes"]:
        rows.append(
            [
                n["id"],
                scope_labels.get(n["scope"], n["scope"]),
                n["establishment_name"],
                n["block"],
                n["street"],
                n["title"],
                n["content"],
                n["created_at"],
                n["updated_at"],
            ]
        )
    return _csv_bytes(headers, rows)


def build_tracks_csv(state: Dict[str, Any]) -> bytes:
    headers = ["ID", "Quadra", "Rua", "Bairro", "Latitude", "Longitude", "RegistradoEm"]
    rows = [
        [
            t["id"],
            t["block"],
            t["street"],
            t["neighborhood"],
            f"{t['latitude']:.6f}",
            f"{t['longitude']:.6f}",
            t["recorded_at"],
        ]
        for t in state["track_points"]
    ]
    return _csv_bytes(headers, rows)


def build_full_json(state: Dict[str, Any]) -> bytes:
    payload = {
        "aplicativo": "Radar Alimentar PC (CAISANMapper)",
        "gerado_em": datetime.now().isoformat(timespec="seconds"),
        "resumo_geral": state["summary"],
        "estabelecimentos_pins": [
            {
                "id": p["id"],
                "ambiente": p["environment_name"],
                "tipo": p["type_label"],
                "tipo_codigo": p["type_code"],
                "possui_questionario": p["has_questionnaire"],
                "coordenadas": {"latitude": p["latitude"], "longitude": p["longitude"]},
                "endereco": {
                    "rua": p["street"],
                    "quadra": p["block"],
                    "bairro": p["neighborhood"],
                    "cidade": p["city"],
                    "estado": p["state"],
                    "endereco_completo": p["formatted_address"],
                    "localidade": p["locality_label"],
                },
                "respostas_questionario": [
                    {
                        "ordem": a["question_order"],
                        "pergunta_id": a["question_id"],
                        "pergunta": a["question_text"],
                        "tipo_pergunta": a["question_type"],
                        "resposta": a["answer_text"],
                    }
                    for a in p.get("answers", [])
                ],
                "registrado_em": p["created_at"],
            }
            for p in state["pins"]
        ],
        "notas": {
            "por_estabelecimento": [
                _note_to_json(n) for n in state["notes"] if n["scope"] == "establishment"
            ],
            "por_rua": [_note_to_json(n) for n in state["notes"] if n["scope"] == "street"],
            "por_quadra": [_note_to_json(n) for n in state["notes"] if n["scope"] == "block"],
        },
        "caminhos_percorridos": [
            {
                "id": t["id"],
                "coordenadas": {"latitude": t["latitude"], "longitude": t["longitude"]},
                "endereco": {
                    "rua": t["street"],
                    "quadra": t["block"],
                    "bairro": t["neighborhood"],
                    "cidade": t["city"],
                    "estado": t["state"],
                    "localidade": t["locality_label"],
                },
                "registrado_em": t["recorded_at"],
            }
            for t in state["track_points"]
        ],
    }
    return json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")


def _note_to_json(n: Dict[str, Any]) -> Dict[str, Any]:
    return {
        "id": n["id"],
        "escopo_codigo": n["scope"],
        "pin_id": n["pin_id"],
        "estabelecimento": n["establishment_name"],
        "titulo": n["title"],
        "conteudo": n["content"],
        "endereco": {
            "rua": n["street"],
            "quadra": n["block"],
            "bairro": n["neighborhood"],
            "cidade": n["city"],
            "estado": n["state"],
        },
        "criada_em": n["created_at"],
        "atualizada_em": n["updated_at"],
    }


def build_geojson(state: Dict[str, Any]) -> bytes:
    features: List[Dict[str, Any]] = []

    # Segmentos de trajeto
    tracks = state["track_points"]
    segments: List[List[Dict[str, Any]]] = []
    cur: List[Dict[str, Any]] = []
    for pt in tracks:
        if cur:
            dist = haversine_meters(
                cur[-1]["latitude"], cur[-1]["longitude"], pt["latitude"], pt["longitude"]
            )
            if dist > 150.0:
                if len(cur) >= 2:
                    segments.append(cur)
                cur = []
        cur.append(pt)
    if len(cur) >= 2:
        segments.append(cur)

    for idx, seg in enumerate(segments, start=1):
        features.append(
            {
                "type": "Feature",
                "geometry": {
                    "type": "LineString",
                    "coordinates": [[p["longitude"], p["latitude"]] for p in seg],
                },
                "properties": {
                    "camada": "caminho_percorrido",
                    "segmento": idx,
                    "quadra": seg[0]["block"],
                    "rua": seg[0]["street"],
                    "inicio": seg[0]["recorded_at"],
                    "fim": seg[-1]["recorded_at"],
                },
            }
        )

    for p in state["pins"]:
        features.append(
            {
                "type": "Feature",
                "geometry": {
                    "type": "Point",
                    "coordinates": [p["longitude"], p["latitude"]],
                },
                "properties": {
                    "camada": "estabelecimento",
                    "id": p["id"],
                    "ambiente": p["environment_name"],
                    "tipo": p["type_label"],
                    "tipo_codigo": p["type_code"],
                    "possui_questionario": p["has_questionnaire"],
                    "quadra": p["block"],
                    "rua": p["street"],
                    "bairro": p["neighborhood"],
                    "cidade": p["city"],
                    "estado": p["state"],
                    "registrado_em": p["created_at"],
                    "respostas_questionario": [
                        {"pergunta": a["question_text"], "resposta": a["answer_text"]}
                        for a in p.get("answers", [])
                    ],
                },
            }
        )

    fc = {"type": "FeatureCollection", "features": features}
    return json.dumps(fc, ensure_ascii=False, indent=2).encode("utf-8")


def build_zip_bundle(state: Dict[str, Any]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("relatorio_completo.json", build_full_json(state))
        zf.writestr("mapa_pesquisa.geojson", build_geojson(state))
        zf.writestr("planilhas/estabelecimentos_pins.csv", build_pins_csv(state))
        zf.writestr("planilhas/questionarios_planilha.csv", build_questionnaires_csv(state))
        zf.writestr("planilhas/notas_campo.csv", build_notes_csv(state))
        zf.writestr("planilhas/caminhos_percorridos.csv", build_tracks_csv(state))
    return buf.getvalue()
