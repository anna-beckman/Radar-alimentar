import 'package:latlong2/latlong.dart';

import 'address_info.dart';

class TrackPoint {
  const TrackPoint({
    this.id,
    required this.latitude,
    required this.longitude,
    required this.recordedAt,
    this.address = AddressInfo.empty,
    this.localityLabel = '',
  });

  final int? id;
  final double latitude;
  final double longitude;
  final DateTime recordedAt;
  final AddressInfo address;
  final String localityLabel;

  LatLng get latLng => LatLng(latitude, longitude);

  String get effectiveLocality {
    if (localityLabel.trim().isNotEmpty) return localityLabel.trim();
    return address.localityLabel;
  }

  TrackPoint copyWith({
    int? id,
    double? latitude,
    double? longitude,
    DateTime? recordedAt,
    AddressInfo? address,
    String? localityLabel,
  }) {
    return TrackPoint(
      id: id ?? this.id,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      recordedAt: recordedAt ?? this.recordedAt,
      address: address ?? this.address,
      localityLabel: localityLabel ?? this.localityLabel,
    );
  }

  Map<String, Object?> toMap() {
    final resolvedLabel = localityLabel.trim().isNotEmpty
        ? localityLabel.trim()
        : address.localityLabel;

    return {
      if (id != null) 'id': id,
      'latitude': latitude,
      'longitude': longitude,
      ...address.toDbColumns(),
      'locality_label': resolvedLabel,
      'recorded_at': recordedAt.toIso8601String(),
    };
  }

  factory TrackPoint.fromMap(Map<String, Object?> map) {
    final address = AddressInfo.fromDbMap(map);
    final rawLabel = (map['locality_label'] as String?) ?? '';
    return TrackPoint(
      id: map['id'] as int?,
      latitude: (map['latitude'] as num).toDouble(),
      longitude: (map['longitude'] as num).toDouble(),
      recordedAt: DateTime.parse(map['recorded_at'] as String),
      address: address,
      localityLabel: rawLabel.isNotEmpty ? rawLabel : address.localityLabel,
    );
  }
}
