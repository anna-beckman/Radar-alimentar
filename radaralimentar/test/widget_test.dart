import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:radaralimentar/models/address_info.dart';
import 'package:radaralimentar/models/environment_config.dart';
import 'package:radaralimentar/models/establishment_pin.dart';
import 'package:radaralimentar/models/track_point.dart';
import 'package:radaralimentar/screens/home_screen.dart';
import 'package:radaralimentar/screens/reports_screen.dart';
import 'package:radaralimentar/services/config_service.dart';
import 'package:radaralimentar/services/database_service.dart';
import 'package:radaralimentar/services/geocoding_service.dart';
import 'package:radaralimentar/services/location_service.dart';

class _FakeLocationService implements LocationService {
  _FakeLocationService(this.initialLocation);

  final LatLng initialLocation;
  final StreamController<LatLng> controller =
      StreamController<LatLng>.broadcast();

  @override
  Future<LocationAccessResult> ensureAccess() async {
    return const LocationAccessResult(
      status: LocationAccessStatus.ready,
      message: 'GPS ativo',
    );
  }

  @override
  Future<LatLng?> getCurrentLocation() async => initialLocation;

  @override
  Stream<LatLng> getPositionStream() => controller.stream;

  @override
  Future<void> openAppSettings() async {}

  @override
  Future<void> openLocationSettings() async {}

  Future<void> dispose() => controller.close();
}

class _FakeGeocodingService implements GeocodingService {
  _FakeGeocodingService(this.address);

  AddressInfo address;

  @override
  Future<AddressInfo> reverseGeocode(
    LatLng position, {
    bool forceRefresh = false,
  }) async {
    return address;
  }
}

class _TestConfigService extends ConfigService {
  const _TestConfigService();

  @override
  Future<EnvironmentCatalog> loadCatalog() async {
    return EnvironmentCatalog.fromJsonStrings(
      environmentsJson: '''
      [
        {"nome": "Bar / Distribuidora", "tipo": "nao_saudavel", "questionario": false},
        {"nome": "Hortifruti / Sacolão", "tipo": "saudavel", "questionario": true}
      ]
      ''',
      questionnairesJson: '''
      [
        {
          "ambiente": "Hortifruti / Sacolão",
          "tipo": "saudavel",
          "perguntas": [
            {
              "id": "variedade_frutas_verduras",
              "pergunta": "Há boa variedade de frutas, legumes e verduras frescos?",
              "tipo": "sim_nao",
              "opcoes": ["Sim", "Não"],
              "obrigatoria": true
            },
            {
              "id": "qualidade_alimentos",
              "pergunta": "Como está a qualidade visual dos alimentos in natura?",
              "tipo": "multipla_escolha",
              "opcoes": ["Ótima", "Regular", "Ruim"],
              "obrigatoria": true
            },
            {
              "id": "vende_ultraprocessados",
              "pergunta": "Comercializa também produtos ultraprocessados?",
              "tipo": "sim_nao",
              "opcoes": ["Sim", "Não"],
              "obrigatoria": true
            },
            {
              "id": "observacoes",
              "pergunta": "Observações do ambiente",
              "tipo": "texto",
              "obrigatoria": false
            }
          ]
        }
      ]
      ''',
    );
  }
}

class _SilentTileProvider extends TileProvider {
  _SilentTileProvider();

  static final Uint8List _transparentPng = Uint8List.fromList(const <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    return MemoryImage(_transparentPng);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
  });

  group('Compiled JSON catalog & address parser tests', () {
    test('loads ambientes.json and questionarios.json with valid mapping', () async {
      const configService = ConfigService();
      final catalog = await configService.loadCatalog();

      expect(catalog.environments, isNotEmpty);
      expect(catalog.questionnaires, isNotEmpty);

      // Todos os ambientes marcados com questionario=true devem ter questionário configurado
      for (final env in catalog.environments.where((e) => e.hasQuestionnaire)) {
        final q = catalog.findQuestionnaire(env.name, type: env.type);
        expect(q, isNotNull, reason: 'Questionário ausente para ${env.name}');
        expect(q!.questions, isNotEmpty);
      }

      // Todos os questionários configurados devem corresponder a um ambiente válido
      for (final q in catalog.questionnaires) {
        final env = catalog.findEnvironment(q.environmentName);
        expect(
          env,
          isNotNull,
          reason: 'Ambiente ausente em ambientes.json para ${q.environmentName}',
        );
        expect(env!.type, q.type);
      }

      // Questionário de Quadras Poliesportivas / Ginásio deve conter as 6 perguntas configuradas
      final quadraEnv = catalog.findEnvironment('Quadras Poliesportivas / Ginásio');
      expect(quadraEnv, isNotNull);
      expect(quadraEnv!.hasQuestionnaire, isTrue);
      final quadraQ = catalog.findQuestionnaire(
        quadraEnv.name,
        type: quadraEnv.type,
      );
      expect(quadraQ, isNotNull);
      expect(quadraQ!.questions, hasLength(6));
      expect(
        quadraQ.questions.first.effectiveOptions,
        equals(const ['Livre', 'Restrito/Com agendamento', 'Trancada/Sem acesso']),
      );
      expect(
        quadraQ.questions[3].effectiveOptions,
        equals(const ['Todos íntegros', 'Parcialmente danificados', 'Ausentes']),
      );

      // Filtragem por tipo funciona corretamente
      final saudaveis = catalog.environmentsForType(EstablishmentType.saudavel);
      expect(saudaveis, isNotEmpty);
      expect(
        saudaveis.every((e) => e.type == EstablishmentType.saudavel),
        isTrue,
      );
    });

    test('parses Palmas-style Nominatim address (Quadra + Alameda)', () {
      final parsed = AddressParser.fromNominatimJson({
        'display_name':
            'Quadra 403 Norte Alameda 9, Plano Diretor Norte, Palmas, Tocantins, Brasil',
        'address': {
          'road': 'Quadra 403 Norte Alameda 9',
          'suburb': 'Plano Diretor Norte',
          'city': 'Palmas',
          'ISO3166-2-lvl4': 'BR-TO',
        },
      });

      expect(parsed.block, 'Quadra 403 Norte');
      expect(parsed.street, 'Alameda 9');
      expect(parsed.city, 'Palmas');
      expect(parsed.state, 'TO');
      expect(parsed.localityLabel, 'Quadra 403 Norte, Alameda 9');
      expect(parsed.matchesQuery('quadra 403 norte alameda 9'), isTrue);
    });
  });

  group('DatabaseService SQLite v2 tests', () {
    late DatabaseService db;

    setUp(() {
      db = DatabaseService(
        customDbPath: inMemoryDatabasePath,
        customDatabaseFactory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'saves environment pin with address and ordered questionnaire answers in SQLite',
      () async {
        const address = AddressInfo(
          block: 'Quadra 403 Norte',
          street: 'Alameda 9',
          neighborhood: 'Plano Diretor Norte',
          city: 'Palmas',
          state: 'TO',
          formattedAddress: 'Quadra 403 Norte, Alameda 9, Palmas - TO',
        );

        final saved = await db.insertPin(
          EstablishmentPin(
            latitude: -10.165432,
            longitude: -48.331234,
            category: 'Hortifruti / Sacolão',
            type: EstablishmentType.saudavel,
            createdAt: DateTime(2026, 11, 22, 18, 0),
            hasQuestionnaire: true,
            address: address,
            questionnaireAnswers: const [
              QuestionnaireAnswer(
                questionOrder: 1,
                questionId: 'variedade',
                questionText: 'Há boa variedade de frutas?',
                questionType: QuestionType.simNao,
                answerText: 'Sim',
              ),
              QuestionnaireAnswer(
                questionOrder: 2,
                questionId: 'qualidade',
                questionText: 'Qual a qualidade visual?',
                questionType: QuestionType.multiplaEscolha,
                answerText: 'Ótima',
              ),
              QuestionnaireAnswer(
                questionOrder: 3,
                questionId: 'obs',
                questionText: 'Observações',
                questionType: QuestionType.texto,
                answerText: 'Preços acessíveis',
              ),
            ],
          ),
        );

        expect(saved.id, isNotNull);

        final pins = await db.getPins(localityFilter: 'quadra 403 norte');
        expect(pins, hasLength(1));
        expect(pins.first.environmentName, 'Hortifruti / Sacolão');
        expect(pins.first.type, EstablishmentType.saudavel);
        expect(pins.first.hasQuestionnaire, isTrue);
        expect(pins.first.address.block, 'Quadra 403 Norte');
        expect(pins.first.address.street, 'Alameda 9');
        expect(pins.first.questionnaireAnswers, hasLength(3));
        expect(pins.first.questionnaireAnswers[0].answerText, 'Sim');
        expect(pins.first.questionnaireAnswers[1].answerText, 'Ótima');
        expect(pins.first.questionnaireAnswers[2].answerText, 'Preços acessíveis');

        final submissions = await db.getQuestionnaireSubmissions(
          localityFilter: 'alameda 9',
        );
        expect(submissions, hasLength(1));
        expect(submissions.first.environmentName, 'Hortifruti / Sacolão');
        expect(submissions.first.type, EstablishmentType.saudavel);
        expect(submissions.first.latitude, closeTo(-10.165432, 1e-6));
        expect(submissions.first.address.block, 'Quadra 403 Norte');
        expect(submissions.first.answers, hasLength(3));

        await db.deletePin(saved.id!);
        expect(await db.getPins(), isEmpty);
        expect(await db.getQuestionnaireSubmissions(), isEmpty);
      },
    );

    test(
      'saves walked track points with locality and filters by quadra/alameda',
      () async {
        await db.insertTrackPoint(
          TrackPoint(
            latitude: -10.165400,
            longitude: -48.331200,
            recordedAt: DateTime(2026, 11, 22, 18, 0),
            address: const AddressInfo(
              block: 'Quadra 403 Norte',
              street: 'Alameda 9',
            ),
          ),
        );
        await db.insertTrackPoint(
          TrackPoint(
            latitude: -10.165800,
            longitude: -48.331400,
            recordedAt: DateTime(2026, 11, 22, 18, 1),
            address: const AddressInfo(
              block: 'Quadra 403 Norte',
              street: 'Alameda 9',
            ),
          ),
        );
        await db.insertTrackPoint(
          TrackPoint(
            latitude: -10.200000,
            longitude: -48.335000,
            recordedAt: DateTime(2026, 11, 22, 18, 5),
            address: const AddressInfo(
              block: 'Quadra 104 Sul',
              street: 'Avenida JK',
            ),
          ),
        );

        final allPoints = await db.getTrackPoints();
        expect(allPoints, hasLength(3));

        final q403Points = await db.getTrackPoints(
          localityFilter: 'quadra 403 norte, alameda 9',
        );
        expect(q403Points, hasLength(2));
        expect(q403Points.every((p) => p.address.block == 'Quadra 403 Norte'), isTrue);

        final q104Points = await db.getTrackPoints(blockFilter: 'Quadra 104 Sul');
        expect(q104Points, hasLength(1));
        expect(q104Points.first.address.street, 'Avenida JK');
      },
    );
  });

  group('HomeScreen automated selects, questionnaire modal & path tracking', () {
    late DatabaseService db;
    late _FakeLocationService fakeLocation;
    late _FakeGeocodingService fakeGeocoder;

    setUp(() {
      db = DatabaseService(
        customDbPath: inMemoryDatabasePath,
        customDatabaseFactory: databaseFactoryFfi,
      );
      fakeLocation = _FakeLocationService(const LatLng(-10.165400, -48.331200));
      fakeGeocoder = _FakeGeocodingService(
        const AddressInfo(
          block: 'Quadra 403 Norte',
          street: 'Alameda 9',
          neighborhood: 'Plano Diretor Norte',
          city: 'Palmas',
          state: 'TO',
          formattedAddress: 'Quadra 403 Norte, Alameda 9, Palmas - TO',
        ),
      );
    });

    tearDown(() async {
      await fakeLocation.dispose();
      await db.close();
    });

    testWidgets(
      'auto-adjusts type from environment, filters environments by type, opens questionnaire modal and saves to SQLite',
      (WidgetTester tester) async {
        Future<void> settleAsync() async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              databaseService: db,
              locationService: fakeLocation,
              geocodingService: fakeGeocoder,
              configService: const _TestConfigService(),
              tileProvider: _SilentTileProvider(),
            ),
          ),
        );
        await settleAsync();

        expect(find.byType(FlutterMap), findsOneWidget);
        expect(find.text('Quadra 403 Norte, Alameda 9'), findsOneWidget);

        // 1. Escolher ambiente primeiro ("Bar / Distribuidora", questionario=false)
        // -> deve ajustar automaticamente o Tipo para "Não saudável" e salvar sem modal
        await tester.tap(find.byKey(const Key('category_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bar / Distribuidora').last);
        await tester.pumpAndSettle();

        final typeDropdown = tester.widget<DropdownButton<EstablishmentType?>>(
          find.byKey(const Key('type_dropdown')),
        );
        expect(typeDropdown.value, EstablishmentType.naoSaudavel);

        await tester.tap(find.byKey(const Key('add_pin_button')));
        await settleAsync();

        var pins = await tester.runAsync(() => db.getPins());
        expect(pins, hasLength(1));
        expect(pins!.first.environmentName, 'Bar / Distribuidora');
        expect(pins.first.type, EstablishmentType.naoSaudavel);
        expect(pins.first.hasQuestionnaire, isFalse);
        expect(pins.first.address.block, 'Quadra 403 Norte');

        // 2. Escolher o Tipo primeiro ("Saudável") -> ambientes devem ser filtrados
        await tester.tap(find.byKey(const Key('type_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Saudável').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('clear_type_filter_button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('category_dropdown')));
        await tester.pumpAndSettle();
        expect(find.text('Hortifruti / Sacolão'), findsWidgets);
        // "Bar / Distribuidora" não deve aparecer no dropdown filtrado (só no card já salvo embaixo, não no menu)
        await tester.tap(find.text('Hortifruti / Sacolão').last);
        await tester.pumpAndSettle();

        // 3. Como "Hortifruti / Sacolão" tem questionario=true, tocar em Pin deve abrir o modal
        await tester.tap(find.byKey(const Key('add_pin_button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('questionnaire_save_button')),
          findsOneWidget,
        );

        // Responde perguntas de Sim/Não, Múltipla Escolha e Texto
        await tester.tap(
          find.byKey(const Key('q_variedade_frutas_verduras_opt_0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('q_qualidade_alimentos_opt_0')));
        await tester.pump();

        final q3 = find.byKey(const Key('q_vende_ultraprocessados_opt_1'));
        await tester.ensureVisible(q3);
        await tester.pumpAndSettle();
        await tester.tap(q3);
        await tester.pump();

        final q4 = find.byKey(const Key('q_observacoes_text'));
        await tester.ensureVisible(q4);
        await tester.pumpAndSettle();
        await tester.enterText(q4, 'Frutas frescas da região');
        await tester.pump();

        await tester.tap(find.byKey(const Key('questionnaire_save_button')));
        await settleAsync();

        pins = await tester.runAsync(() => db.getPins());
        expect(pins, hasLength(2));
        final hortifruti = pins!.firstWhere(
          (p) => p.environmentName == 'Hortifruti / Sacolão',
        );
        expect(hortifruti.type, EstablishmentType.saudavel);
        expect(hortifruti.hasQuestionnaire, isTrue);
        expect(hortifruti.address.block, 'Quadra 403 Norte');
        expect(hortifruti.address.street, 'Alameda 9');
        expect(hortifruti.questionnaireAnswers, hasLength(4));
        expect(hortifruti.questionnaireAnswers[0].answerText, 'Sim');
        expect(hortifruti.questionnaireAnswers[1].answerText, 'Ótima');
        expect(hortifruti.questionnaireAnswers[2].answerText, 'Não');
        expect(
          hortifruti.questionnaireAnswers[3].answerText,
          'Frutas frescas da região',
        );

        // 4. Simula deslocamento -> grava caminho com localidade e pinta PolylineLayer
        fakeLocation.controller.add(const LatLng(-10.165900, -48.331500));
        await settleAsync();

        expect(find.byType(PolylineLayer), findsOneWidget);
        final savedTrack = await tester.runAsync(
          () => db.getTrackPoints(localityFilter: 'quadra 403 norte'),
        );
        expect(savedTrack!.length, greaterThanOrEqualTo(2));
      },
    );
  });

  group('ReportsScreen grouping by Quadra and by Rua', () {
    late DatabaseService db;

    setUp(() async {
      db = DatabaseService(
        customDbPath: inMemoryDatabasePath,
        customDatabaseFactory: databaseFactoryFfi,
      );

      await db.insertPin(
        EstablishmentPin(
          latitude: -10.1654,
          longitude: -48.3312,
          category: 'Hortifruti / Sacolão',
          type: EstablishmentType.saudavel,
          createdAt: DateTime(2026, 11, 22, 10, 0),
          hasQuestionnaire: true,
          address: const AddressInfo(
            block: 'Quadra 403 Norte',
            street: 'Alameda 9',
            city: 'Palmas',
            state: 'TO',
          ),
          questionnaireAnswers: const [
            QuestionnaireAnswer(
              questionOrder: 1,
              questionId: 'variedade',
              questionText: 'Há boa variedade?',
              questionType: QuestionType.simNao,
              answerText: 'Sim',
            ),
          ],
        ),
      );

      await db.insertPin(
        EstablishmentPin(
          latitude: -10.2001,
          longitude: -48.3351,
          category: 'Bar / Distribuidora',
          type: EstablishmentType.naoSaudavel,
          createdAt: DateTime(2026, 11, 22, 11, 0),
          hasQuestionnaire: false,
          address: const AddressInfo(
            block: 'Quadra 104 Sul',
            street: 'Avenida JK',
            city: 'Palmas',
            state: 'TO',
          ),
        ),
      );

      await db.insertTrackPoint(
        TrackPoint(
          latitude: -10.1654,
          longitude: -48.3312,
          recordedAt: DateTime(2026, 11, 22, 10, 0),
          address: const AddressInfo(
            block: 'Quadra 403 Norte',
            street: 'Alameda 9',
          ),
        ),
      );
      await db.insertTrackPoint(
        TrackPoint(
          latitude: -10.1660,
          longitude: -48.3312,
          recordedAt: DateTime(2026, 11, 22, 10, 2),
          address: const AddressInfo(
            block: 'Quadra 403 Norte',
            street: 'Alameda 9',
          ),
        ),
      );
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets('separates reports by Quadra and by Rua and filters by locality', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(home: ReportsScreen(databaseService: db)),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      // Modo inicial: Por Quadra -> exibe Quadra 403 Norte e Quadra 104 Sul
      expect(find.text('Quadra 403 Norte'), findsOneWidget);
      expect(find.text('Quadra 104 Sul'), findsOneWidget);

      // Alterna para Por Rua -> exibe Alameda 9 e Avenida JK
      await tester.tap(find.byKey(const Key('group_by_rua')));
      await tester.pumpAndSettle();

      expect(find.text('Alameda 9'), findsOneWidget);
      expect(find.text('Avenida JK'), findsOneWidget);

      // Filtra por localidade "alameda 9" -> mantém apenas Alameda 9 e expande com respostas do questionário
      await tester.enterText(
        find.byKey(const Key('reports_search_field')),
        'alameda 9',
      );
      await tester.pumpAndSettle();

      expect(find.text('Alameda 9'), findsOneWidget);
      expect(find.text('Avenida JK'), findsNothing);
      expect(find.text('Hortifruti / Sacolão'), findsOneWidget);
      expect(find.text('Sim'), findsOneWidget);
    });
  });
}
