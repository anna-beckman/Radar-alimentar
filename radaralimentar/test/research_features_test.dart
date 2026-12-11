import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:radaralimentar/models/address_info.dart';
import 'package:radaralimentar/models/environment_config.dart';
import 'package:radaralimentar/models/establishment_pin.dart';
import 'package:radaralimentar/models/field_note.dart';
import 'package:radaralimentar/models/track_point.dart';
import 'package:radaralimentar/screens/block_map_viewer_screen.dart';
import 'package:radaralimentar/screens/home_screen.dart';
import 'package:radaralimentar/screens/notes_screen.dart';
import 'package:radaralimentar/screens/questionnaire_report_screen.dart';
import 'package:radaralimentar/screens/reports_screen.dart';
import 'package:radaralimentar/services/database_service.dart';
import 'package:radaralimentar/services/geocoding_service.dart';
import 'package:radaralimentar/services/location_service.dart';
import 'package:radaralimentar/services/report_export_service.dart';
import 'package:radaralimentar/widgets/research_charts.dart';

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
  _FakeGeocodingService(this.address);

  final AddressInfo address;

  @override
  Future<AddressInfo> reverseGeocode(
    LatLng position, {
    bool forceRefresh = false,
  }) async => address;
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

  group('FieldNote SQLite v3 & ReportExportService tests', () {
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
      'persists notes by establishment, street and block and links notes to pins',
      () async {
        const addr = AddressInfo(
          block: 'Quadra 403 Norte',
          street: 'Alameda 9',
          neighborhood: 'Plano Diretor Norte',
          city: 'Palmas',
          state: 'TO',
        );

        final savedPin = await db.insertPin(
          EstablishmentPin(
            latitude: -10.1654,
            longitude: -48.3312,
            category: 'Hortifrutis / Frutarias',
            type: EstablishmentType.saudavel,
            createdAt: DateTime(2026, 11, 27, 10, 0),
            hasQuestionnaire: true,
            address: addr,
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
                questionText: 'Qualidade visual',
                questionType: QuestionType.multiplaEscolha,
                answerText: 'Ótima',
              ),
              QuestionnaireAnswer(
                questionOrder: 3,
                questionId: 'obs',
                questionText: 'Observações',
                questionType: QuestionType.texto,
                answerText: 'Produtos da agricultura familiar',
              ),
            ],
          ),
        );

        final now = DateTime(2026, 11, 27, 10, 15);
        await db.insertNote(
          FieldNote(
            scope: NoteScope.establishment,
            pinId: savedPin.id,
            establishmentName: savedPin.environmentName,
            address: addr,
            title: 'Preços acessíveis',
            content: 'Frutas frescas com placa de produtor local.',
            latitude: savedPin.latitude,
            longitude: savedPin.longitude,
            createdAt: now,
            updatedAt: now,
          ),
        );

        await db.insertNote(
          FieldNote(
            scope: NoteScope.street,
            address: addr,
            title: 'Fluxo na alameda',
            content: 'Grande movimento de pedestres perto da escola.',
            latitude: -10.1655,
            longitude: -48.3313,
            createdAt: now,
            updatedAt: now,
          ),
        );

        await db.insertNote(
          FieldNote(
            scope: NoteScope.block,
            address: const AddressInfo(block: 'Quadra 403 Norte'),
            title: 'Perfil da quadra',
            content: 'Quadra predominantemente residencial com pequeno comércio.',
            createdAt: now,
            updatedAt: now,
          ),
        );

        await db.insertTrackPoint(
          TrackPoint(
            latitude: -10.1650,
            longitude: -48.3310,
            recordedAt: DateTime(2026, 11, 27, 9, 55),
            address: addr,
          ),
        );
        await db.insertTrackPoint(
          TrackPoint(
            latitude: -10.1658,
            longitude: -48.3314,
            recordedAt: DateTime(2026, 11, 27, 10, 5),
            address: addr,
          ),
        );

        final pins = await db.getPins();
        final tracks = await db.getTrackPoints();
        final notes = await db.getNotes();

        expect(pins, hasLength(1));
        expect(pins.first.hasNotes, isTrue);
        expect(pins.first.noteCount, 1);
        expect(notes, hasLength(3));
        expect(await db.getNotes(scope: NoteScope.establishment), hasLength(1));
        expect(await db.getNotes(scope: NoteScope.street), hasLength(1));
        expect(await db.getNotes(scope: NoteScope.block), hasLength(1));

        // 1. Full JSON report contains all sections
        final fullJson = ReportExportService.buildFullJsonString(
          pins: pins,
          trackPoints: tracks,
          notes: notes,
        );
        final decoded = jsonDecode(fullJson) as Map<String, dynamic>;
        expect(decoded['resumo_geral']['total_notas'], 3);
        expect(decoded['quadras'], isNotEmpty);
        expect(decoded['ruas'], isNotEmpty);
        expect(decoded['estabelecimentos_pins'], hasLength(1));
        expect(decoded['questionarios'], hasLength(1));
        expect(decoded['notas']['por_estabelecimento'], hasLength(1));
        expect(decoded['notas']['por_rua'], hasLength(1));
        expect(decoded['notas']['por_quadra'], hasLength(1));
        expect(decoded['caminhos_percorridos'], hasLength(2));

        // 2. GeoJSON includes LineString and Points
        final geoJson = ReportExportService.buildGeoJsonString(
          pins: pins,
          trackPoints: tracks,
          notes: notes,
        );
        final geoDecoded = jsonDecode(geoJson) as Map<String, dynamic>;
        expect(geoDecoded['type'], 'FeatureCollection');
        final features = geoDecoded['features'] as List<dynamic>;
        expect(
          features.any((f) => f['geometry']['type'] == 'LineString'),
          isTrue,
        );
        expect(
          features.any((f) => f['properties']['camada'] == 'estabelecimento'),
          isTrue,
        );

        // 3. Spreadsheet CSV & TSV contain answers + linked notes
        final qCsv = ReportExportService.buildQuestionnaireSpreadsheetCsv(
          questionnairePins: pins,
          allNotes: notes,
        );
        expect(qCsv, contains('Há boa variedade de frutas?'));
        expect(qCsv, contains('Preços acessíveis'));
        expect(qCsv, contains('Fluxo na alameda'));
        expect(qCsv, contains('Perfil da quadra'));

        final qTsv = ReportExportService.buildQuestionnaireSpreadsheetTsv(
          questionnairePins: pins,
          allNotes: notes,
        );
        expect(qTsv, contains('\t'));
        expect(qTsv, contains('Produtos da agricultura familiar'));

        // 4. PDFs generate valid PDF headers
        final fullPdf = await ReportExportService.buildFullReportPdf(
          pins: pins,
          trackPoints: tracks,
          notes: notes,
        );
        expect(utf8.decode(fullPdf.take(5).toList()), '%PDF-');

        final qPdf = await ReportExportService.buildQuestionnaireReportPdf(
          questionnairePins: pins,
          allNotes: notes,
        );
        expect(utf8.decode(qPdf.take(5).toList()), '%PDF-');

        // 5. ZIP research bundle includes all CSVs, JSON, GeoJSON, PDFs, and PNG
        final zipBytes = await ReportExportService.buildResearchZipBytes(
          pins: pins,
          trackPoints: tracks,
          notes: notes,
          images: {'mapa_quadra': _SilentTileProvider._transparentPng},
        );
        final archive = ZipDecoder().decodeBytes(zipBytes);
        final names = archive.files.map((f) => f.name).toSet();
        expect(names, contains('relatorio_completo.json'));
        expect(names, contains('mapa_pesquisa.geojson'));
        expect(names, contains('relatorio_final.pdf'));
        expect(names, contains('relatorio_questionarios.pdf'));
        expect(names, contains('planilhas/questionarios_planilha.csv'));
        expect(names, contains('planilhas/estabelecimentos_pins.csv'));
        expect(names, contains('planilhas/notas_campo.csv'));
        expect(names, contains('planilhas/caminhos_percorridos.csv'));
        expect(names, contains('planilhas/resumo_quadras.csv'));
        expect(names, contains('planilhas/resumo_ruas.csv'));
        expect(names, contains('imagens/mapa_quadra.png'));

        // 6. Deleting pin cascades establishment note, keeps street/block notes
        await db.deletePin(savedPin.id!);
        final remainingNotes = await db.getNotes();
        expect(remainingNotes, hasLength(2));
        expect(
          remainingNotes.every((n) => n.scope != NoteScope.establishment),
          isTrue,
        );
      },
    );
  });

  group('Notepad, Block Map Viewer and Questionnaire Report UI tests', () {
    late DatabaseService db;
    late _FakeLocationService fakeLocation;
    late _FakeGeocodingService fakeGeocoder;

    setUp(() async {
      db = DatabaseService(
        customDbPath: inMemoryDatabasePath,
        customDatabaseFactory: databaseFactoryFfi,
      );
      fakeLocation = _FakeLocationService(const LatLng(-10.1654, -48.3312));
      fakeGeocoder = _FakeGeocodingService(
        const AddressInfo(
          block: 'Quadra 403 Norte',
          street: 'Alameda 9',
          city: 'Palmas',
          state: 'TO',
        ),
      );

      final pin = await db.insertPin(
        EstablishmentPin(
          latitude: -10.1654,
          longitude: -48.3312,
          category: 'Hortifrutis / Frutarias',
          type: EstablishmentType.saudavel,
          createdAt: DateTime(2026, 11, 27, 10, 0),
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
              questionText: 'Há boa variedade de frutas?',
              questionType: QuestionType.simNao,
              answerText: 'Sim',
            ),
            QuestionnaireAnswer(
              questionOrder: 2,
              questionId: 'obs',
              questionText: 'Observações',
              questionType: QuestionType.texto,
              answerText: 'Excelente oferta de verduras',
            ),
          ],
        ),
      );

      final now = DateTime(2026, 11, 27, 10, 10);
      await db.insertNote(
        FieldNote(
          scope: NoteScope.establishment,
          pinId: pin.id,
          establishmentName: pin.environmentName,
          address: pin.address,
          title: 'Observação do local',
          content: 'Aceita vale-alimentação e tem hortaliças frescas.',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await db.insertNote(
        FieldNote(
          scope: NoteScope.block,
          address: const AddressInfo(block: 'Quadra 403 Norte'),
          title: 'Acesso da quadra',
          content: 'Boa arborização e calçadas acessíveis.',
          createdAt: now,
          updatedAt: now,
        ),
      );

      await db.insertTrackPoint(
        TrackPoint(
          latitude: -10.1652,
          longitude: -48.3310,
          recordedAt: DateTime(2026, 11, 27, 9, 50),
          address: const AddressInfo(
            block: 'Quadra 403 Norte',
            street: 'Alameda 9',
          ),
        ),
      );
      await db.insertTrackPoint(
        TrackPoint(
          latitude: -10.1659,
          longitude: -48.3315,
          recordedAt: DateTime(2026, 11, 27, 10, 2),
          address: const AddressInfo(
            block: 'Quadra 403 Norte',
            street: 'Alameda 9',
          ),
        ),
      );
    });

    tearDown(() async {
      await fakeLocation.dispose();
      await db.close();
    });

    testWidgets(
      'HomeScreen shows note icon on establishment record and opens NotesScreen',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Future<void> settleAsync() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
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
              tileProvider: _SilentTileProvider(),
            ),
          ),
        );
        await settleAsync();

        // Botão de Bloco de Notas na AppBar e ícone de nota no registro do estabelecimento
        expect(find.byKey(const Key('open_notes_button')), findsOneWidget);
        expect(find.byKey(const Key('pin_note_button_1')), findsOneWidget);

        // Abre notas diretamente pelo ícone de nota no registro do estabelecimento
        final noteBtn = find.byKey(const Key('pin_note_button_1'));
        await tester.ensureVisible(noteBtn);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(noteBtn);
        await settleAsync();

        expect(find.text('Observação do local'), findsOneWidget);
        expect(
          find.text('Aceita vale-alimentação e tem hortaliças frescas.'),
          findsOneWidget,
        );
      },
    );

    testWidgets('NotesScreen allows creating notes by Street and Quadra', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> settleAsync() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tester.pumpWidget(
        MaterialApp(
          home: NotesScreen(
            databaseService: db,
            initialAddress: const AddressInfo(
              block: 'Quadra 403 Norte',
              street: 'Alameda 9',
            ),
          ),
        ),
      );
      await settleAsync();

      expect(find.text('Observação do local'), findsOneWidget);
      expect(find.text('Acesso da quadra'), findsOneWidget);

      // Cria nova nota por Rua
      await tester.tap(find.byKey(const Key('add_note_fab')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Rua').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('note_title_field')),
        'Iluminação da rua',
      );
      await tester.enterText(
        find.byKey(const Key('note_content_field')),
        'Rua bem iluminada no período noturno.',
      );
      final saveBtn = find.byKey(const Key('note_save_button'));
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await settleAsync();
      await settleAsync();

      expect(find.text('Iluminação da rua'), findsOneWidget);
      final savedStreetNotes = await tester.runAsync(
        () => db.getNotes(scope: NoteScope.street),
      );
      expect(savedStreetNotes, hasLength(1));
    });

    testWidgets(
      'ReportsScreen opens Block Map Viewer and Special Questionnaire Report with charts and spreadsheet',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Future<void> settleAsync() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }

        await tester.pumpWidget(
          MaterialApp(
            home: ReportsScreen(
              databaseService: db,
              tileProvider: _SilentTileProvider(),
            ),
          ),
        );
        await settleAsync();

        expect(find.text('Quadra 403 Norte'), findsOneWidget);
        final openMapBtn = find.byKey(
          const Key('open_group_map_Quadra 403 Norte'),
        );
        expect(openMapBtn, findsOneWidget);

        // 1. Abre o mapa da quadra mostrando caminho percorrido e todos os pins
        await tester.ensureVisible(openMapBtn);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(openMapBtn);
        await settleAsync();

        expect(find.byType(BlockMapViewerScreen), findsOneWidget);
        expect(find.byType(FlutterMap), findsOneWidget);
        expect(find.byType(PolylineLayer), findsOneWidget);
        expect(
          find.byKey(const Key('export_block_map_png_button')),
          findsOneWidget,
        );

        // Volta para relatórios
        await tester.pageBack();
        await settleAsync();
        await settleAsync();

        // 2. Abre o Relatório Especial de Questionários
        final qBtn = find.byKey(const Key('open_questionnaire_report_button'));
        await tester.ensureVisible(qBtn);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(qBtn);
        await settleAsync();

        expect(find.byType(QuestionnaireReportScreen), findsOneWidget);
        expect(find.byType(DonutChartCard), findsWidgets);
        expect(find.byType(HorizontalBarChartCard), findsWidgets);

        // Alterna para a aba Planilha
        await tester.tap(find.byKey(const Key('q_tab_spreadsheet')));
        await tester.pumpAndSettle();
        expect(find.byType(DataTable), findsOneWidget);
        expect(find.text('Hortifrutis / Frutarias'), findsOneWidget);
        expect(find.text('Sim'), findsOneWidget);

        // Alterna para a aba Registros & Notas
        await tester.tap(find.byKey(const Key('q_tab_records')));
        await tester.pumpAndSettle();
        expect(find.text('Registros de Notas Associados'), findsOneWidget);
        expect(
          find.textContaining('Observação do local'),
          findsOneWidget,
        );
      },
    );
  });
}
