import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'address_info.dart';
import 'environment_config.dart';
import 'field_note.dart';

enum EstablishmentType {
  saudavel(
    dbValue: 'saudavel',
    label: 'Saudável',
    pinColor: Color(0xFF2E7D32),
    foregroundColor: Colors.white,
    badgeBackground: Color(0xFFE8F5E9),
  ),
  misto(
    dbValue: 'misto',
    label: 'Misto',
    pinColor: Color(0xFFFBC02D),
    foregroundColor: Color(0xFF1F2937),
    badgeBackground: Color(0xFFFFFDE7),
  ),
  naoSaudavel(
    dbValue: 'nao_saudavel',
    label: 'Não saudável',
    pinColor: Color(0xFFD32F2F),
    foregroundColor: Colors.white,
    badgeBackground: Color(0xFFFFEBEE),
  );

  const EstablishmentType({
    required this.dbValue,
    required this.label,
    required this.pinColor,
    required this.foregroundColor,
    required this.badgeBackground,
  });

  final String dbValue;
  final String label;
  final Color pinColor;
  final Color foregroundColor;
  final Color badgeBackground;

  static EstablishmentType fromDbValue(String value) {
    final normalized = AddressInfo.normalizeForSearch(
      value,
    ).replaceAll(' ', '_').replaceAll('-', '_');

    switch (normalized) {
      case 'saudavel':
        return EstablishmentType.saudavel;
      case 'nao_saudavel':
      case 'naosaudavel':
      case 'insalubre':
        return EstablishmentType.naoSaudavel;
      case 'misto':
      default:
        return EstablishmentType.values.firstWhere(
          (type) => type.dbValue == value,
          orElse: () => EstablishmentType.misto,
        );
    }
  }
}

class EstablishmentPin {
  const EstablishmentPin({
    this.id,
    required this.latitude,
    required this.longitude,
    required this.category,
    required this.type,
    required this.createdAt,
    this.hasQuestionnaire = false,
    this.address = AddressInfo.empty,
    this.questionnaireAnswers = const [],
    this.notes = const [],
  });

  final int? id;
  final double latitude;
  final double longitude;

  /// Nome do ambiente (ex.: "Hortifruti / Sacolão").
  final String category;
  final EstablishmentType type;
  final DateTime createdAt;
  final bool hasQuestionnaire;
  final AddressInfo address;
  final List<QuestionnaireAnswer> questionnaireAnswers;
  final List<FieldNote> notes;

  /// Alias semântico para o nome do ambiente.
  String get environmentName => category;

  bool get hasNotes => notes.isNotEmpty;
  int get noteCount => notes.length;

  LatLng get latLng => LatLng(latitude, longitude);

  EstablishmentPin copyWith({
    int? id,
    double? latitude,
    double? longitude,
    String? category,
    EstablishmentType? type,
    DateTime? createdAt,
    bool? hasQuestionnaire,
    AddressInfo? address,
    List<QuestionnaireAnswer>? questionnaireAnswers,
    List<FieldNote>? notes,
  }) {
    return EstablishmentPin(
      id: id ?? this.id,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      category: category ?? this.category,
      type: type ?? this.type,
      createdAt: createdAt ?? this.createdAt,
      hasQuestionnaire: hasQuestionnaire ?? this.hasQuestionnaire,
      address: address ?? this.address,
      questionnaireAnswers: questionnaireAnswers ?? this.questionnaireAnswers,
      notes: notes ?? this.notes,
    );
  }

  /// Ordem no banco: nome do ambiente, tipo, indicador de questionário,
  /// coordenadas, endereço e data de criação.
  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'environment_name': category,
      'type': type.dbValue,
      'has_questionnaire': hasQuestionnaire ? 1 : 0,
      'latitude': latitude,
      'longitude': longitude,
      ...address.toDbColumns(),
      'created_at': createdAt.toIso8601String(),
    };
  }

  Map<String, Object?> toExportJson() {
    return {
      if (id != null) 'id': id,
      'ambiente': category,
      'tipo': type.label,
      'tipo_codigo': type.dbValue,
      'possui_questionario': hasQuestionnaire,
      'coordenadas': {
        'latitude': latitude,
        'longitude': longitude,
      },
      'endereco': address.toJson(),
      if (questionnaireAnswers.isNotEmpty)
        'respostas_questionario':
            questionnaireAnswers.map((answer) => answer.toJson()).toList(),
      if (notes.isNotEmpty)
        'notas': notes.map((note) => note.toExportJson()).toList(),
      'registrado_em': createdAt.toIso8601String(),
    };
  }

  factory EstablishmentPin.fromMap(
    Map<String, Object?> map, {
    List<QuestionnaireAnswer> answers = const [],
    List<FieldNote> notes = const [],
  }) {
    final envName =
        (map['environment_name'] as String?) ??
        (map['category'] as String?) ??
        '';
    final hasQ =
        ((map['has_questionnaire'] as num?)?.toInt() ?? 0) == 1 ||
        answers.isNotEmpty;

    return EstablishmentPin(
      id: map['id'] as int?,
      latitude: (map['latitude'] as num).toDouble(),
      longitude: (map['longitude'] as num).toDouble(),
      category: envName,
      type: EstablishmentType.fromDbValue(map['type'] as String),
      createdAt: DateTime.parse(map['created_at'] as String),
      hasQuestionnaire: hasQ,
      address: AddressInfo.fromDbMap(map),
      questionnaireAnswers: answers,
      notes: notes,
    );
  }
}
