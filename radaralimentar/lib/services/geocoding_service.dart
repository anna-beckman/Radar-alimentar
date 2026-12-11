import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../models/address_info.dart';

abstract class GeocodingService {
  Future<AddressInfo> reverseGeocode(LatLng position, {bool forceRefresh = false});
}

class _CachedGeocode {
  const _CachedGeocode({
    required this.position,
    required this.address,
    required this.fetchedAt,
  });

  final LatLng position;
  final AddressInfo address;
  final DateTime fetchedAt;
}

/// Serviço leve de geocodificação reversa via OpenStreetMap Nominatim.
/// Inclui cache espacial e limitação de taxa para não sobrecarregar a API durante o trajeto.
class NominatimGeocodingService implements GeocodingService {
  NominatimGeocodingService({
    this.minDistanceMetersForRefresh = 25.0,
    this.minInterval = const Duration(milliseconds: 1400),
    this.requestTimeout = const Duration(seconds: 4),
  });

  final double minDistanceMetersForRefresh;
  final Duration minInterval;
  final Duration requestTimeout;

  final Distance _distance = const Distance();
  _CachedGeocode? _lastCache;
  DateTime? _lastRequestAt;
  Future<AddressInfo>? _inFlight;

  @override
  Future<AddressInfo> reverseGeocode(
    LatLng position, {
    bool forceRefresh = false,
  }) async {
    if (kIsWeb) {
      return _lastCache?.address ?? AddressInfo.empty;
    }

    if (!forceRefresh && _lastCache != null) {
      final meters = _distance.as(
        LengthUnit.Meter,
        _lastCache!.position,
        position,
      );
      if (meters < minDistanceMetersForRefresh) {
        return _lastCache!.address;
      }
    }

    if (_inFlight != null) {
      return _inFlight!;
    }

    if (!forceRefresh && _lastRequestAt != null) {
      final elapsed = DateTime.now().difference(_lastRequestAt!);
      if (elapsed < minInterval) {
        return _lastCache?.address ?? AddressInfo.empty;
      }
    }

    _lastRequestAt = DateTime.now();
    _inFlight = _performLookup(position);
    try {
      final result = await _inFlight!;
      if (result.hasAny) {
        _lastCache = _CachedGeocode(
          position: position,
          address: result,
          fetchedAt: DateTime.now(),
        );
      }
      return result;
    } finally {
      _inFlight = null;
    }
  }

  Future<AddressInfo> _performLookup(LatLng position) async {
    final client = HttpClient()..connectionTimeout = requestTimeout;
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': position.latitude.toStringAsFixed(6),
        'lon': position.longitude.toStringAsFixed(6),
        'addressdetails': '1',
        'zoom': '18',
        'accept-language': 'pt-BR',
      });

      final request = await client.getUrl(uri).timeout(requestTimeout);
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'RadarAlimentar/1.0 (CAISANMapper)',
      );
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');

      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != 200) {
        return _lastCache?.address ?? AddressInfo.empty;
      }

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(requestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return AddressParser.fromNominatimJson(decoded);
      }
      return AddressInfo.empty;
    } catch (_) {
      return _lastCache?.address ?? AddressInfo.empty;
    } finally {
      client.close(force: true);
    }
  }
}
