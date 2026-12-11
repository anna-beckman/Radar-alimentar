import 'package:flutter/material.dart';

import 'address_info.dart';

enum NoteScope {
  establishment(
    dbValue: 'establishment',
    label: 'Estabelecimento',
    shortLabel: 'Estab.',
    icon: Icons.storefront_outlined,
    color: Color(0xFF2E7D32),
    badgeBackground: Color(0xFFE8F5E9),
  ),
  street(
    dbValue: 'street',
    label: 'Rua',
    shortLabel: 'Rua',
    icon: Icons.signpost_outlined,
    color: Color(0xFF1565C0),
    badgeBackground: Color(0xFFE3F2FD),
  ),
  block(
    dbValue: 'block',
    label: 'Quadra',
    shortLabel: 'Quadra',
    icon: Icons.grid_view_outlined,
    color: Color(0xFFE65100),
    badgeBackground: Color(0xFFFFF3E0),
  );

  const NoteScope({
    required this.dbValue,
    required this.label,
    required this.shortLabel,
    required this.icon,
    required this.color,
    required this.badgeBackground,
  });

  final String dbValue;
  final String label;
  final String shortLabel;
  final IconData icon;
  final Color color;
  final Color badgeBackground;

  static NoteScope fromDbValue(String value) {
    final normalized = AddressInfo.normalizeForSearch(value);
    switch (normalized) {
      case 'establishment':
      case 'estabelecimento':
      case 'pin':
        return NoteScope.establishment;
      case 'street':
      case 'rua':
      case 'alameda':
        return NoteScope.street;
      case 'block':
      case 'quadra':
      default:
        return NoteScope.block;
    }
  }
}

class FieldNote {
  const FieldNote({
    this.id,
    required this.scope,
    this.pinId,
    this.establishmentName = '',
    this.address = AddressInfo.empty,
    this.title = '',
    required this.content,
    this.latitude,
    this.longitude,
    required this.createdAt,
    required this.updatedAt,
  });

  final int? id;
  final NoteScope scope;
  final int? pinId;
  final String establishmentName;
  final AddressInfo address;
  final String title;
  final String content;
  final double? latitude;
  final double? longitude;
  final DateTime createdAt;
  final DateTime updatedAt;

  String get targetLabel {
    switch (scope) {
      case NoteScope.establishment:
        if (establishmentName.trim().isNotEmpty) {
          return establishmentName.trim();
        }
        return pinId != null ? 'Estabelecimento #$pinId' : 'Estabelecimento';
      case NoteScope.street:
        return address.effectiveStreet;
      case NoteScope.block:
        return address.effectiveBlock;
    }
  }

  String get contextLocationLabel {
    switch (scope) {
      case NoteScope.establishment:
        return address.localityLabel;
      case NoteScope.street:
        if (address.block.trim().isNotEmpty) return address.block.trim();
        if (address.neighborhood.trim().isNotEmpty) {
          return address.neighborhood.trim();
        }
        return address.city.trim();
      case NoteScope.block:
        if (address.neighborhood.trim().isNotEmpty &&
            AddressInfo.normalizeForSearch(address.neighborhood) !=
                AddressInfo.normalizeForSearch(address.block)) {
          return address.neighborhood.trim();
        }
        return address.city.trim();
    }
  }

  String get summaryText {
    final cleanTitle = title.trim();
    final cleanContent = content.trim();
    if (cleanTitle.isEmpty) return cleanContent;
    if (cleanContent.isEmpty) return cleanTitle;
    return '$cleanTitle: $cleanContent';
  }

  bool matchesQuery(String query) {
    final normalizedQuery = AddressInfo.normalizeForSearch(query);
    if (normalizedQuery.isEmpty) return true;
    final tokens = normalizedQuery
        .split(RegExp(r'[\s,]+'))
        .where((token) => token.isNotEmpty)
        .toList();
    final haystack = AddressInfo.normalizeForSearch(
      '${scope.label} $title $content $establishmentName ${address.block} ${address.street} ${address.neighborhood} ${address.city} ${address.formattedAddress}',
    );
    return tokens.every(haystack.contains);
  }

  FieldNote copyWith({
    int? id,
    NoteScope? scope,
    int? pinId,
    bool clearPinId = false,
    String? establishmentName,
    AddressInfo? address,
    String? title,
    String? content,
    double? latitude,
    double? longitude,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return FieldNote(
      id: id ?? this.id,
      scope: scope ?? this.scope,
      pinId: clearPinId ? null : (pinId ?? this.pinId),
      establishmentName: establishmentName ?? this.establishmentName,
      address: address ?? this.address,
      title: title ?? this.title,
      content: content ?? this.content,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'scope': scope.dbValue,
      'pin_id': pinId,
      'establishment_name': establishmentName.trim(),
      ...address.toDbColumns(),
      'title': title.trim(),
      'content': content.trim(),
      'latitude': latitude,
      'longitude': longitude,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
    };
  }

  Map<String, Object?> toExportJson() {
    return {
      if (id != null) 'id': id,
      'escopo': scope.label,
      'escopo_codigo': scope.dbValue,
      if (pinId != null) 'pin_id': pinId,
      if (establishmentName.trim().isNotEmpty)
        'estabelecimento': establishmentName.trim(),
      'alvo': targetLabel,
      'titulo': title.trim(),
      'conteudo': content.trim(),
      'endereco': address.toJson(),
      if (latitude != null && longitude != null)
        'coordenadas': {
          'latitude': latitude,
          'longitude': longitude,
        },
      'criado_em': createdAt.toIso8601String(),
      'atualizado_em': updatedAt.toIso8601String(),
    };
  }

  factory FieldNote.fromMap(Map<String, Object?> map) {
    final created = DateTime.parse(map['created_at'] as String);
    final updatedRaw = map['updated_at'] as String?;
    return FieldNote(
      id: (map['id'] as num?)?.toInt(),
      scope: NoteScope.fromDbValue((map['scope'] as String?) ?? 'block'),
      pinId: (map['pin_id'] as num?)?.toInt(),
      establishmentName: (map['establishment_name'] as String?) ?? '',
      address: AddressInfo.fromDbMap(map),
      title: (map['title'] as String?) ?? '',
      content: (map['content'] as String?) ?? '',
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      createdAt: created,
      updatedAt: updatedRaw != null ? DateTime.parse(updatedRaw) : created,
    );
  }
}
