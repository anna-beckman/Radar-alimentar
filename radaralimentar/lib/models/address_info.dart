class AddressInfo {
  const AddressInfo({
    this.street = '',
    this.block = '',
    this.neighborhood = '',
    this.city = '',
    this.state = '',
    this.formattedAddress = '',
  });

  static const AddressInfo empty = AddressInfo();

  /// Rua, Alameda, Avenida, Travessa, etc.
  final String street;

  /// Quadra (ex.: Quadra 403 Norte, ARNE 51, SQN 204).
  final String block;

  /// Bairro / Setor.
  final String neighborhood;

  final String city;
  final String state;
  final String formattedAddress;

  bool get isEmpty =>
      street.trim().isEmpty &&
      block.trim().isEmpty &&
      neighborhood.trim().isEmpty &&
      city.trim().isEmpty &&
      state.trim().isEmpty &&
      formattedAddress.trim().isEmpty;

  bool get hasAny => !isEmpty;

  /// Nome da quadra (usa bairro/setor como fallback apenas se não houver quadra).
  String get effectiveBlock {
    if (block.trim().isNotEmpty) return block.trim();
    if (neighborhood.trim().isNotEmpty) return neighborhood.trim();
    return 'Sem quadra';
  }

  /// Nome da rua / alameda.
  String get effectiveStreet {
    if (street.trim().isNotEmpty) return street.trim();
    return 'Sem rua';
  }

  /// Rótulo resumido da localidade (ex.: "Quadra 403 Norte, Alameda 9").
  String get localityLabel {
    final parts = <String>[];
    if (block.trim().isNotEmpty) {
      parts.add(block.trim());
    }
    if (street.trim().isNotEmpty) {
      parts.add(street.trim());
    }
    if (parts.isEmpty && neighborhood.trim().isNotEmpty) {
      parts.add(neighborhood.trim());
    }
    if (parts.isEmpty && city.trim().isNotEmpty) {
      parts.add(city.trim());
    }
    if (parts.isEmpty && formattedAddress.trim().isNotEmpty) {
      return formattedAddress.trim();
    }
    return parts.join(', ');
  }

  String get displayAddress {
    if (formattedAddress.trim().isNotEmpty) {
      return formattedAddress.trim();
    }
    final parts = <String>[
      if (street.trim().isNotEmpty) street.trim(),
      if (block.trim().isNotEmpty) block.trim(),
      if (neighborhood.trim().isNotEmpty &&
          normalizeForSearch(neighborhood) != normalizeForSearch(block))
        neighborhood.trim(),
      if (city.trim().isNotEmpty)
        state.trim().isNotEmpty
            ? '${city.trim()} - ${state.trim()}'
            : city.trim(),
    ];
    return parts.join(', ');
  }

  AddressInfo copyWith({
    String? street,
    String? block,
    String? neighborhood,
    String? city,
    String? state,
    String? formattedAddress,
  }) {
    final nextStreet = street ?? this.street;
    final nextBlock = block ?? this.block;
    final nextNeighborhood = neighborhood ?? this.neighborhood;
    final nextCity = city ?? this.city;
    final nextState = state ?? this.state;

    final nextFormatted =
        formattedAddress ??
        _composeFormatted(
          street: nextStreet,
          block: nextBlock,
          neighborhood: nextNeighborhood,
          city: nextCity,
          state: nextState,
        );

    return AddressInfo(
      street: nextStreet,
      block: nextBlock,
      neighborhood: nextNeighborhood,
      city: nextCity,
      state: nextState,
      formattedAddress: nextFormatted,
    );
  }

  bool matchesQuery(String query) {
    final normalizedQuery = normalizeForSearch(query);
    if (normalizedQuery.isEmpty) return true;

    final tokens = normalizedQuery
        .split(RegExp(r'[\s,]+'))
        .where((token) => token.isNotEmpty)
        .toList();

    final haystack = normalizeForSearch(
      '$block $street $neighborhood $city $state $formattedAddress $localityLabel',
    );

    return tokens.every(haystack.contains);
  }

  Map<String, Object?> toDbColumns() {
    return {
      'street': street.trim(),
      'block': block.trim(),
      'neighborhood': neighborhood.trim(),
      'city': city.trim(),
      'state': state.trim(),
      'formatted_address': displayAddress,
    };
  }

  Map<String, Object?> toJson() {
    return {
      'rua': street.trim(),
      'quadra': block.trim(),
      'bairro': neighborhood.trim(),
      'cidade': city.trim(),
      'estado': state.trim(),
      'endereco_completo': displayAddress,
      'localidade': localityLabel,
    };
  }

  factory AddressInfo.fromDbMap(Map<String, Object?> map) {
    return AddressInfo(
      street: (map['street'] as String?) ?? '',
      block: (map['block'] as String?) ?? '',
      neighborhood: (map['neighborhood'] as String?) ?? '',
      city: (map['city'] as String?) ?? '',
      state: (map['state'] as String?) ?? '',
      formattedAddress: (map['formatted_address'] as String?) ?? '',
    );
  }

  static String _composeFormatted({
    required String street,
    required String block,
    required String neighborhood,
    required String city,
    required String state,
  }) {
    final parts = <String>[
      if (block.trim().isNotEmpty) block.trim(),
      if (street.trim().isNotEmpty) street.trim(),
      if (neighborhood.trim().isNotEmpty &&
          normalizeForSearch(neighborhood) != normalizeForSearch(block))
        neighborhood.trim(),
      if (city.trim().isNotEmpty)
        state.trim().isNotEmpty
            ? '${city.trim()} - ${state.trim()}'
            : city.trim(),
    ];
    return parts.join(', ');
  }

  static String normalizeForSearch(String input) {
    const replacements = {
      'á': 'a',
      'à': 'a',
      'â': 'a',
      'ã': 'a',
      'ä': 'a',
      'é': 'e',
      'è': 'e',
      'ê': 'e',
      'ë': 'e',
      'í': 'i',
      'ì': 'i',
      'î': 'i',
      'ï': 'i',
      'ó': 'o',
      'ò': 'o',
      'ô': 'o',
      'õ': 'o',
      'ö': 'o',
      'ú': 'u',
      'ù': 'u',
      'û': 'u',
      'ü': 'u',
      'ç': 'c',
    };

    final lower = input.toLowerCase().trim();
    final buffer = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final char = lower[i];
      buffer.write(replacements[char] ?? char);
    }
    return buffer.toString();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AddressInfo &&
        other.street == street &&
        other.block == block &&
        other.neighborhood == neighborhood &&
        other.city == city &&
        other.state == state &&
        other.formattedAddress == formattedAddress;
  }

  @override
  int get hashCode =>
      Object.hash(street, block, neighborhood, city, state, formattedAddress);
}

/// Faz o parsing inteligente de endereços brasileiros retornados pelo Nominatim (OpenStreetMap),
/// identificando padrões de Quadra (ex.: Quadra 403 Norte, ARNE 51, SQN 204) e Rua/Alameda.
class AddressParser {
  AddressParser._();

  static final RegExp _quadraRegex = RegExp(
    r'\b(?:(?:quadra|q\.?)\s*[0-9]+[a-zA-Z0-9\-]*(?:\s+(?:norte|sul|leste|oeste|central|centro))?|(?:arne|arse|arso|arno|acne|acse|acso|acno|asr-?se|asr-?ne|sqn|sqs|shcgn|shis|shin|qnn|qnm|qnl|qnj|qnh|qng|qnf|qne|qnd|qnc|qnb|qna|csb|csa|cnb|cna)\s*[0-9]+[a-zA-Z0-9\-]*)\b',
    caseSensitive: false,
  );

  static final RegExp _streetPrefixRegex = RegExp(
    r'\b(?:alameda|rua|avenida|av\.?|travessa|rodovia|estrada|via|beco|largo|praça|praca|conjunto|lote)\s+[^,;]+',
    caseSensitive: false,
  );

  static AddressInfo fromNominatimJson(Map<String, dynamic> json) {
    final address = (json['address'] as Map<String, dynamic>?) ?? const {};
    final displayName = (json['display_name'] as String?)?.trim() ?? '';

    String readFirst(List<String> keys) {
      for (final key in keys) {
        final value = address[key];
        if (value is String && value.trim().isNotEmpty) {
          return value.trim();
        }
      }
      return '';
    }

    var rawStreet = readFirst([
      'road',
      'pedestrian',
      'footway',
      'residential',
      'path',
      'cycleway',
    ]);

    final rawQuarter = readFirst([
      'quarter',
      'neighbourhood',
      'suburb',
      'city_district',
      'hamlet',
      'village',
    ]);

    final neighborhood = readFirst([
      'suburb',
      'neighbourhood',
      'quarter',
      'city_district',
    ]);

    final city = readFirst(['city', 'town', 'municipality', 'village']);
    final state = readFirst(['state_code', 'ISO3166-2-lvl4', 'state']);
    final cleanState = state.startsWith('BR-') ? state.substring(3) : state;

    var block = '';
    var street = rawStreet;

    // 1. Verifica se o campo de rua contém tanto a Quadra quanto a Alameda/Rua
    // (comum em Palmas/TO: "Quadra 403 Norte Alameda 9" ou "403 Norte, Alameda 9").
    if (rawStreet.isNotEmpty) {
      final quadraInStreet = _quadraRegex.firstMatch(rawStreet);
      if (quadraInStreet != null) {
        block = _cleanFragment(quadraInStreet.group(0)!);
        final remainder = _cleanFragment(
          rawStreet.replaceFirst(quadraInStreet.group(0)!, ''),
        );
        final explicitStreet = _streetPrefixRegex.firstMatch(remainder);
        if (explicitStreet != null) {
          street = _cleanFragment(explicitStreet.group(0)!);
        } else if (remainder.isNotEmpty) {
          street = remainder;
        }
      }
    }

    // 2. Procura menção explícita a Quadra nos campos de bairro/distrito e display_name.
    if (block.isEmpty) {
      final candidates = <String>[
        rawQuarter,
        neighborhood,
        ...displayName.split(',').map((e) => e.trim()),
      ];
      for (final candidate in candidates) {
        if (candidate.isEmpty) continue;
        final match = _quadraRegex.firstMatch(candidate);
        if (match != null) {
          block = _cleanFragment(match.group(0)!);
          break;
        }
      }
    }

    // 3. Caso a quadra ainda esteja vazia, usa quarter/neighbourhood se distinto da rua.
    if (block.isEmpty && rawQuarter.isNotEmpty) {
      block = rawQuarter;
    }

    final composed = AddressInfo(
      street: street,
      block: block,
      neighborhood: neighborhood,
      city: city,
      state: cleanState,
      formattedAddress: displayName.isNotEmpty
          ? _compactDisplayName(
              street: street,
              block: block,
              neighborhood: neighborhood,
              city: city,
              state: cleanState,
              fallback: displayName,
            )
          : '',
    );

    return composed;
  }

  static String _cleanFragment(String raw) {
    return raw
        .replaceAll(RegExp(r'^[\s,\-–—/]+|[\s,\-–—/]+$'), '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }

  static String _compactDisplayName({
    required String street,
    required String block,
    required String neighborhood,
    required String city,
    required String state,
    required String fallback,
  }) {
    final parts = <String>[
      if (block.isNotEmpty) block,
      if (street.isNotEmpty) street,
      if (neighborhood.isNotEmpty &&
          AddressInfo.normalizeForSearch(neighborhood) !=
              AddressInfo.normalizeForSearch(block))
        neighborhood,
      if (city.isNotEmpty) state.isNotEmpty ? '$city - $state' : city,
    ];
    if (parts.isNotEmpty) {
      return parts.join(', ');
    }
    return fallback;
  }
}
