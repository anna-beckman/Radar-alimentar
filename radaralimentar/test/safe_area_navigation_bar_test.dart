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
import 'package:radaralimentar/screens/block_map_viewer_screen.dart';
import 'package:radaralimentar/screens/home_screen.dart';
import 'package:radaralimentar/screens/notes_screen.dart';
import 'package:radaralimentar/screens/questionnaire_report_screen.dart';
import 'package:radaralimentar/screens/reports_screen.dart';
import 'package:radaralimentar/services/config_service.dart';
import 'package:radaralimentar/services/database_service.dart';
import 'package:radaralimentar/services/geocoding_service.dart';
import 'package:radaralimentar/services/location_service.dart';
import 'package:radaralimentar/widgets/note_editor_modal.dart';
import 'package:radaralimentar/widgets/pin_notes_sheet.dart';
import 'package:radaralimentar/widgets/questionnaire_modal.dart';

class _FakeLocationService implements LocationService {
  _FakeLocationService(this.initialLocation);

  final LatLng initialLocation;
  final StreamController<LatLng> controller =
      StreamController<LatLng>.broadcast();

  @override
  Future<LocationAccessResult> ensureAccess() async =>
      const LocationAccessResult(
        status: LocationAccessStatus.ready,
        message: 'GPS ativo',
      );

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
  const _FakeGeocodingService();

  @override
  Future<AddressInfo> reverseGeocode(
    LatLng position, {
    bool forceRefresh = false,
  }) async =>
      const AddressInfo(
        block: 'Quadra 403 Norte',
        street: 'Alameda 9',
        city: 'Palmas',
        state: 'TO',
      );
}

class _TestConfigService extends ConfigService {
  const _TestConfigService();

  @override
  Future<EnvironmentCatalog> loadCatalog() async {
    return EnvironmentCatalog.fromJsonStrings(
      environmentsJson: '''
      [
        {"nome": "Feira livre", "tipo": "saudavel", "questionario": false},
        {"nome": "CRAS", "tipo": "saudavel", "questionario": true}
      ]
      ''',
      questionnairesJson: '''
      [
        {
          "ambiente": "CRAS",
          "tipo": "saudavel",
          "perguntas": [
            {
              "id": "cras_identificacao",
              "pergunta": "O prédio possui placa oficial de identificação visível?",
              "tipo": "sim_nao",
              "opcoes": ["Sim", "Não"],
              "obrigatoria": true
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

  group('Samsung navigation bar SafeArea protection across all screens', () {
    const double logicalWidth = 360;
    const double logicalHeight = 800;
    const double statusBarHeight = 32;
    const double navBarHeight = 48;
    const double maxSafeBottom = logicalHeight - navBarHeight;

    late DatabaseService db;
    late _FakeLocationService fakeLocation;
    late EstablishmentPin samplePin;

    void configureSamsungViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(logicalWidth * 2, logicalHeight * 2);
      tester.view.devicePixelRatio = 2.0;
      tester.view.padding = const FakeViewPadding(
        top: statusBarHeight * 2,
        bottom: navBarHeight * 2,
      );
      tester.view.viewPadding = const FakeViewPadding(
        top: statusBarHeight * 2,
        bottom: navBarHeight * 2,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
    }

    Future<void> settleAsync(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    setUp(() async {
      db = DatabaseService(
        customDbPath: inMemoryDatabasePath,
        customDatabaseFactory: databaseFactoryFfi,
      );
      fakeLocation = _FakeLocationService(const LatLng(-10.1654, -48.3312));
      samplePin = await db.insertPin(
        EstablishmentPin(
          latitude: -10.1654,
          longitude: -48.3312,
          category: 'Praça',
          type: EstablishmentType.saudavel,
          createdAt: DateTime(2026, 12, 11, 10, 0),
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
              questionId: 'iluminacao_artificial',
              questionText: 'Há postes de iluminação artificial?',
              questionType: QuestionType.simNao,
              answerText: 'Sim',
            ),
          ],
        ),
      );
    });

    tearDown(() async {
      await fakeLocation.dispose();
      await db.close();
    });

    testWidgets('HomeScreen body stays above bottom navigation bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: HomeScreen(
            databaseService: db,
            locationService: fakeLocation,
            geocodingService: const _FakeGeocodingService(),
            tileProvider: _SilentTileProvider(),
          ),
        ),
      );
      await settleAsync(tester);

      final scrollViewRect = tester.getRect(find.byType(SingleChildScrollView).first);
      expect(scrollViewRect.bottom, lessThanOrEqualTo(maxSafeBottom));
    });

    testWidgets('ReportsScreen body stays above bottom navigation bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: ReportsScreen(
            databaseService: db,
            tileProvider: _SilentTileProvider(),
          ),
        ),
      );
      await settleAsync(tester);

      final listRect = tester.getRect(find.byType(ListView).first);
      expect(listRect.bottom, lessThanOrEqualTo(maxSafeBottom));
    });

    testWidgets('NotesScreen body and FAB stay above bottom navigation bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: NotesScreen(databaseService: db),
        ),
      );
      await settleAsync(tester);

      final listRect = tester.getRect(find.byType(ListView).first);
      final fabRect = tester.getRect(find.byKey(const Key('add_note_fab')));
      expect(listRect.bottom, lessThanOrEqualTo(maxSafeBottom));
      expect(fabRect.bottom, lessThanOrEqualTo(maxSafeBottom));
    });

    testWidgets('BlockMapViewerScreen metrics bar stays above bottom nav bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: BlockMapViewerScreen(
            title: 'Quadra 403 Norte',
            subtitle: '1 ambiente',
            pins: [samplePin],
            trackPoints: const [],
            notes: const [],
            databaseService: db,
            tileProvider: _SilentTileProvider(),
          ),
        ),
      );
      await settleAsync(tester);

      final repaintRect = tester.getRect(
        find.descendant(
          of: find.byType(SafeArea),
          matching: find.byType(RepaintBoundary),
        ).first,
      );
      expect(repaintRect.bottom, lessThanOrEqualTo(maxSafeBottom));
    });

    testWidgets('QuestionnaireReportScreen body stays above bottom nav bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: QuestionnaireReportScreen(databaseService: db),
        ),
      );
      await settleAsync(tester);

      final tabViewRect = tester.getRect(find.byType(TabBarView));
      expect(tabViewRect.bottom, lessThanOrEqualTo(maxSafeBottom));
    });

    testWidgets('All modal bottom sheets keep action buttons above bottom nav bar', (
      tester,
    ) async {
      configureSamsungViewport(tester);
      late BuildContext hostContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      // 1. QuestionnaireModal
      unawaited(
        showQuestionnaireModal(
          context: hostContext,
          questionnaire: const QuestionnaireConfig(
            environmentName: 'CRAS',
            type: EstablishmentType.saudavel,
            questions: [
              QuestionnaireQuestion(
                id: 'cras_identificacao',
                prompt: 'Possui placa?',
                type: QuestionType.simNao,
                options: ['Sim', 'Não'],
                required: true,
              ),
            ],
          ),
          type: EstablishmentType.saudavel,
          coordinates: const LatLng(-10.1654, -48.3312),
          initialAddress: samplePin.address,
        ),
      );
      await tester.pumpAndSettle();

      final qSaveRect = tester.getRect(
        find.byKey(const Key('questionnaire_save_button')),
      );
      expect(qSaveRect.bottom, lessThanOrEqualTo(maxSafeBottom));
      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();

      // 2. NoteEditorModal
      unawaited(
        showNoteEditorModal(
          context: hostContext,
          availablePins: [samplePin],
          initialAddress: samplePin.address,
        ),
      );
      await tester.pumpAndSettle();

      final noteSaveRect = tester.getRect(
        find.byKey(const Key('note_save_button')),
      );
      expect(noteSaveRect.bottom, lessThanOrEqualTo(maxSafeBottom));
      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();

      // 3. PinNotesSheet
      unawaited(
        showPinNotesSheet(
          context: hostContext,
          pin: samplePin,
          databaseService: db,
        ),
      );
      await settleAsync(tester);

      final pinAddRect = tester.getRect(
        find.byKey(const Key('pin_sheet_add_note_button')),
      );
      expect(pinAddRect.bottom, lessThanOrEqualTo(maxSafeBottom));
      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();
    });

    testWidgets(
      'Master monitoring switch is large, visible, blocks GPS/pins/questionnaires/notes when OFF, and resumes when ON',
      (tester) async {
        configureSamsungViewport(tester);

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              databaseService: db,
              locationService: fakeLocation,
              geocodingService: const _FakeGeocodingService(),
              configService: const _TestConfigService(),
              tileProvider: _SilentTileProvider(),
            ),
          ),
        );
        await settleAsync(tester);

        // Interruptor principal está visível e grande no topo da tela
        final bannerFinder = find.byKey(const Key('monitoring_master_banner'));
        final switchFinder = find.byKey(const Key('monitoring_master_switch'));
        expect(bannerFinder, findsOneWidget);
        expect(switchFinder, findsOneWidget);
        expect(find.text('Monitoramento LIGADO'), findsOneWidget);
        expect(tester.getRect(bannerFinder).height, greaterThanOrEqualTo(56));

        // Filtra por Saudável e seleciona CRAS (que possui questionário) enquanto ligado
        await tester.tap(find.byKey(const Key('type_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Saudável').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('category_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CRAS').last);
        await tester.pumpAndSettle();

        final tracksBeforeOff =
            (await tester.runAsync(() => db.getTrackPoints()))!.length;
        final pinsBeforeOff =
            (await tester.runAsync(() => db.getPins()))!.length;

        // Desliga o interruptor principal
        await tester.tap(switchFinder);
        await settleAsync(tester);
        expect(find.text('Monitoramento DESLIGADO'), findsOneWidget);

        // 1. Movimento GPS não deve gravar novos pontos de trajeto
        fakeLocation.controller.add(const LatLng(-10.1700, -48.3350));
        await settleAsync(tester);
        final tracksWhileOff =
            (await tester.runAsync(() => db.getTrackPoints()))!.length;
        expect(tracksWhileOff, equals(tracksBeforeOff));

        // 2. Tentar adicionar Pin / Questionário deve ser bloqueado
        await tester.tap(find.byKey(const Key('add_pin_button')));
        await settleAsync(tester);
        expect(find.byKey(const Key('questionnaire_save_button')), findsNothing);
        final pinsWhileOff =
            (await tester.runAsync(() => db.getPins()))!.length;
        expect(pinsWhileOff, equals(pinsBeforeOff));

        // 3. Tentar adicionar nota rápida de localidade deve ser bloqueado
        await tester.tap(find.byKey(const Key('quick_locality_note_button')));
        await settleAsync(tester);
        expect(find.byKey(const Key('note_save_button')), findsNothing);

        // 4. Ao abrir Bloco de Notas com monitoramento desligado, nova nota fica bloqueada
        await tester.tap(find.byKey(const Key('open_notes_button')));
        await settleAsync(tester);
        await tester.tap(find.byKey(const Key('add_note_fab')));
        await settleAsync(tester);
        expect(find.byKey(const Key('note_save_button')), findsNothing);
        await tester.pageBack();
        await settleAsync(tester);

        // 5. Liga novamente o monitoramento -> permite abrir questionário e gravar trajeto
        await tester.tap(switchFinder);
        await settleAsync(tester);
        expect(find.text('Monitoramento LIGADO'), findsOneWidget);

        fakeLocation.controller.add(const LatLng(-10.1720, -48.3360));
        await settleAsync(tester);
        final tracksAfterOn =
            (await tester.runAsync(() => db.getTrackPoints()))!.length;
        expect(tracksAfterOn, greaterThan(tracksWhileOff));

        await tester.tap(find.byKey(const Key('add_pin_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('questionnaire_save_button')), findsOneWidget);
      },
    );
  });
}
