"""Testes automatizados end-to-end do Radar Alimentar PC."""

from __future__ import annotations

import io
import json
import tempfile
import threading
import unittest
import urllib.request
import zipfile
from pathlib import Path

from database import RadarDatabase
from exporter import (
    build_full_json,
    build_geojson,
    build_pins_csv,
    build_questionnaires_csv,
    build_zip_bundle,
)
from importer import parse_uploaded_bytes
from qr_svg import generate_qr_matrix, generate_qr_svg
from server import RadarAppServer

SAMPLE_APP_JSON = {
    "aplicativo": "Radar Alimentar (CAISANMapper)",
    "gerado_em": "2026-12-11T19:00:00",
    "estabelecimentos_pins": [
        {
            "id": 1,
            "ambiente": "Praça",
            "tipo": "Saudável",
            "tipo_codigo": "saudavel",
            "possui_questionario": True,
            "coordenadas": {"latitude": -10.1654, "longitude": -48.3312},
            "endereco": {
                "rua": "Alameda 9",
                "quadra": "Quadra 403 Norte",
                "bairro": "Plano Diretor Norte",
                "cidade": "Palmas",
                "estado": "TO",
                "localidade": "Quadra 403 Norte, Alameda 9",
            },
            "respostas_questionario": [
                {
                    "ordem": 1,
                    "pergunta_id": "iluminacao_artificial",
                    "pergunta": "Há postes de iluminação artificial?",
                    "tipo_pergunta": "sim_nao",
                    "resposta": "Sim",
                },
                {
                    "ordem": 2,
                    "pergunta_id": "parquinho_infantil",
                    "pergunta": "Há área infantil?",
                    "tipo_pergunta": "sim_nao",
                    "resposta": "Não",
                },
            ],
            "registrado_em": "2026-12-11T10:00:00",
        },
        {
            "id": 2,
            "ambiente": "Feira livre",
            "tipo": "Saudável",
            "tipo_codigo": "saudavel",
            "possui_questionario": False,
            "coordenadas": {"latitude": -10.1660, "longitude": -48.3320},
            "endereco": {
                "rua": "Avenida JK",
                "quadra": "Quadra 104 Sul",
                "cidade": "Palmas",
                "estado": "TO",
            },
            "registrado_em": "2026-12-11T10:15:00",
        },
    ],
    "notas": {
        "por_estabelecimento": [
            {
                "id": 10,
                "escopo_codigo": "establishment",
                "pin_id": 1,
                "estabelecimento": "Praça",
                "titulo": "Iluminação",
                "conteudo": "Postes funcionando bem.",
                "endereco": {"quadra": "Quadra 403 Norte", "rua": "Alameda 9"},
                "criada_em": "2026-12-11T10:05:00",
            }
        ],
        "por_quadra": [
            {
                "id": 11,
                "escopo_codigo": "block",
                "titulo": "Perfil da quadra",
                "conteudo": "Boa arborização.",
                "endereco": {"quadra": "Quadra 403 Norte"},
                "criada_em": "2026-12-11T10:08:00",
            }
        ],
    },
    "caminhos_percorridos": [
        {
            "coordenadas": {"latitude": -10.1650, "longitude": -48.3310},
            "endereco": {"quadra": "Quadra 403 Norte", "rua": "Alameda 9"},
            "registrado_em": "2026-12-11T09:55:00",
        },
        {
            "coordenadas": {"latitude": -10.1658, "longitude": -48.3314},
            "endereco": {"quadra": "Quadra 403 Norte", "rua": "Alameda 9"},
            "registrado_em": "2026-12-11T10:02:00",
        },
    ],
}


class RadarPcTestSuite(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self._tmp.name) / "test_radar.db"
        self.db = RadarDatabase(self.db_path)

    def tearDown(self) -> None:
        self.db.close()
        self._tmp.cleanup()

    def test_qr_code_svg_offline(self) -> None:
        url = "http://192.168.137.1:8080/enviar"
        mat = generate_qr_matrix(url)
        self.assertGreaterEqual(len(mat), 25)
        self.assertEqual(len(mat), len(mat[0]))
        svg = generate_qr_svg(url)
        self.assertIn("<svg", svg)
        self.assertIn("<rect", svg)

    def test_import_dedup_edit_and_undo_redo(self) -> None:
        raw_json = json.dumps(SAMPLE_APP_JSON).encode("utf-8")
        pins, notes, tracks = parse_uploaded_bytes(raw_json, "relatorio_completo.json")
        self.assertEqual(len(pins), 2)
        self.assertEqual(len(notes), 2)
        self.assertEqual(len(tracks), 2)

        # 1. Primeira importação
        res1 = self.db.import_bundle(
            pins=pins, notes=notes, track_points=tracks, label="Coleta Manhã"
        )
        self.assertEqual(res1["pins_added"], 2)
        self.assertEqual(res1["notes_added"], 2)
        self.assertEqual(res1["tracks_added"], 2)

        # 2. Segunda importação igual -> 0 duplicados adicionados!
        res2 = self.db.import_bundle(
            pins=pins, notes=notes, track_points=tracks, label="Coleta Repetida"
        )
        self.assertEqual(res2["pins_added"], 0)
        self.assertEqual(res2["pins_skipped"], 2)
        self.assertEqual(res2["notes_added"], 0)
        self.assertEqual(res2["tracks_added"], 0)

        # 3. Editar pin e resposta de questionário
        state = self.db.get_full_state()
        praca = next(p for p in state["pins"] if p["environment_name"] == "Praça")
        self.db.update_pin(
            praca["id"],
            {
                "environment_name": "Praça Central",
                "block": "Quadra 405 Norte",
                "answers": [
                    {
                        "question_order": 1,
                        "question_id": "iluminacao_artificial",
                        "question_text": "Há postes de iluminação artificial?",
                        "question_type": "sim_nao",
                        "answer_text": "Não",
                    }
                ],
            },
        )
        edited = next(p for p in self.db.get_full_state()["pins"] if p["id"] == praca["id"])
        self.assertEqual(edited["environment_name"], "Praça Central")
        self.assertEqual(edited["block"], "Quadra 405 Norte")
        self.assertEqual(edited["answers"][0]["answer_text"], "Não")

        # 4. Desfazer (Ctrl+Z) restaura nome, quadra e respostas anteriores!
        undo_res = self.db.undo()
        self.assertTrue(undo_res["ok"])
        restored = next(p for p in self.db.get_full_state()["pins"] if p["id"] == praca["id"])
        self.assertEqual(restored["environment_name"], "Praça")
        self.assertEqual(restored["block"], "Quadra 403 Norte")
        self.assertEqual(len(restored["answers"]), 2)
        self.assertEqual(restored["answers"][0]["answer_text"], "Sim")

        # 5. Refazer (Ctrl+Y) reaplica a edição!
        redo_res = self.db.redo()
        self.assertTrue(redo_res["ok"])
        reapplied = next(p for p in self.db.get_full_state()["pins"] if p["id"] == praca["id"])
        self.assertEqual(reapplied["environment_name"], "Praça Central")

        # 6. Excluir pin -> Desfazer traz de volta!
        self.db.delete_pin(praca["id"])
        self.assertEqual(self.db.get_full_state()["summary"]["total_pins"], 1)
        self.db.undo()
        self.assertEqual(self.db.get_full_state()["summary"]["total_pins"], 2)

        # 7. Exportadores (CSV, JSON, GeoJSON, ZIP)
        st = self.db.get_full_state()
        self.assertIn("Feira livre", build_pins_csv(st).decode("utf-8-sig"))
        self.assertIn("iluminação artificial", build_questionnaires_csv(st).decode("utf-8-sig"))
        geo = json.loads(build_geojson(st).decode("utf-8"))
        self.assertEqual(geo["type"], "FeatureCollection")
        zip_bytes = build_zip_bundle(st)
        with zipfile.ZipFile(io.BytesIO(zip_bytes)) as zf:
            names = set(zf.namelist())
            self.assertIn("relatorio_completo.json", names)
            self.assertIn("mapa_pesquisa.geojson", names)
            self.assertIn("planilhas/estabelecimentos_pins.csv", names)
            self.assertIn("planilhas/questionarios_planilha.csv", names)

        # 8. Reimportar o ZIP gerado em um banco novo
        zp, zn, zt = parse_uploaded_bytes(zip_bytes, "coleta.zip")
        self.assertEqual(len(zp), 2)
        self.assertEqual(len(zn), 2)
        self.assertEqual(len(zt), 2)

    def test_http_server_end_to_end(self) -> None:
        base_dir = Path(__file__).resolve().parent
        srv = RadarAppServer(("127.0.0.1", 0), db=self.db, base_dir=base_dir)
        port = srv.server_address[1]
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            base_url = f"http://127.0.0.1:{port}"

            # Dashboard HTML e Página Mobile /enviar
            with urllib.request.urlopen(f"{base_url}/") as r:
                self.assertEqual(r.status, 200)
                self.assertIn("Radar Alimentar PC", r.read().decode("utf-8"))
            with urllib.request.urlopen(f"{base_url}/enviar") as r:
                self.assertEqual(r.status, 200)
                self.assertIn("Colar JSON", r.read().decode("utf-8"))
            with urllib.request.urlopen(f"{base_url}/api/qr.svg") as r:
                self.assertEqual(r.status, 200)
                self.assertIn("<svg", r.read().decode("utf-8"))

            # POST /api/import-json (simulando colar no iPhone/Android)
            req = urllib.request.Request(
                f"{base_url}/api/import-json",
                data=json.dumps(
                    {"raw_json": json.dumps(SAMPLE_APP_JSON), "label": "Celular 1"}
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req) as r:
                body = json.loads(r.read().decode("utf-8"))
                self.assertTrue(body["ok"])
                self.assertEqual(body["pins_added"], 2)

            # GET /api/state
            with urllib.request.urlopen(f"{base_url}/api/state") as r:
                st = json.loads(r.read().decode("utf-8"))
                self.assertEqual(st["summary"]["total_pins"], 2)
                self.assertTrue(st["history"]["can_undo"])

            # POST /api/undo desfaz a importação inteira
            req_undo = urllib.request.Request(f"{base_url}/api/undo", method="POST")
            with urllib.request.urlopen(req_undo) as r:
                undo_body = json.loads(r.read().decode("utf-8"))
                self.assertTrue(undo_body["ok"])
            with urllib.request.urlopen(f"{base_url}/api/state") as r:
                st = json.loads(r.read().decode("utf-8"))
                self.assertEqual(st["summary"]["total_pins"], 0)

            # POST /api/redo restaura a importação
            req_redo = urllib.request.Request(f"{base_url}/api/redo", method="POST")
            with urllib.request.urlopen(req_redo) as r:
                self.assertTrue(json.loads(r.read().decode("utf-8"))["ok"])

            # GET /api/export/zip
            with urllib.request.urlopen(f"{base_url}/api/export/zip") as r:
                self.assertEqual(r.status, 200)
                zbytes = r.read()
                self.assertEqual(zbytes[:4], b"PK\x03\x04")
        finally:
            srv.shutdown()
            srv.server_close()


if __name__ == "__main__":
    unittest.main()
