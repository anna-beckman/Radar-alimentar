import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';

class ExportSaveResult {
  const ExportSaveResult({
    required this.filePaths,
    required this.shared,
    this.shareError,
  });

  final List<String> filePaths;
  final bool shared;
  final String? shareError;

  String get primaryPath => filePaths.isNotEmpty ? filePaths.first : '';
}

class LocalitySummaryData {
  const LocalitySummaryData({
    required this.name,
    required this.pins,
    required this.trackPoints,
    required this.notes,
    required this.distanceMeters,
    required this.subLocations,
  });

  final String name;
  final List<EstablishmentPin> pins;
  final List<TrackPoint> trackPoints;
  final List<FieldNote> notes;
  final double distanceMeters;
  final List<String> subLocations;

  int countByType(EstablishmentType type) =>
      pins.where((p) => p.type == type).length;

  int get questionnaireCount => pins
      .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
      .length;
}

class QuestionFrequencyStat {
  const QuestionFrequencyStat({
    required this.questionKey,
    required this.questionText,
    required this.questionType,
    required this.counts,
    required this.openResponses,
    required this.totalResponses,
  });

  final String questionKey;
  final String questionText;
  final QuestionType questionType;
  final Map<String, int> counts;
  final List<OpenQuestionResponse> openResponses;
  final int totalResponses;
}

class OpenQuestionResponse {
  const OpenQuestionResponse({
    required this.environmentName,
    required this.type,
    required this.locality,
    required this.answer,
    required this.createdAt,
  });

  final String environmentName;
  final EstablishmentType type;
  final String locality;
  final String answer;
  final DateTime createdAt;
}

class ReportExportService {
  const ReportExportService();

  static const Distance _distance = Distance();
  static const double maxContinuousSegmentMeters = 300.0;

  /// Divide pontos de trajeto em trechos contínuos (evita linhas retas entre saltos > 300m).
  static List<List<TrackPoint>> splitTrackSegments(List<TrackPoint> points) {
    if (points.isEmpty) return const [];
    final segments = <List<TrackPoint>>[];
    var current = <TrackPoint>[points.first];

    for (var i = 1; i < points.length; i++) {
      final segMeters = _distance.as(
        LengthUnit.Meter,
        points[i - 1].latLng,
        points[i].latLng,
      );
      if (segMeters > maxContinuousSegmentMeters) {
        segments.add(current);
        current = <TrackPoint>[points[i]];
      } else {
        current.add(points[i]);
      }
    }
    if (current.isNotEmpty) {
      segments.add(current);
    }
    return segments;
  }

  static double calculateDistanceMeters(List<TrackPoint> points) {
    if (points.length < 2) return 0;
    double total = 0;
    for (var i = 1; i < points.length; i++) {
      final segment = _distance.as(
        LengthUnit.Meter,
        points[i - 1].latLng,
        points[i].latLng,
      );
      if (segment <= maxContinuousSegmentMeters) {
        total += segment;
      }
    }
    return total;
  }

  static String formatDistance(double meters) {
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(2)} km';
    }
    return '${meters.toStringAsFixed(0)} m';
  }

  static String formatDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}/${two(dt.month)}/${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  static String _fileTimestamp() {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  static String sanitizeFileName(String raw) {
    final normalized = AddressInfo.normalizeForSearch(raw);
    final cleaned = normalized
        .replaceAll(RegExp(r'[^a-z0-9_\-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'relatorio' : cleaned;
  }

  /// Agrupa pins, trajetos e notas por Quadra ou por Rua.
  static List<LocalitySummaryData> buildLocalitySummaries({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    required bool byBlock,
  }) {
    String keyForAddress(AddressInfo a) =>
        byBlock ? a.effectiveBlock : a.effectiveStreet;
    String secondaryForAddress(AddressInfo a) =>
        byBlock ? a.street.trim() : a.block.trim();

    final pinsMap = <String, List<EstablishmentPin>>{};
    final tracksMap = <String, List<TrackPoint>>{};
    final notesMap = <String, List<FieldNote>>{};
    final allKeys = <String>{};

    for (final pin in pins) {
      final k = keyForAddress(pin.address);
      allKeys.add(k);
      pinsMap.putIfAbsent(k, () => []).add(pin);
    }

    for (final pt in trackPoints) {
      final k = keyForAddress(pt.address);
      allKeys.add(k);
      tracksMap.putIfAbsent(k, () => []).add(pt);
    }

    for (final note in notes) {
      final matchesScope = byBlock
          ? (note.scope == NoteScope.block ||
              note.address.block.trim().isNotEmpty)
          : (note.scope == NoteScope.street ||
              note.address.street.trim().isNotEmpty);
      if (!matchesScope) continue;
      final k = keyForAddress(note.address);
      allKeys.add(k);
      notesMap.putIfAbsent(k, () => []).add(note);
    }

    final fallback = byBlock ? 'Sem quadra' : 'Sem rua';
    final sortedKeys = allKeys.toList()
      ..sort((a, b) {
        if (a == fallback) return 1;
        if (b == fallback) return -1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });

    return sortedKeys.map((key) {
      final gPins = pinsMap[key] ?? const [];
      final gTracks = tracksMap[key] ?? const [];
      final gNotes = notesMap[key] ?? const [];
      final subs = <String>{};
      for (final p in gPins) {
        final s = secondaryForAddress(p.address);
        if (s.isNotEmpty) subs.add(s);
      }
      for (final t in gTracks) {
        final s = secondaryForAddress(t.address);
        if (s.isNotEmpty) subs.add(s);
      }
      for (final n in gNotes) {
        final s = secondaryForAddress(n.address);
        if (s.isNotEmpty) subs.add(s);
      }

      return LocalitySummaryData(
        name: key,
        pins: gPins,
        trackPoints: gTracks,
        notes: gNotes,
        distanceMeters: calculateDistanceMeters(gTracks),
        subLocations: subs.toList()..sort(),
      );
    }).toList();
  }

  /// Retorna notas associadas a um estabelecimento (diretas, da rua e da quadra).
  static List<FieldNote> relatedNotesForPin(
    EstablishmentPin pin,
    List<FieldNote> allNotes, {
    required NoteScope scope,
  }) {
    switch (scope) {
      case NoteScope.establishment:
        return allNotes
            .where((n) => n.scope == NoteScope.establishment && n.pinId == pin.id)
            .toList();
      case NoteScope.street:
        final pinStreet = AddressInfo.normalizeForSearch(pin.address.street);
        if (pinStreet.isEmpty) return const [];
        return allNotes.where((n) {
          if (n.scope != NoteScope.street) return false;
          final nStreet = AddressInfo.normalizeForSearch(n.address.street);
          if (nStreet != pinStreet) return false;
          final pinBlock = AddressInfo.normalizeForSearch(pin.address.block);
          final nBlock = AddressInfo.normalizeForSearch(n.address.block);
          return nBlock.isEmpty || pinBlock.isEmpty || nBlock == pinBlock;
        }).toList();
      case NoteScope.block:
        final pinBlock = AddressInfo.normalizeForSearch(pin.address.block);
        if (pinBlock.isEmpty) return const [];
        return allNotes.where((n) {
          if (n.scope != NoteScope.block) return false;
          return AddressInfo.normalizeForSearch(n.address.block) == pinBlock;
        }).toList();
    }
  }

  /// Calcula estatísticas de frequência de todas as perguntas nos pins com questionário.
  static List<QuestionFrequencyStat> computeQuestionStats(
    List<EstablishmentPin> questionnairePins,
  ) {
    final questionOrder = <String>[];
    final questionTextMap = <String, String>{};
    final questionTypeMap = <String, QuestionType>{};
    final countsMap = <String, Map<String, int>>{};
    final openMap = <String, List<OpenQuestionResponse>>{};
    final totalMap = <String, int>{};

    for (final pin in questionnairePins) {
      for (final answer in pin.questionnaireAnswers) {
        final key = answer.questionText.trim().isNotEmpty
            ? '${answer.questionType.dbValue}::${answer.questionText.trim()}'
            : '${answer.questionType.dbValue}::${answer.questionId}';

        if (!questionTextMap.containsKey(key)) {
          questionOrder.add(key);
          questionTextMap[key] = answer.questionText.trim().isNotEmpty
              ? answer.questionText.trim()
              : answer.questionId;
          questionTypeMap[key] = answer.questionType;
          countsMap[key] = <String, int>{};
          openMap[key] = <OpenQuestionResponse>[];
          totalMap[key] = 0;
        }

        final cleanAnswer = answer.answerText.trim();
        totalMap[key] = (totalMap[key] ?? 0) + 1;

        if (answer.questionType == QuestionType.texto) {
          if (cleanAnswer.isNotEmpty) {
            openMap[key]!.add(
              OpenQuestionResponse(
                environmentName: pin.environmentName,
                type: pin.type,
                locality: pin.address.localityLabel,
                answer: cleanAnswer,
                createdAt: pin.createdAt,
              ),
            );
          }
        } else {
          final bucket = cleanAnswer.isNotEmpty ? cleanAnswer : 'Não respondida';
          countsMap[key]![bucket] = (countsMap[key]![bucket] ?? 0) + 1;
        }
      }
    }

    return questionOrder.map((key) {
      final sortedEntries = countsMap[key]!.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return QuestionFrequencyStat(
        questionKey: key,
        questionText: questionTextMap[key]!,
        questionType: questionTypeMap[key]!,
        counts: Map<String, int>.fromEntries(sortedEntries),
        openResponses: openMap[key]!,
        totalResponses: totalMap[key] ?? 0,
      );
    }).toList();
  }

  /// Gera JSON completo com TODAS as informações da pesquisa.
  static Map<String, Object?> buildFullReportPayload({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    String? filterDescription,
  }) {
    final blocks = buildLocalitySummaries(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      byBlock: true,
    );
    final streets = buildLocalitySummaries(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      byBlock: false,
    );
    final questionnairePins = pins
        .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
        .toList();
    final totalDistance = calculateDistanceMeters(trackPoints);

    return {
      'aplicativo': 'Radar Alimentar (CAISANMapper)',
      'gerado_em': DateTime.now().toIso8601String(),
      if (filterDescription != null && filterDescription.isNotEmpty)
        'filtro_aplicado': filterDescription,
      'resumo_geral': {
        'total_estabelecimentos_pins': pins.length,
        'saudaveis':
            pins.where((p) => p.type == EstablishmentType.saudavel).length,
        'mistos': pins.where((p) => p.type == EstablishmentType.misto).length,
        'nao_saudaveis':
            pins.where((p) => p.type == EstablishmentType.naoSaudavel).length,
        'total_questionarios': questionnairePins.length,
        'total_notas': notes.length,
        'notas_por_estabelecimento':
            notes.where((n) => n.scope == NoteScope.establishment).length,
        'notas_por_rua': notes.where((n) => n.scope == NoteScope.street).length,
        'notas_por_quadra':
            notes.where((n) => n.scope == NoteScope.block).length,
        'total_quadras': blocks.length,
        'total_ruas': streets.length,
        'total_pontos_trajeto': trackPoints.length,
        'distancia_total_metros':
            double.parse(totalDistance.toStringAsFixed(1)),
      },
      'quadras': blocks.map((g) {
        return {
          'quadra': g.name,
          'ruas_associadas': g.subLocations,
          'total_pins': g.pins.length,
          'saudaveis': g.countByType(EstablishmentType.saudavel),
          'mistos': g.countByType(EstablishmentType.misto),
          'nao_saudaveis': g.countByType(EstablishmentType.naoSaudavel),
          'total_questionarios': g.questionnaireCount,
          'total_notas': g.notes.length,
          'pontos_trajeto': g.trackPoints.length,
          'distancia_metros': double.parse(g.distanceMeters.toStringAsFixed(1)),
          'notas': g.notes.map((n) => n.toExportJson()).toList(),
          'pins': g.pins.map((p) => p.toExportJson()).toList(),
        };
      }).toList(),
      'ruas': streets.map((g) {
        return {
          'rua': g.name,
          'quadras_associadas': g.subLocations,
          'total_pins': g.pins.length,
          'saudaveis': g.countByType(EstablishmentType.saudavel),
          'mistos': g.countByType(EstablishmentType.misto),
          'nao_saudaveis': g.countByType(EstablishmentType.naoSaudavel),
          'total_questionarios': g.questionnaireCount,
          'total_notas': g.notes.length,
          'pontos_trajeto': g.trackPoints.length,
          'distancia_metros': double.parse(g.distanceMeters.toStringAsFixed(1)),
          'notas': g.notes.map((n) => n.toExportJson()).toList(),
          'pins': g.pins.map((p) => p.toExportJson()).toList(),
        };
      }).toList(),
      'estabelecimentos_pins': pins.map((pin) {
        final estNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.establishment,
        );
        final streetNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.street,
        );
        final blockNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.block,
        );
        return {
          ...pin.toExportJson(),
          'notas_estabelecimento':
              estNotes.map((n) => n.toExportJson()).toList(),
          'notas_rua': streetNotes.map((n) => n.toExportJson()).toList(),
          'notas_quadra': blockNotes.map((n) => n.toExportJson()).toList(),
        };
      }).toList(),
      'questionarios': questionnairePins.map((pin) {
        final estNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.establishment,
        );
        final streetNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.street,
        );
        final blockNotes = relatedNotesForPin(
          pin,
          notes,
          scope: NoteScope.block,
        );
        return {
          'pin_id': pin.id,
          'ambiente': pin.environmentName,
          'tipo': pin.type.label,
          'coordenadas': {
            'latitude': pin.latitude,
            'longitude': pin.longitude,
          },
          'endereco': pin.address.toJson(),
          'registrado_em': pin.createdAt.toIso8601String(),
          'respostas':
              pin.questionnaireAnswers.map((a) => a.toJson()).toList(),
          'notas_estabelecimento':
              estNotes.map((n) => n.toExportJson()).toList(),
          'notas_rua': streetNotes.map((n) => n.toExportJson()).toList(),
          'notas_quadra': blockNotes.map((n) => n.toExportJson()).toList(),
        };
      }).toList(),
      'notas': {
        'por_estabelecimento': notes
            .where((n) => n.scope == NoteScope.establishment)
            .map((n) => n.toExportJson())
            .toList(),
        'por_rua': notes
            .where((n) => n.scope == NoteScope.street)
            .map((n) => n.toExportJson())
            .toList(),
        'por_quadra': notes
            .where((n) => n.scope == NoteScope.block)
            .map((n) => n.toExportJson())
            .toList(),
      },
      'caminhos_percorridos': trackPoints.map((pt) {
        return {
          if (pt.id != null) 'id': pt.id,
          'latitude': pt.latitude,
          'longitude': pt.longitude,
          'localidade': pt.effectiveLocality,
          'endereco': pt.address.toJson(),
          'registrado_em': pt.recordedAt.toIso8601String(),
        };
      }).toList(),
    };
  }

  static String buildFullJsonString({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    String? filterDescription,
  }) {
    final payload = buildFullReportPayload(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      filterDescription: filterDescription,
    );
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Gera GeoJSON (RFC 7946) para QGIS, ArcGIS, Google Earth e análises espaciais.
  static String buildGeoJsonString({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
  }) {
    final features = <Map<String, Object?>>[];

    // 1. Caminhos percorridos como LineStrings
    final segments = splitTrackSegments(trackPoints);
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.length < 2) continue;
      final dist = calculateDistanceMeters(seg);
      features.add({
        'type': 'Feature',
        'geometry': {
          'type': 'LineString',
          'coordinates': seg.map((p) => [p.longitude, p.latitude]).toList(),
        },
        'properties': {
          'camada': 'caminho_percorrido',
          'trecho': i + 1,
          'pontos': seg.length,
          'distancia_metros': double.parse(dist.toStringAsFixed(1)),
          'inicio': seg.first.recordedAt.toIso8601String(),
          'fim': seg.last.recordedAt.toIso8601String(),
          'quadra_inicial': seg.first.address.block,
          'rua_inicial': seg.first.address.street,
        },
      });
    }

    // 2. Estabelecimentos / Pins como Points
    for (final pin in pins) {
      final estNotes =
          relatedNotesForPin(pin, notes, scope: NoteScope.establishment);
      features.add({
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [pin.longitude, pin.latitude],
        },
        'properties': {
          'camada': 'estabelecimento',
          'id': pin.id,
          'ambiente': pin.environmentName,
          'tipo': pin.type.label,
          'tipo_codigo': pin.type.dbValue,
          'quadra': pin.address.block,
          'rua': pin.address.street,
          'bairro': pin.address.neighborhood,
          'endereco': pin.address.displayAddress,
          'possui_questionario':
              pin.hasQuestionnaire || pin.questionnaireAnswers.isNotEmpty,
          'qtd_notas': estNotes.length,
          'notas': estNotes.map((n) => n.summaryText).join(' | '),
          'respostas': {
            for (final a in pin.questionnaireAnswers)
              a.questionText: a.answerText,
          },
          'registrado_em': pin.createdAt.toIso8601String(),
        },
      });
    }

    // 3. Notas georreferenciadas (rua/quadra)
    for (final note in notes) {
      if (note.latitude == null || note.longitude == null) continue;
      features.add({
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [note.longitude!, note.latitude!],
        },
        'properties': {
          'camada': 'nota_campo',
          'id': note.id,
          'escopo': note.scope.label,
          'alvo': note.targetLabel,
          'titulo': note.title,
          'conteudo': note.content,
          'quadra': note.address.block,
          'rua': note.address.street,
          'criado_em': note.createdAt.toIso8601String(),
        },
      });
    }

    final collection = {
      'type': 'FeatureCollection',
      'features': features,
    };
    return const JsonEncoder.withIndent('  ').convert(collection);
  }

  static String _csvCell(Object? value) {
    final text = (value ?? '').toString().replaceAll('\r\n', '\n');
    if (text.contains(',') ||
        text.contains(';') ||
        text.contains('"') ||
        text.contains('\n')) {
      return '"${text.replaceAll('"', '""')}"';
    }
    return text;
  }

  static String _buildCsv(List<List<Object?>> rows) {
    // UTF-8 BOM para Excel abrir acentos em português perfeitamente
    final buffer = StringBuffer('\uFEFF');
    for (final row in rows) {
      buffer.writeln(row.map(_csvCell).join(','));
    }
    return buffer.toString();
  }

  /// Gera TSV (separado por TAB) para colar diretamente no Excel / Google Sheets.
  static String buildQuestionnaireSpreadsheetTsv({
    required List<EstablishmentPin> questionnairePins,
    required List<FieldNote> allNotes,
  }) {
    final table = _buildQuestionnaireMatrix(
      questionnairePins: questionnairePins,
      allNotes: allNotes,
    );
    return table
        .map(
          (row) => row
              .map(
                (cell) => (cell ?? '')
                    .toString()
                    .replaceAll('\t', ' ')
                    .replaceAll('\r\n', ' | ')
                    .replaceAll('\n', ' | '),
              )
              .join('\t'),
        )
        .join('\n');
  }

  static List<String> extractUniqueQuestionHeaders(
    List<EstablishmentPin> questionnairePins,
  ) {
    final headers = <String>[];
    final seen = <String>{};
    for (final pin in questionnairePins) {
      for (final a in pin.questionnaireAnswers) {
        final label = a.questionText.trim().isNotEmpty
            ? a.questionText.trim()
            : a.questionId;
        if (seen.add(label)) {
          headers.add(label);
        }
      }
    }
    return headers;
  }

  static List<List<Object?>> _buildQuestionnaireMatrix({
    required List<EstablishmentPin> questionnairePins,
    required List<FieldNote> allNotes,
  }) {
    final questionHeaders = extractUniqueQuestionHeaders(questionnairePins);

    final rows = <List<Object?>>[
      [
        'ID Pin',
        'Data/Hora',
        'Ambiente',
        'Classificacao',
        'Quadra',
        'Rua',
        'Bairro',
        'Cidade',
        'UF',
        'Endereco Completo',
        'Latitude',
        'Longitude',
        'Notas do Estabelecimento',
        'Notas da Rua',
        'Notas da Quadra',
        ...questionHeaders,
      ],
    ];

    for (final pin in questionnairePins) {
      final answerMap = <String, String>{};
      for (final a in pin.questionnaireAnswers) {
        final label = a.questionText.trim().isNotEmpty
            ? a.questionText.trim()
            : a.questionId;
        answerMap[label] = a.answerText.trim();
      }

      final estNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.establishment)
              .map((n) => n.summaryText)
              .join(' | ');
      final streetNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.street)
              .map((n) => n.summaryText)
              .join(' | ');
      final blockNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.block)
              .map((n) => n.summaryText)
              .join(' | ');

      rows.add([
        pin.id ?? '',
        formatDateTime(pin.createdAt),
        pin.environmentName,
        pin.type.label,
        pin.address.block,
        pin.address.street,
        pin.address.neighborhood,
        pin.address.city,
        pin.address.state,
        pin.address.displayAddress,
        pin.latitude.toStringAsFixed(6),
        pin.longitude.toStringAsFixed(6),
        estNotes,
        streetNotes,
        blockNotes,
        for (final header in questionHeaders) answerMap[header] ?? '',
      ]);
    }

    return rows;
  }

  /// Planilha CSV completa de questionários + notas vinculadas.
  static String buildQuestionnaireSpreadsheetCsv({
    required List<EstablishmentPin> questionnairePins,
    required List<FieldNote> allNotes,
  }) {
    return _buildCsv(
      _buildQuestionnaireMatrix(
        questionnairePins: questionnairePins,
        allNotes: allNotes,
      ),
    );
  }

  /// Planilha CSV de todos os estabelecimentos / pins.
  static String buildPinsCsv({
    required List<EstablishmentPin> pins,
    required List<FieldNote> allNotes,
  }) {
    final rows = <List<Object?>>[
      [
        'ID Pin',
        'Data/Hora',
        'Ambiente',
        'Tipo',
        'Quadra',
        'Rua',
        'Bairro',
        'Cidade',
        'UF',
        'Endereco Completo',
        'Latitude',
        'Longitude',
        'Possui Questionario',
        'Qtd Respostas',
        'Qtd Notas',
        'Notas do Estabelecimento',
        'Notas da Rua',
        'Notas da Quadra',
      ],
    ];

    for (final pin in pins) {
      final estNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.establishment);
      final streetNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.street);
      final blockNotes =
          relatedNotesForPin(pin, allNotes, scope: NoteScope.block);

      rows.add([
        pin.id ?? '',
        formatDateTime(pin.createdAt),
        pin.environmentName,
        pin.type.label,
        pin.address.block,
        pin.address.street,
        pin.address.neighborhood,
        pin.address.city,
        pin.address.state,
        pin.address.displayAddress,
        pin.latitude.toStringAsFixed(6),
        pin.longitude.toStringAsFixed(6),
        (pin.hasQuestionnaire || pin.questionnaireAnswers.isNotEmpty)
            ? 'Sim'
            : 'Não',
        pin.questionnaireAnswers.length,
        estNotes.length,
        estNotes.map((n) => n.summaryText).join(' | '),
        streetNotes.map((n) => n.summaryText).join(' | '),
        blockNotes.map((n) => n.summaryText).join(' | '),
      ]);
    }
    return _buildCsv(rows);
  }

  /// Planilha CSV de todas as notas de campo (Estabelecimento, Rua, Quadra).
  static String buildNotesCsv(List<FieldNote> notes) {
    final rows = <List<Object?>>[
      [
        'ID Nota',
        'Escopo',
        'Alvo',
        'ID Pin',
        'Estabelecimento',
        'Quadra',
        'Rua',
        'Bairro',
        'Titulo',
        'Conteudo',
        'Latitude',
        'Longitude',
        'Criado Em',
        'Atualizado Em',
      ],
    ];

    for (final note in notes) {
      rows.add([
        note.id ?? '',
        note.scope.label,
        note.targetLabel,
        note.pinId ?? '',
        note.establishmentName,
        note.address.block,
        note.address.street,
        note.address.neighborhood,
        note.title,
        note.content,
        note.latitude?.toStringAsFixed(6) ?? '',
        note.longitude?.toStringAsFixed(6) ?? '',
        formatDateTime(note.createdAt),
        formatDateTime(note.updatedAt),
      ]);
    }
    return _buildCsv(rows);
  }

  /// Planilha CSV de todos os pontos do caminho percorrido.
  static String buildTrackPointsCsv(List<TrackPoint> trackPoints) {
    final rows = <List<Object?>>[
      [
        'ID',
        'Data/Hora',
        'Quadra',
        'Rua',
        'Bairro',
        'Localidade',
        'Latitude',
        'Longitude',
        'Segmento (m)',
        'Distancia Acumulada (m)',
      ],
    ];

    double cumulative = 0;
    for (var i = 0; i < trackPoints.length; i++) {
      final pt = trackPoints[i];
      double seg = 0;
      if (i > 0) {
        final d = _distance.as(
          LengthUnit.Meter,
          trackPoints[i - 1].latLng,
          pt.latLng,
        );
        if (d <= maxContinuousSegmentMeters) {
          seg = d;
          cumulative += d;
        }
      }
      rows.add([
        pt.id ?? '',
        formatDateTime(pt.recordedAt),
        pt.address.block,
        pt.address.street,
        pt.address.neighborhood,
        pt.effectiveLocality,
        pt.latitude.toStringAsFixed(6),
        pt.longitude.toStringAsFixed(6),
        seg.toStringAsFixed(1),
        cumulative.toStringAsFixed(1),
      ]);
    }
    return _buildCsv(rows);
  }

  /// Planilha CSV de resumo por Quadra ou por Rua.
  static String buildLocalitySummaryCsv({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    required bool byBlock,
  }) {
    final summaries = buildLocalitySummaries(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      byBlock: byBlock,
    );

    final rows = <List<Object?>>[
      [
        byBlock ? 'Quadra' : 'Rua',
        byBlock ? 'Ruas Associadas' : 'Quadras Associadas',
        'Total Pins',
        'Saudaveis',
        'Mistos',
        'Nao Saudaveis',
        'Questionarios',
        'Notas',
        'Pontos Trajeto',
        'Distancia Percorrida (m)',
      ],
    ];

    for (final s in summaries) {
      rows.add([
        s.name,
        s.subLocations.join(' | '),
        s.pins.length,
        s.countByType(EstablishmentType.saudavel),
        s.countByType(EstablishmentType.misto),
        s.countByType(EstablishmentType.naoSaudavel),
        s.questionnaireCount,
        s.notes.length,
        s.trackPoints.length,
        s.distanceMeters.toStringAsFixed(1),
      ]);
    }
    return _buildCsv(rows);
  }

  /// Sanitiza texto para a fonte padrão Latin-1/WinAnsi do pacote `pdf`.
  static String _pdfSafe(String input) {
    final replaced = input
        .replaceAll('\u2022', '-')
        .replaceAll('\u2013', '-')
        .replaceAll('\u2014', '-')
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201C', '"')
        .replaceAll('\u201D', '"')
        .replaceAll('\u2026', '...')
        .replaceAll('\u00A0', ' ');
    final buffer = StringBuffer();
    for (final rune in replaced.runes) {
      if (rune == 10 || rune == 13 || (rune >= 32 && rune <= 255)) {
        buffer.writeCharCode(rune);
      } else {
        buffer.write(' ');
      }
    }
    return buffer.toString();
  }

  /// Gera PDF completo da pesquisa (quadras, ruas, pins, questionários, notas, caminhos e imagens opcionais).
  static Future<Uint8List> buildFullReportPdf({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    String title = 'Relatório Final de Pesquisa - Radar Alimentar',
    String? filterDescription,
    Map<String, Uint8List> embeddedImages = const {},
  }) async {
    final doc = pw.Document();
    final blocks = buildLocalitySummaries(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      byBlock: true,
    );
    final streets = buildLocalitySummaries(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      byBlock: false,
    );
    final totalDistance = calculateDistanceMeters(trackPoints);
    final qPins = pins
        .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
        .toList();
    final saudaveis =
        pins.where((p) => p.type == EstablishmentType.saudavel).length;
    final mistos = pins.where((p) => p.type == EstablishmentType.misto).length;
    final naoSaudaveis =
        pins.where((p) => p.type == EstablishmentType.naoSaudavel).length;

    pw.Widget sectionHeading(String text) {
      return pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              _pdfSafe(text),
              style: pw.TextStyle(
                fontSize: 13,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#1B5E20'),
              ),
            ),
            pw.Divider(color: PdfColor.fromHex('#A5D6A7'), thickness: 1),
          ],
        ),
      );
    }

    pw.Widget kpiBox(String label, String value, String colorHex) {
      return pw.Expanded(
        child: pw.Container(
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: PdfColors.grey300),
            borderRadius: pw.BorderRadius.circular(6),
            color: PdfColors.grey50,
          ),
          child: pw.Column(
            children: [
              pw.Text(
                _pdfSafe(value),
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex(colorHex),
                ),
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                _pdfSafe(label),
                style: const pw.TextStyle(
                  fontSize: 8.5,
                  color: PdfColors.grey700,
                ),
                textAlign: pw.TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            _pdfSafe(
              'Radar Alimentar (CAISANMapper) - Página ${ctx.pageNumber} de ${ctx.pagesCount}',
            ),
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
        ),
        build: (context) {
          return [
            pw.Container(
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromHex('#E8F5E9'),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    _pdfSafe(title),
                    style: pw.TextStyle(
                      fontSize: 16,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColor.fromHex('#1B5E20'),
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    _pdfSafe(
                      'Gerado em: ${formatDateTime(DateTime.now())}${filterDescription != null && filterDescription.isNotEmpty ? ' | Filtro: $filterDescription' : ''}',
                    ),
                    style: const pw.TextStyle(
                      fontSize: 9,
                      color: PdfColors.grey800,
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 12),

            // KPIs
            pw.Row(
              children: [
                kpiBox('Estabelecimentos', '${pins.length}', '#2E7D32'),
                pw.SizedBox(width: 6),
                kpiBox('Questionários', '${qPins.length}', '#00695C'),
                pw.SizedBox(width: 6),
                kpiBox('Notas de Campo', '${notes.length}', '#E65100'),
                pw.SizedBox(width: 6),
                kpiBox('Percorrido', formatDistance(totalDistance), '#1565C0'),
              ],
            ),
            pw.SizedBox(height: 8),
            pw.Row(
              children: [
                kpiBox('Saudáveis', '$saudaveis', '#2E7D32'),
                pw.SizedBox(width: 6),
                kpiBox('Mistos', '$mistos', '#B28900'),
                pw.SizedBox(width: 6),
                kpiBox('Não saudáveis', '$naoSaudaveis', '#C62828'),
                pw.SizedBox(width: 6),
                kpiBox(
                  'Quadras / Ruas',
                  '${blocks.length} / ${streets.length}',
                  '#455A64',
                ),
              ],
            ),

            // Imagens embutidas (mapas / gráficos)
            if (embeddedImages.isNotEmpty) ...[
              sectionHeading('Registros Visuais (Mapas e Gráficos)'),
              for (final entry in embeddedImages.entries) ...[
                pw.Text(
                  _pdfSafe(entry.key),
                  style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Center(
                  child: pw.Image(
                    pw.MemoryImage(entry.value),
                    fit: pw.BoxFit.contain,
                    height: 210,
                  ),
                ),
                pw.SizedBox(height: 10),
              ],
            ],

            // 1. Quadras
            sectionHeading('1. Resumo por Quadra (${blocks.length})'),
            if (blocks.isEmpty)
              pw.Text(
                'Nenhuma quadra registrada.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(
                  fontSize: 8.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
                headerDecoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#2E7D32'),
                ),
                cellStyle: const pw.TextStyle(fontSize: 8),
                cellAlignment: pw.Alignment.centerLeft,
                headers: [
                  'Quadra',
                  'Pins',
                  'S / M / NS',
                  'Quest.',
                  'Notas',
                  'Percorrido',
                  'Ruas',
                ],
                data: blocks
                    .map(
                      (b) => [
                        _pdfSafe(b.name),
                        '${b.pins.length}',
                        '${b.countByType(EstablishmentType.saudavel)} / ${b.countByType(EstablishmentType.misto)} / ${b.countByType(EstablishmentType.naoSaudavel)}',
                        '${b.questionnaireCount}',
                        '${b.notes.length}',
                        _pdfSafe(
                          '${formatDistance(b.distanceMeters)} (${b.trackPoints.length} pts)',
                        ),
                        _pdfSafe(b.subLocations.join(', ')),
                      ],
                    )
                    .toList(),
              ),

            // 2. Ruas
            sectionHeading('2. Resumo por Rua (${streets.length})'),
            if (streets.isEmpty)
              pw.Text(
                'Nenhuma rua registrada.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(
                  fontSize: 8.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
                headerDecoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#1565C0'),
                ),
                cellStyle: const pw.TextStyle(fontSize: 8),
                cellAlignment: pw.Alignment.centerLeft,
                headers: [
                  'Rua / Alameda',
                  'Pins',
                  'S / M / NS',
                  'Quest.',
                  'Notas',
                  'Percorrido',
                  'Quadras',
                ],
                data: streets
                    .map(
                      (s) => [
                        _pdfSafe(s.name),
                        '${s.pins.length}',
                        '${s.countByType(EstablishmentType.saudavel)} / ${s.countByType(EstablishmentType.misto)} / ${s.countByType(EstablishmentType.naoSaudavel)}',
                        '${s.questionnaireCount}',
                        '${s.notes.length}',
                        _pdfSafe(
                          '${formatDistance(s.distanceMeters)} (${s.trackPoints.length} pts)',
                        ),
                        _pdfSafe(s.subLocations.join(', ')),
                      ],
                    )
                    .toList(),
              ),

            // 3. Estabelecimentos / Pins + Questionários + Notas
            sectionHeading(
              '3. Estabelecimentos / Pins Registrados (${pins.length})',
            ),
            if (pins.isEmpty)
              pw.Text(
                'Nenhum estabelecimento registrado.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              for (final pin in pins)
                pw.Container(
                  margin: const pw.EdgeInsets.only(bottom: 8),
                  padding: const pw.EdgeInsets.all(8),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey300),
                    borderRadius: pw.BorderRadius.circular(5),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Expanded(
                            child: pw.Text(
                              _pdfSafe(
                                '${pin.environmentName} (${pin.type.label})',
                              ),
                              style: pw.TextStyle(
                                fontSize: 10,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                          ),
                          pw.Text(
                            _pdfSafe(formatDateTime(pin.createdAt)),
                            style: const pw.TextStyle(
                              fontSize: 8,
                              color: PdfColors.grey700,
                            ),
                          ),
                        ],
                      ),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        _pdfSafe(
                          'Localidade: ${pin.address.displayAddress.isNotEmpty ? pin.address.displayAddress : pin.address.localityLabel} | Coord: ${pin.latitude.toStringAsFixed(6)}, ${pin.longitude.toStringAsFixed(6)}',
                        ),
                        style: const pw.TextStyle(
                          fontSize: 8.5,
                          color: PdfColors.grey800,
                        ),
                      ),
                      if (pin.questionnaireAnswers.isNotEmpty) ...[
                        pw.SizedBox(height: 4),
                        pw.Text(
                          'Questionário:',
                          style: pw.TextStyle(
                            fontSize: 8.5,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColor.fromHex('#00695C'),
                          ),
                        ),
                        for (final ans in pin.questionnaireAnswers)
                          pw.Text(
                            _pdfSafe(
                              '  ${ans.questionOrder}. ${ans.questionText}: ${ans.answerText.isNotEmpty ? ans.answerText : 'Não respondida'}',
                            ),
                            style: const pw.TextStyle(fontSize: 8),
                          ),
                      ],
                      ...() {
                        final pinNotes = relatedNotesForPin(
                          pin,
                          notes,
                          scope: NoteScope.establishment,
                        );
                        if (pinNotes.isEmpty) return <pw.Widget>[];
                        return <pw.Widget>[
                          pw.SizedBox(height: 4),
                          pw.Text(
                            'Notas do estabelecimento:',
                            style: pw.TextStyle(
                              fontSize: 8.5,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColor.fromHex('#E65100'),
                            ),
                          ),
                          for (final n in pinNotes)
                            pw.Text(
                              _pdfSafe('  - ${n.summaryText}'),
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                        ];
                      }(),
                    ],
                  ),
                ),

            // 4. Caderno completo de notas
            sectionHeading('4. Bloco de Notas de Campo (${notes.length})'),
            if (notes.isEmpty)
              pw.Text(
                'Nenhuma nota de campo registrada.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(
                  fontSize: 8.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
                headerDecoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#E65100'),
                ),
                cellStyle: const pw.TextStyle(fontSize: 8),
                cellAlignment: pw.Alignment.centerLeft,
                headers: ['Escopo', 'Alvo / Local', 'Título', 'Conteúdo', 'Data'],
                data: notes
                    .map(
                      (n) => [
                        _pdfSafe(n.scope.label),
                        _pdfSafe(
                          n.contextLocationLabel.isNotEmpty
                              ? '${n.targetLabel} (${n.contextLocationLabel})'
                              : n.targetLabel,
                        ),
                        _pdfSafe(n.title),
                        _pdfSafe(n.content),
                        _pdfSafe(formatDateTime(n.updatedAt)),
                      ],
                    )
                    .toList(),
              ),

            // 5. Caminhos percorridos
            sectionHeading(
              '5. Caminhos Percorridos (${trackPoints.length} pontos | ${formatDistance(totalDistance)})',
            ),
            if (trackPoints.isEmpty)
              pw.Text(
                'Nenhum trajeto registrado.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(
                  fontSize: 8.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
                headerDecoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#37474F'),
                ),
                cellStyle: const pw.TextStyle(fontSize: 8),
                headers: [
                  'Trecho',
                  'Início',
                  'Fim',
                  'Pontos',
                  'Distância',
                  'Localidade Inicial',
                ],
                data: () {
                  final segs = splitTrackSegments(trackPoints);
                  return [
                    for (var i = 0; i < segs.length; i++)
                      [
                        'Trecho ${i + 1}',
                        _pdfSafe(formatDateTime(segs[i].first.recordedAt)),
                        _pdfSafe(formatDateTime(segs[i].last.recordedAt)),
                        '${segs[i].length}',
                        _pdfSafe(
                          formatDistance(calculateDistanceMeters(segs[i])),
                        ),
                        _pdfSafe(
                          segs[i].first.effectiveLocality.isNotEmpty
                              ? segs[i].first.effectiveLocality
                              : '${segs[i].first.latitude.toStringAsFixed(5)}, ${segs[i].first.longitude.toStringAsFixed(5)}',
                        ),
                      ],
                  ];
                }(),
              ),
          ];
        },
      ),
    );

    return doc.save();
  }

  /// Gera PDF especial do Relatório de Questionários (estatísticas, frequências, planilha e notas).
  static Future<Uint8List> buildQuestionnaireReportPdf({
    required List<EstablishmentPin> questionnairePins,
    required List<FieldNote> allNotes,
    String? filterDescription,
    Map<String, Uint8List> chartImages = const {},
  }) async {
    final doc = pw.Document();
    final stats = computeQuestionStats(questionnairePins);
    final saudaveis = questionnairePins
        .where((p) => p.type == EstablishmentType.saudavel)
        .length;
    final mistos = questionnairePins
        .where((p) => p.type == EstablishmentType.misto)
        .length;
    final naoSaudaveis = questionnairePins
        .where((p) => p.type == EstablishmentType.naoSaudavel)
        .length;

    pw.Widget heading(String text) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                _pdfSafe(text),
                style: pw.TextStyle(
                  fontSize: 12.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#004D40'),
                ),
              ),
              pw.Divider(color: PdfColor.fromHex('#80CBC4'), thickness: 1),
            ],
          ),
        );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            _pdfSafe(
              'Relatório Especial de Questionários - Página ${ctx.pageNumber} de ${ctx.pagesCount}',
            ),
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
        ),
        build: (context) {
          return [
            pw.Container(
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromHex('#E0F2F1'),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    _pdfSafe('Relatório Especial de Questionários - Pesquisa'),
                    style: pw.TextStyle(
                      fontSize: 15.5,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColor.fromHex('#004D40'),
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    _pdfSafe(
                      'Gerado em: ${formatDateTime(DateTime.now())} | Total: ${questionnairePins.length} questionários (Saudáveis: $saudaveis, Mistos: $mistos, Não saudáveis: $naoSaudaveis)${filterDescription != null && filterDescription.isNotEmpty ? ' | Filtro: $filterDescription' : ''}',
                    ),
                    style: const pw.TextStyle(fontSize: 8.5),
                  ),
                ],
              ),
            ),

            if (chartImages.isNotEmpty) ...[
              heading('Gráficos da Pesquisa'),
              for (final entry in chartImages.entries) ...[
                pw.Text(
                  _pdfSafe(entry.key),
                  style: pw.TextStyle(
                    fontSize: 9.5,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Center(
                  child: pw.Image(
                    pw.MemoryImage(entry.value),
                    fit: pw.BoxFit.contain,
                    height: 195,
                  ),
                ),
                pw.SizedBox(height: 10),
              ],
            ],

            heading('Análise Estatística por Pergunta'),
            if (stats.isEmpty)
              pw.Text(
                'Nenhum questionário respondido neste recorte.',
                style: const pw.TextStyle(fontSize: 9.5),
              )
            else
              for (final stat in stats) ...[
                pw.Container(
                  margin: const pw.EdgeInsets.only(bottom: 10),
                  padding: const pw.EdgeInsets.all(8),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey300),
                    borderRadius: pw.BorderRadius.circular(5),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        _pdfSafe(
                          '${stat.questionText} (${stat.questionType.label} - ${stat.totalResponses} resp.)',
                        ),
                        style: pw.TextStyle(
                          fontSize: 9.5,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.SizedBox(height: 6),
                      if (stat.questionType != QuestionType.texto)
                        pw.TableHelper.fromTextArray(
                          headerStyle: pw.TextStyle(
                            fontSize: 8,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white,
                          ),
                          headerDecoration: pw.BoxDecoration(
                            color: PdfColor.fromHex('#00695C'),
                          ),
                          cellStyle: const pw.TextStyle(fontSize: 8),
                          headers: ['Resposta', 'Frequência (n)', 'Percentual (%)'],
                          data: stat.counts.entries.map((e) {
                            final pct = stat.totalResponses == 0
                                ? 0.0
                                : (e.value / stat.totalResponses) * 100;
                            return [
                              _pdfSafe(e.key),
                              '${e.value}',
                              '${pct.toStringAsFixed(1)}%',
                            ];
                          }).toList(),
                        )
                      else if (stat.openResponses.isEmpty)
                        pw.Text(
                          'Sem respostas textuais preenchidas.',
                          style: const pw.TextStyle(
                            fontSize: 8,
                            color: PdfColors.grey700,
                          ),
                        )
                      else
                        for (final resp in stat.openResponses)
                          pw.Padding(
                            padding: const pw.EdgeInsets.only(bottom: 3),
                            child: pw.Text(
                              _pdfSafe(
                                '- [${resp.environmentName}${resp.locality.isNotEmpty ? ' - ${resp.locality}' : ''}]: ${resp.answer}',
                              ),
                              style: const pw.TextStyle(fontSize: 8),
                            ),
                          ),
                    ],
                  ),
                ),
              ],

            heading('Registros Individuais, Respostas e Notas'),
            for (final pin in questionnairePins)
              pw.Container(
                margin: const pw.EdgeInsets.only(bottom: 8),
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey300),
                  borderRadius: pw.BorderRadius.circular(5),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      _pdfSafe(
                        '${pin.environmentName} (${pin.type.label}) - ${pin.address.localityLabel} - ${formatDateTime(pin.createdAt)}',
                      ),
                      style: pw.TextStyle(
                        fontSize: 9.5,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    for (final ans in pin.questionnaireAnswers)
                      pw.Text(
                        _pdfSafe(
                          '  ${ans.questionOrder}. ${ans.questionText}: ${ans.answerText.isNotEmpty ? ans.answerText : 'Não respondida'}',
                        ),
                        style: const pw.TextStyle(fontSize: 8),
                      ),
                    ...() {
                      final estNotes = relatedNotesForPin(
                        pin,
                        allNotes,
                        scope: NoteScope.establishment,
                      );
                      final streetNotes = relatedNotesForPin(
                        pin,
                        allNotes,
                        scope: NoteScope.street,
                      );
                      final blockNotes = relatedNotesForPin(
                        pin,
                        allNotes,
                        scope: NoteScope.block,
                      );
                      final combined = [
                        ...estNotes.map((n) => '[Estab.] ${n.summaryText}'),
                        ...streetNotes.map((n) => '[Rua] ${n.summaryText}'),
                        ...blockNotes.map((n) => '[Quadra] ${n.summaryText}'),
                      ];
                      if (combined.isEmpty) return <pw.Widget>[];
                      return <pw.Widget>[
                        pw.SizedBox(height: 4),
                        pw.Text(
                          'Notas associadas:',
                          style: pw.TextStyle(
                            fontSize: 8,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColor.fromHex('#E65100'),
                          ),
                        ),
                        for (final line in combined)
                          pw.Text(
                            _pdfSafe('  - $line'),
                            style: const pw.TextStyle(fontSize: 7.8),
                          ),
                      ];
                    }(),
                  ],
                ),
              ),
          ];
        },
      ),
    );

    return doc.save();
  }

  /// Gera pacote ZIP completo contendo JSON, GeoJSON, todas as planilhas CSV, PDFs e imagens PNG.
  static Future<Uint8List> buildResearchZipBytes({
    required List<EstablishmentPin> pins,
    required List<TrackPoint> trackPoints,
    required List<FieldNote> notes,
    String? filterDescription,
    Map<String, Uint8List> images = const {},
  }) async {
    final archive = Archive();
    final qPins = pins
        .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
        .toList();

    void addUtf8File(String name, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    void addBinaryFile(String name, Uint8List bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    addUtf8File(
      'relatorio_completo.json',
      buildFullJsonString(
        pins: pins,
        trackPoints: trackPoints,
        notes: notes,
        filterDescription: filterDescription,
      ),
    );
    addUtf8File(
      'mapa_pesquisa.geojson',
      buildGeoJsonString(
        pins: pins,
        trackPoints: trackPoints,
        notes: notes,
      ),
    );
    addUtf8File(
      'planilhas/estabelecimentos_pins.csv',
      buildPinsCsv(pins: pins, allNotes: notes),
    );
    addUtf8File(
      'planilhas/questionarios_planilha.csv',
      buildQuestionnaireSpreadsheetCsv(
        questionnairePins: qPins,
        allNotes: notes,
      ),
    );
    addUtf8File(
      'planilhas/notas_campo.csv',
      buildNotesCsv(notes),
    );
    addUtf8File(
      'planilhas/caminhos_percorridos.csv',
      buildTrackPointsCsv(trackPoints),
    );
    addUtf8File(
      'planilhas/resumo_quadras.csv',
      buildLocalitySummaryCsv(
        pins: pins,
        trackPoints: trackPoints,
        notes: notes,
        byBlock: true,
      ),
    );
    addUtf8File(
      'planilhas/resumo_ruas.csv',
      buildLocalitySummaryCsv(
        pins: pins,
        trackPoints: trackPoints,
        notes: notes,
        byBlock: false,
      ),
    );

    final fullPdf = await buildFullReportPdf(
      pins: pins,
      trackPoints: trackPoints,
      notes: notes,
      filterDescription: filterDescription,
      embeddedImages: images,
    );
    addBinaryFile('relatorio_final.pdf', fullPdf);

    final qPdf = await buildQuestionnaireReportPdf(
      questionnairePins: qPins,
      allNotes: notes,
      filterDescription: filterDescription,
    );
    addBinaryFile('relatorio_questionarios.pdf', qPdf);

    for (final entry in images.entries) {
      final safeName = sanitizeFileName(entry.key);
      addBinaryFile('imagens/$safeName.png', entry.value);
    }

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  /// Captura qualquer widget envolvido em `RepaintBoundary` como imagem PNG em alta resolução.
  static Future<Uint8List?> captureWidgetToPng(
    GlobalKey boundaryKey, {
    double pixelRatio = 3.0,
  }) async {
    final renderObject = boundaryKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      return null;
    }
    final image = await renderObject.toImage(pixelRatio: pixelRatio);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return byteData?.buffer.asUint8List();
  }

  static Future<Directory> _getExportDirectory() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final externalDir = await getExternalStorageDirectory();
        if (externalDir != null) {
          final exportDir = Directory(
            p.join(externalDir.path, 'radar_alimentar_exports'),
          );
          await exportDir.create(recursive: true);
          return exportDir;
        }
      } catch (_) {
        // Fallback para diretório interno de documentos se o armazenamento externo não estiver disponível.
      }
    }
    final baseDir = await getApplicationDocumentsDirectory();
    final exportDir = Directory(p.join(baseDir.path, 'radar_alimentar_exports'));
    await exportDir.create(recursive: true);
    return exportDir;
  }

  /// Salva um arquivo em disco e tenta abrir o compartilhamento nativo.
  static Future<ExportSaveResult> saveAndShareBytes({
    required Uint8List bytes,
    required String baseFileName,
    required String extension,
    required String mimeType,
    String? shareText,
    String? shareSubject,
    bool share = true,
  }) async {
    final dir = await _getExportDirectory();
    final fileName =
        '${sanitizeFileName(baseFileName)}_${_fileTimestamp()}.$extension';
    final filePath = p.join(dir.path, fileName);
    final file = File(filePath);
    await file.writeAsBytes(bytes, flush: true);

    if (!share || kIsWeb) {
      return ExportSaveResult(filePaths: [filePath], shared: false);
    }

    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(filePath, mimeType: mimeType)],
          text: shareText,
          subject: shareSubject,
          sharePositionOrigin: const ui.Rect.fromLTWH(0, 0, 1, 1),
        ),
      );
      return ExportSaveResult(filePaths: [filePath], shared: true);
    } catch (e) {
      return ExportSaveResult(
        filePaths: [filePath],
        shared: false,
        shareError: e.toString(),
      );
    }
  }

  /// Salva múltiplos arquivos (ex.: vários gráficos PNG) e compartilha todos juntos.
  static Future<ExportSaveResult> saveAndShareMultipleFiles({
    required Map<String, Uint8List> filesByName,
    required String extension,
    required String mimeType,
    String? shareText,
    String? shareSubject,
  }) async {
    final dir = await _getExportDirectory();
    final stamp = _fileTimestamp();
    final savedPaths = <String>[];

    for (final entry in filesByName.entries) {
      final fileName = '${sanitizeFileName(entry.key)}_$stamp.$extension';
      final filePath = p.join(dir.path, fileName);
      await File(filePath).writeAsBytes(entry.value, flush: true);
      savedPaths.add(filePath);
    }

    if (savedPaths.isEmpty) {
      return const ExportSaveResult(filePaths: [], shared: false);
    }

    try {
      await SharePlus.instance.share(
        ShareParams(
          files: savedPaths
              .map((path) => XFile(path, mimeType: mimeType))
              .toList(),
          text: shareText,
          subject: shareSubject,
          sharePositionOrigin: const ui.Rect.fromLTWH(0, 0, 1, 1),
        ),
      );
      return ExportSaveResult(filePaths: savedPaths, shared: true);
    } catch (e) {
      return ExportSaveResult(
        filePaths: savedPaths,
        shared: false,
        shareError: e.toString(),
      );
    }
  }
}
