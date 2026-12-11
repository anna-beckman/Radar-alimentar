import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';

class DatabaseService {
  DatabaseService({
    this.customDbPath,
    this.customDatabaseFactory,
  });

  static const String _dbFileName = 'radar_alimentar.db';
  static const int _dbVersion = 3;

  static const String _pinsTable = 'pins';
  static const String _submissionsTable = 'questionnaire_submissions';
  static const String _answersTable = 'questionnaire_answers';
  static const String _trackPointsTable = 'track_points';
  static const String _notesTable = 'notes';

  static bool _ffiInitialized = false;

  final String? customDbPath;
  final DatabaseFactory? customDatabaseFactory;

  Database? _database;
  Future<Database>? _openingDatabase;

  DatabaseFactory _resolveFactory() {
    if (customDatabaseFactory != null) {
      return customDatabaseFactory!;
    }

    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      if (!_ffiInitialized) {
        sqfliteFfiInit();
        _ffiInitialized = true;
      }
      return databaseFactoryFfi;
    }

    return sqflite.databaseFactory;
  }

  Future<Database> get database async {
    if (_database != null && _database!.isOpen) {
      return _database!;
    }

    _openingDatabase ??= _openDatabase();
    try {
      _database = await _openingDatabase;
      return _database!;
    } finally {
      _openingDatabase = null;
    }
  }

  Future<Database> _openDatabase() async {
    final factory = _resolveFactory();
    final path = await _resolveDbPath(factory);

    return factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: _dbVersion,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await _createSchemaV2(db);
          await _createNotesTable(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _migrateV1ToV2(db);
          }
          if (oldVersion < 3) {
            await _createNotesTable(db);
          }
        },
      ),
    );
  }

  Future<void> _createSchemaV2(Database db) async {
    // 1. Ambientes registrados (ordem: nome do ambiente, tipo, questionário, coordenadas, endereço)
    await db.execute('''
      CREATE TABLE $_pinsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        environment_name TEXT NOT NULL,
        type TEXT NOT NULL,
        has_questionnaire INTEGER NOT NULL DEFAULT 0,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        street TEXT NOT NULL DEFAULT '',
        block TEXT NOT NULL DEFAULT '',
        neighborhood TEXT NOT NULL DEFAULT '',
        city TEXT NOT NULL DEFAULT '',
        state TEXT NOT NULL DEFAULT '',
        formatted_address TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');

    // 2. Questionários respondidos (ambiente, tipo, coordenadas, endereço e respostas)
    await db.execute('''
      CREATE TABLE $_submissionsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        pin_id INTEGER NOT NULL,
        environment_name TEXT NOT NULL,
        type TEXT NOT NULL,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        street TEXT NOT NULL DEFAULT '',
        block TEXT NOT NULL DEFAULT '',
        neighborhood TEXT NOT NULL DEFAULT '',
        city TEXT NOT NULL DEFAULT '',
        state TEXT NOT NULL DEFAULT '',
        formatted_address TEXT NOT NULL DEFAULT '',
        answers_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        FOREIGN KEY (pin_id) REFERENCES $_pinsTable(id) ON DELETE CASCADE
      )
    ''');

    // 3. Respostas normalizadas em ordem das perguntas (múltipla escolha / sim-não / texto)
    await db.execute('''
      CREATE TABLE $_answersTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        submission_id INTEGER NOT NULL,
        pin_id INTEGER NOT NULL,
        question_order INTEGER NOT NULL,
        question_id TEXT NOT NULL,
        question_text TEXT NOT NULL,
        question_type TEXT NOT NULL,
        answer_text TEXT NOT NULL,
        FOREIGN KEY (submission_id) REFERENCES $_submissionsTable(id) ON DELETE CASCADE,
        FOREIGN KEY (pin_id) REFERENCES $_pinsTable(id) ON DELETE CASCADE
      )
    ''');

    // 4. Todo o espaço percorrido com informações de endereço e localidade filtrável
    await db.execute('''
      CREATE TABLE $_trackPointsTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        street TEXT NOT NULL DEFAULT '',
        block TEXT NOT NULL DEFAULT '',
        neighborhood TEXT NOT NULL DEFAULT '',
        city TEXT NOT NULL DEFAULT '',
        state TEXT NOT NULL DEFAULT '',
        formatted_address TEXT NOT NULL DEFAULT '',
        locality_label TEXT NOT NULL DEFAULT '',
        recorded_at TEXT NOT NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_pins_block_street ON $_pinsTable(block, street)',
    );
    await db.execute(
      'CREATE INDEX idx_track_locality ON $_trackPointsTable(block, street, locality_label)',
    );
    await db.execute(
      'CREATE INDEX idx_answers_pin ON $_answersTable(pin_id, question_order)',
    );
  }

  Future<void> _createNotesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_notesTable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        scope TEXT NOT NULL,
        pin_id INTEGER,
        establishment_name TEXT NOT NULL DEFAULT '',
        street TEXT NOT NULL DEFAULT '',
        block TEXT NOT NULL DEFAULT '',
        neighborhood TEXT NOT NULL DEFAULT '',
        city TEXT NOT NULL DEFAULT '',
        state TEXT NOT NULL DEFAULT '',
        formatted_address TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '',
        content TEXT NOT NULL,
        latitude REAL,
        longitude REAL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (pin_id) REFERENCES $_pinsTable(id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_notes_scope_loc ON $_notesTable(scope, block, street)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_notes_pin ON $_notesTable(pin_id)',
    );
  }

  Future<void> _migrateV1ToV2(Database db) async {
    await db.execute('ALTER TABLE $_pinsTable RENAME TO ${_pinsTable}_v1');
    await db.execute(
      'ALTER TABLE $_trackPointsTable RENAME TO ${_trackPointsTable}_v1',
    );

    await _createSchemaV2(db);

    await db.execute('''
      INSERT INTO $_pinsTable (
        id, environment_name, type, has_questionnaire,
        latitude, longitude, created_at
      )
      SELECT id, category, type, 0, latitude, longitude, created_at
      FROM ${_pinsTable}_v1
    ''');

    await db.execute('''
      INSERT INTO $_trackPointsTable (
        id, latitude, longitude, recorded_at
      )
      SELECT id, latitude, longitude, recorded_at
      FROM ${_trackPointsTable}_v1
    ''');

    await db.execute('DROP TABLE ${_pinsTable}_v1');
    await db.execute('DROP TABLE ${_trackPointsTable}_v1');
  }

  Future<String> _resolveDbPath(DatabaseFactory factory) async {
    if (customDbPath != null) {
      return customDbPath!;
    }

    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      final dir = await getApplicationSupportDirectory();
      await dir.create(recursive: true);
      return p.join(dir.path, _dbFileName);
    }

    final dbDir = await factory.getDatabasesPath();
    return p.join(dbDir, _dbFileName);
  }

  Future<EstablishmentPin> insertPin(EstablishmentPin pin) async {
    final db = await database;
    final hasQ = pin.hasQuestionnaire || pin.questionnaireAnswers.isNotEmpty;
    final normalizedPin = pin.copyWith(hasQuestionnaire: hasQ);

    final savedId = await db.transaction<int>((txn) async {
      final pinId = await txn.insert(
        _pinsTable,
        normalizedPin.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      if (hasQ) {
        final orderedAnswers = [...normalizedPin.questionnaireAnswers]
          ..sort((a, b) => a.questionOrder.compareTo(b.questionOrder));

        final submissionId = await txn.insert(
          _submissionsTable,
          {
            'pin_id': pinId,
            'environment_name': normalizedPin.environmentName,
            'type': normalizedPin.type.dbValue,
            'latitude': normalizedPin.latitude,
            'longitude': normalizedPin.longitude,
            ...normalizedPin.address.toDbColumns(),
            'answers_json': jsonEncode(
              orderedAnswers.map((a) => a.toJson()).toList(),
            ),
            'created_at': normalizedPin.createdAt.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        for (final answer in orderedAnswers) {
          await txn.insert(
            _answersTable,
            answer.toDbMap(submissionId: submissionId, pinId: pinId),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }

      return pinId;
    });

    return normalizedPin.copyWith(id: savedId);
  }

  Future<List<EstablishmentPin>> getPins({
    String? localityFilter,
    String? blockFilter,
    String? streetFilter,
    EstablishmentType? typeFilter,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (typeFilter != null) {
      whereClauses.add('type = ?');
      whereArgs.add(typeFilter.dbValue);
    }
    if (blockFilter != null && blockFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(block) = LOWER(?)');
      whereArgs.add(blockFilter.trim());
    }
    if (streetFilter != null && streetFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(street) = LOWER(?)');
      whereArgs.add(streetFilter.trim());
    }

    final rows = await db.query(
      _pinsTable,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'id DESC',
    );

    if (rows.isEmpty) return const [];

    final answerRows = await db.query(
      _answersTable,
      orderBy: 'pin_id ASC, question_order ASC',
    );

    final answersByPin = <int, List<QuestionnaireAnswer>>{};
    for (final row in answerRows) {
      final pinId = (row['pin_id'] as num).toInt();
      answersByPin
          .putIfAbsent(pinId, () => <QuestionnaireAnswer>[])
          .add(QuestionnaireAnswer.fromDbMap(row));
    }

    final noteRows = await db.query(
      _notesTable,
      where: 'pin_id IS NOT NULL',
      orderBy: 'updated_at DESC, id DESC',
    );
    final notesByPin = <int, List<FieldNote>>{};
    for (final row in noteRows) {
      final pinId = (row['pin_id'] as num?)?.toInt();
      if (pinId == null) continue;
      notesByPin
          .putIfAbsent(pinId, () => <FieldNote>[])
          .add(FieldNote.fromMap(row));
    }

    var pins = rows.map((row) {
      final id = (row['id'] as num).toInt();
      return EstablishmentPin.fromMap(
        row,
        answers: answersByPin[id] ?? const [],
        notes: notesByPin[id] ?? const [],
      );
    }).toList();

    if (localityFilter != null && localityFilter.trim().isNotEmpty) {
      pins = pins
          .where((pin) => pin.address.matchesQuery(localityFilter))
          .toList();
    }

    return pins;
  }

  Future<List<QuestionnaireSubmission>> getQuestionnaireSubmissions({
    String? localityFilter,
  }) async {
    final db = await database;
    final rows = await db.query(
      _submissionsTable,
      orderBy: 'id DESC',
    );

    if (rows.isEmpty) return const [];

    final answerRows = await db.query(
      _answersTable,
      orderBy: 'submission_id ASC, question_order ASC',
    );

    final answersBySubmission = <int, List<QuestionnaireAnswer>>{};
    for (final row in answerRows) {
      final submissionId = (row['submission_id'] as num).toInt();
      answersBySubmission
          .putIfAbsent(submissionId, () => <QuestionnaireAnswer>[])
          .add(QuestionnaireAnswer.fromDbMap(row));
    }

    var submissions = rows.map((row) {
      final id = (row['id'] as num).toInt();
      final fallbackAnswers = <QuestionnaireAnswer>[];
      final storedAnswers = answersBySubmission[id];
      if (storedAnswers == null) {
        final rawJson = (row['answers_json'] as String?) ?? '[]';
        final decoded = jsonDecode(rawJson);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              fallbackAnswers.add(QuestionnaireAnswer.fromJson(item));
            }
          }
        }
      }

      return QuestionnaireSubmission(
        id: id,
        pinId: (row['pin_id'] as num).toInt(),
        environmentName: (row['environment_name'] as String?) ?? '',
        type: EstablishmentType.fromDbValue((row['type'] as String?) ?? ''),
        latitude: (row['latitude'] as num).toDouble(),
        longitude: (row['longitude'] as num).toDouble(),
        address: AddressInfo.fromDbMap(row),
        answers: storedAnswers ?? fallbackAnswers,
        createdAt: DateTime.parse(row['created_at'] as String),
      );
    }).toList();

    if (localityFilter != null && localityFilter.trim().isNotEmpty) {
      submissions = submissions
          .where((sub) => sub.address.matchesQuery(localityFilter))
          .toList();
    }

    return submissions;
  }

  Future<void> deletePin(int id) async {
    final db = await database;
    await db.delete(
      _pinsTable,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> clearPins() async {
    final db = await database;
    await db.delete(_pinsTable);
  }

  Future<TrackPoint> insertTrackPoint(TrackPoint point) async {
    final db = await database;
    final id = await db.insert(
      _trackPointsTable,
      point.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return point.copyWith(id: id);
  }

  Future<List<TrackPoint>> getTrackPoints({
    String? localityFilter,
    String? blockFilter,
    String? streetFilter,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (blockFilter != null && blockFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(block) = LOWER(?)');
      whereArgs.add(blockFilter.trim());
    }
    if (streetFilter != null && streetFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(street) = LOWER(?)');
      whereArgs.add(streetFilter.trim());
    }

    final rows = await db.query(
      _trackPointsTable,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'id ASC',
    );

    var points = rows.map(TrackPoint.fromMap).toList();

    if (localityFilter != null && localityFilter.trim().isNotEmpty) {
      points = points.where((point) {
        if (point.address.matchesQuery(localityFilter)) return true;
        final normalizedLabel = AddressInfo.normalizeForSearch(
          point.localityLabel,
        );
        final tokens = AddressInfo.normalizeForSearch(localityFilter)
            .split(RegExp(r'[\s,]+'))
            .where((t) => t.isNotEmpty);
        return tokens.every(normalizedLabel.contains);
      }).toList();
    }

    return points;
  }

  Future<void> clearTrackPoints() async {
    final db = await database;
    await db.delete(_trackPointsTable);
  }

  Future<FieldNote> insertNote(FieldNote note) async {
    final db = await database;
    final id = await db.insert(
      _notesTable,
      note.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return note.copyWith(id: id);
  }

  Future<FieldNote> updateNote(FieldNote note) async {
    final id = note.id;
    if (id == null) {
      return insertNote(note);
    }
    final db = await database;
    final updated = note.copyWith(updatedAt: DateTime.now());
    await db.update(
      _notesTable,
      updated.toMap(),
      where: 'id = ?',
      whereArgs: [id],
    );
    return updated;
  }

  Future<void> deleteNote(int id) async {
    final db = await database;
    await db.delete(
      _notesTable,
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<FieldNote>> getNotes({
    NoteScope? scope,
    int? pinId,
    String? blockFilter,
    String? streetFilter,
    String? localityFilter,
  }) async {
    final db = await database;

    final whereClauses = <String>[];
    final whereArgs = <Object?>[];

    if (scope != null) {
      whereClauses.add('scope = ?');
      whereArgs.add(scope.dbValue);
    }
    if (pinId != null) {
      whereClauses.add('pin_id = ?');
      whereArgs.add(pinId);
    }
    if (blockFilter != null && blockFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(block) = LOWER(?)');
      whereArgs.add(blockFilter.trim());
    }
    if (streetFilter != null && streetFilter.trim().isNotEmpty) {
      whereClauses.add('LOWER(street) = LOWER(?)');
      whereArgs.add(streetFilter.trim());
    }

    final rows = await db.query(
      _notesTable,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'updated_at DESC, id DESC',
    );

    var notes = rows.map(FieldNote.fromMap).toList();

    if (localityFilter != null && localityFilter.trim().isNotEmpty) {
      notes = notes.where((note) => note.matchesQuery(localityFilter)).toList();
    }

    return notes;
  }

  Future<void> close() async {
    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }
  }
}
