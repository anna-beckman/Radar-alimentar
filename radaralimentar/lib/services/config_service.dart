import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';

class EnvironmentCatalog {
  const EnvironmentCatalog({
    required this.environments,
    required this.questionnaires,
  });

  final List<EnvironmentConfig> environments;
  final List<QuestionnaireConfig> questionnaires;

  List<EnvironmentConfig> environmentsForType(EstablishmentType? type) {
    if (type == null) return environments;
    return environments.where((env) => env.type == type).toList();
  }

  EnvironmentConfig? findEnvironment(String name) {
    final normalized = AddressInfo.normalizeForSearch(name);
    for (final env in environments) {
      if (AddressInfo.normalizeForSearch(env.name) == normalized) {
        return env;
      }
    }
    return null;
  }

  QuestionnaireConfig? findQuestionnaire(
    String environmentName, {
    EstablishmentType? type,
  }) {
    final normalizedName = AddressInfo.normalizeForSearch(environmentName);

    // Primeiro tenta casar ambiente + tipo exato.
    if (type != null) {
      for (final q in questionnaires) {
        if (AddressInfo.normalizeForSearch(q.environmentName) ==
                normalizedName &&
            q.type == type) {
          return q;
        }
      }
    }

    // Fallback: casa apenas pelo nome do ambiente.
    for (final q in questionnaires) {
      if (AddressInfo.normalizeForSearch(q.environmentName) == normalizedName) {
        return q;
      }
    }
    return null;
  }

  factory EnvironmentCatalog.fromJsonStrings({
    required String environmentsJson,
    required String questionnairesJson,
  }) {
    final envDecoded = jsonDecode(environmentsJson);
    final envList = <EnvironmentConfig>[];

    if (envDecoded is List) {
      for (final item in envDecoded) {
        if (item is Map<String, dynamic>) {
          final parsed = EnvironmentConfig.fromJson(item);
          if (parsed.name.isNotEmpty) {
            envList.add(parsed);
          }
        }
      }
    } else if (envDecoded is Map<String, dynamic>) {
      // Também suporta mapa no formato { "Nome Ambiente": { "tipo": "...", "questionario": true } }
      envDecoded.forEach((key, value) {
        if (value is Map<String, dynamic>) {
          envList.add(
            EnvironmentConfig.fromJson({
              'nome': key,
              ...value,
            }),
          );
        }
      });
    }

    final qDecoded = jsonDecode(questionnairesJson);
    final qList = <QuestionnaireConfig>[];
    if (qDecoded is List) {
      for (final item in qDecoded) {
        if (item is Map<String, dynamic>) {
          final parsed = QuestionnaireConfig.fromJson(item);
          if (parsed.environmentName.isNotEmpty) {
            qList.add(parsed);
          }
        }
      }
    }

    return EnvironmentCatalog(
      environments: List.unmodifiable(envList),
      questionnaires: List.unmodifiable(qList),
    );
  }
}

class ConfigService {
  const ConfigService({
    this.bundle,
    this.environmentsAssetPath = 'assets/data/ambientes.json',
    this.questionnairesAssetPath = 'assets/data/questionarios.json',
  });

  final AssetBundle? bundle;
  final String environmentsAssetPath;
  final String questionnairesAssetPath;

  Future<EnvironmentCatalog> loadCatalog() async {
    final activeBundle = bundle ?? rootBundle;
    final results = await Future.wait([
      activeBundle.loadString(environmentsAssetPath),
      activeBundle.loadString(questionnairesAssetPath),
    ]);

    return EnvironmentCatalog.fromJsonStrings(
      environmentsJson: results[0],
      questionnairesJson: results[1],
    );
  }
}
