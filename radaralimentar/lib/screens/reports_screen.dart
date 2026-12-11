import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';

import '../models/address_info.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';
import '../services/database_service.dart';
import '../services/report_export_service.dart';
import '../widgets/note_editor_modal.dart';
import '../widgets/pin_notes_sheet.dart';
import 'block_map_viewer_screen.dart';
import 'notes_screen.dart';
import 'questionnaire_report_screen.dart';

enum AddressGroupMode {
  quadra(
    label: 'Por Quadra',
    singular: 'Quadra',
    allLabel: 'Todas as quadras',
  ),
  rua(
    label: 'Por Rua',
    singular: 'Rua',
    allLabel: 'Todas as ruas',
  );

  const AddressGroupMode({
    required this.label,
    required this.singular,
    required this.allLabel,
  });

  final String label;
  final String singular;
  final String allLabel;
}

class _AddressReportGroup {
  const _AddressReportGroup({
    required this.groupName,
    required this.pins,
    required this.trackPoints,
    required this.localityNotes,
    required this.allGroupNotes,
    required this.distanceMeters,
    required this.subLocations,
  });

  final String groupName;
  final List<EstablishmentPin> pins;
  final List<TrackPoint> trackPoints;

  /// Notas vinculadas à quadra ou rua (escopo block/street).
  final List<FieldNote> localityNotes;

  /// Todas as notas relacionadas a este grupo (incluindo notas de estabelecimentos).
  final List<FieldNote> allGroupNotes;
  final double distanceMeters;
  final List<String> subLocations;

  int countByType(EstablishmentType type) =>
      pins.where((p) => p.type == type).length;

  int get questionnaireCount => pins
      .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
      .length;
}

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({
    super.key,
    required this.databaseService,
    this.tileProvider,
    this.isMonitoringEnabled = true,
  });

  final DatabaseService databaseService;
  final TileProvider? tileProvider;
  final bool isMonitoringEnabled;

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final GlobalKey _summaryCaptureKey = GlobalKey();

  AddressGroupMode _groupMode = AddressGroupMode.quadra;
  String? _selectedAddressKey;
  EstablishmentType? _typeFilter;
  bool _onlyWithQuestionnaire = false;
  bool _onlyWithNotes = false;
  String _searchQuery = '';

  bool _isLoading = true;
  bool _isExporting = false;
  List<EstablishmentPin> _allPins = [];
  List<TrackPoint> _allTrackPoints = [];
  List<FieldNote> _allNotes = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        widget.databaseService.getPins(),
        widget.databaseService.getTrackPoints(),
        widget.databaseService.getNotes(),
      ]);

      if (!mounted) return;
      setState(() {
        _allPins = results[0] as List<EstablishmentPin>;
        _allTrackPoints = results[1] as List<TrackPoint>;
        _allNotes = results[2] as List<FieldNote>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showSnackBar('Erro ao carregar relatórios: $e');
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  String _groupKeyForAddress(AddressInfo address) {
    return _groupMode == AddressGroupMode.quadra
        ? address.effectiveBlock
        : address.effectiveStreet;
  }

  String _secondaryKeyForAddress(AddressInfo address) {
    return _groupMode == AddressGroupMode.quadra
        ? address.street.trim()
        : address.block.trim();
  }

  List<String> _availableAddressKeys() {
    final keys = <String>{};
    for (final pin in _allPins) {
      keys.add(_groupKeyForAddress(pin.address));
    }
    for (final point in _allTrackPoints) {
      keys.add(_groupKeyForAddress(point.address));
    }
    for (final note in _allNotes) {
      if (_groupMode == AddressGroupMode.quadra &&
          (note.scope == NoteScope.block ||
              note.address.block.trim().isNotEmpty)) {
        keys.add(_groupKeyForAddress(note.address));
      } else if (_groupMode == AddressGroupMode.rua &&
          (note.scope == NoteScope.street ||
              note.address.street.trim().isNotEmpty)) {
        keys.add(_groupKeyForAddress(note.address));
      }
    }

    final fallback = _groupMode == AddressGroupMode.quadra
        ? 'Sem quadra'
        : 'Sem rua';
    final sorted = keys.toList()
      ..sort((a, b) {
        if (a == fallback) return 1;
        if (b == fallback) return -1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    return sorted;
  }

  bool _pinHasAnyNote(EstablishmentPin pin) {
    if (pin.hasNotes) return true;
    return _allNotes.any(
      (n) => n.scope == NoteScope.establishment && n.pinId == pin.id,
    );
  }

  List<EstablishmentPin> _getFilteredPins() {
    final query = _searchQuery.trim();
    final normQuery = AddressInfo.normalizeForSearch(query);

    return _allPins.where((pin) {
      if (_typeFilter != null && pin.type != _typeFilter) return false;
      if (_onlyWithQuestionnaire &&
          !pin.hasQuestionnaire &&
          pin.questionnaireAnswers.isEmpty) {
        return false;
      }
      if (_onlyWithNotes && !_pinHasAnyNote(pin)) {
        return false;
      }
      final key = _groupKeyForAddress(pin.address);
      if (_selectedAddressKey != null && key != _selectedAddressKey) {
        return false;
      }
      if (query.isNotEmpty) {
        final matchesAddress = pin.address.matchesQuery(query);
        final matchesEnv = AddressInfo.normalizeForSearch(
          pin.environmentName,
        ).contains(normQuery);
        final matchesNotes = pin.notes.any((n) => n.matchesQuery(query));
        if (!matchesAddress && !matchesEnv && !matchesNotes) return false;
      }
      return true;
    }).toList();
  }

  List<TrackPoint> _getFilteredTracks() {
    final query = _searchQuery.trim();
    final normQuery = AddressInfo.normalizeForSearch(query);

    return _allTrackPoints.where((point) {
      final key = _groupKeyForAddress(point.address);
      if (_selectedAddressKey != null && key != _selectedAddressKey) {
        return false;
      }
      if (query.isNotEmpty && !point.address.matchesQuery(query)) {
        final normLabel = AddressInfo.normalizeForSearch(point.localityLabel);
        if (!normLabel.contains(normQuery)) return false;
      }
      return true;
    }).toList();
  }

  List<FieldNote> _getFilteredNotes() {
    final query = _searchQuery.trim();

    return _allNotes.where((note) {
      final key = _groupKeyForAddress(note.address);
      if (_selectedAddressKey != null && key != _selectedAddressKey) {
        return false;
      }
      if (query.isNotEmpty && !note.matchesQuery(query)) {
        return false;
      }
      return true;
    }).toList();
  }

  List<_AddressReportGroup> _buildFilteredGroups() {
    final filteredPins = _getFilteredPins();
    final filteredTracks = _getFilteredTracks();
    final filteredNotes = _getFilteredNotes();

    final pinsByGroup = <String, List<EstablishmentPin>>{};
    final tracksByGroup = <String, List<TrackPoint>>{};
    final localityNotesByGroup = <String, List<FieldNote>>{};
    final allNotesByGroup = <String, List<FieldNote>>{};
    final allKeys = <String>{};

    for (final pin in filteredPins) {
      final key = _groupKeyForAddress(pin.address);
      allKeys.add(key);
      pinsByGroup.putIfAbsent(key, () => []).add(pin);
    }

    final includeTrackOnlyGroups =
        _typeFilter == null && !_onlyWithQuestionnaire && !_onlyWithNotes;
    for (final point in filteredTracks) {
      final key = _groupKeyForAddress(point.address);
      if (includeTrackOnlyGroups || pinsByGroup.containsKey(key)) {
        allKeys.add(key);
        tracksByGroup.putIfAbsent(key, () => []).add(point);
      }
    }

    final includeNoteOnlyGroups =
        _typeFilter == null && !_onlyWithQuestionnaire;
    for (final note in filteredNotes) {
      final matchesLocality = _groupMode == AddressGroupMode.quadra
          ? (note.scope == NoteScope.block ||
              note.address.block.trim().isNotEmpty)
          : (note.scope == NoteScope.street ||
              note.address.street.trim().isNotEmpty);
      if (!matchesLocality && note.scope != NoteScope.establishment) continue;
      final key = _groupKeyForAddress(note.address);
      if (includeNoteOnlyGroups || pinsByGroup.containsKey(key)) {
        allKeys.add(key);
        allNotesByGroup.putIfAbsent(key, () => []).add(note);
        if (note.scope != NoteScope.establishment) {
          localityNotesByGroup.putIfAbsent(key, () => []).add(note);
        }
      }
    }

    final fallback = _groupMode == AddressGroupMode.quadra
        ? 'Sem quadra'
        : 'Sem rua';
    final sortedKeys = allKeys.toList()
      ..sort((a, b) {
        if (a == fallback) return 1;
        if (b == fallback) return -1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });

    return sortedKeys.map((key) {
      final groupPins = pinsByGroup[key] ?? const [];
      final groupTracks = tracksByGroup[key] ?? const [];
      final groupLocalityNotes = localityNotesByGroup[key] ?? const [];
      final groupAllNotes = allNotesByGroup[key] ?? const [];
      final subSet = <String>{};
      for (final pin in groupPins) {
        final sec = _secondaryKeyForAddress(pin.address);
        if (sec.isNotEmpty) subSet.add(sec);
      }
      for (final point in groupTracks) {
        final sec = _secondaryKeyForAddress(point.address);
        if (sec.isNotEmpty) subSet.add(sec);
      }
      for (final note in groupAllNotes) {
        final sec = _secondaryKeyForAddress(note.address);
        if (sec.isNotEmpty) subSet.add(sec);
      }

      return _AddressReportGroup(
        groupName: key,
        pins: groupPins,
        trackPoints: groupTracks,
        localityNotes: groupLocalityNotes,
        allGroupNotes: groupAllNotes,
        distanceMeters:
            ReportExportService.calculateDistanceMeters(groupTracks),
        subLocations: subSet.toList()..sort(),
      );
    }).toList();
  }

  String get _currentFilterDescription {
    final parts = <String>[
      _groupMode.label,
      ?_selectedAddressKey,
      if (_typeFilter != null) 'Tipo: ${_typeFilter!.label}',
      if (_onlyWithQuestionnaire) 'Com questionário',
      if (_onlyWithNotes) 'Com notas',
      if (_searchQuery.trim().isNotEmpty) 'Busca: ${_searchQuery.trim()}',
    ];
    return parts.join(' | ');
  }

  Future<void> _openGroupMap(_AddressReportGroup group) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BlockMapViewerScreen(
          title: group.groupName,
          subtitle: _groupMode == AddressGroupMode.quadra
              ? 'Mapa da quadra • caminho percorrido e pins'
              : 'Mapa da rua • caminho percorrido e pins',
          pins: group.pins,
          trackPoints: group.trackPoints,
          notes: group.allGroupNotes,
          databaseService: widget.databaseService,
          tileProvider: widget.tileProvider,
          isMonitoringEnabled: widget.isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadData();
    }
  }

  Future<void> _openGeneralMap() async {
    final pins = _getFilteredPins();
    final tracks = _getFilteredTracks();
    final notes = _getFilteredNotes();

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BlockMapViewerScreen(
          title: _selectedAddressKey ?? 'Mapa Geral da Pesquisa',
          subtitle: 'Todos os caminhos percorridos e pins do recorte',
          pins: pins,
          trackPoints: tracks,
          notes: notes,
          databaseService: widget.databaseService,
          tileProvider: widget.tileProvider,
          isMonitoringEnabled: widget.isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadData();
    }
  }

  Future<void> _openQuestionnaireReport() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuestionnaireReportScreen(
          databaseService: widget.databaseService,
          isMonitoringEnabled: widget.isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadData();
    }
  }

  Future<void> _openNotesScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NotesScreen(
          databaseService: widget.databaseService,
          isMonitoringEnabled: widget.isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadData();
    }
  }

  bool _requireMonitoringEnabled(String action) {
    if (widget.isMonitoringEnabled) return true;
    _showSnackBar(
      'Monitoramento desligado. Ligue o interruptor na tela inicial para $action.',
    );
    return false;
  }

  Future<void> _addNoteForGroup(_AddressReportGroup group) async {
    if (!_requireMonitoringEnabled('adicionar notas')) return;
    final isQuadra = _groupMode == AddressGroupMode.quadra;
    final initialAddress = isQuadra
        ? AddressInfo(block: group.groupName == 'Sem quadra' ? '' : group.groupName)
        : AddressInfo(street: group.groupName == 'Sem rua' ? '' : group.groupName);

    final note = await showNoteEditorModal(
      context: context,
      initialScope: isQuadra ? NoteScope.block : NoteScope.street,
      initialAddress: initialAddress,
      availablePins: group.pins,
      knownBlocks: _availableAddressKeys(),
      knownStreets: group.subLocations,
    );
    if (note == null) return;
    await widget.databaseService.insertNote(note);
    await _loadData();
    _showSnackBar('Nota adicionada a ${group.groupName}.');
  }

  Future<void> _editLocalityNote(FieldNote note) async {
    if (!_requireMonitoringEnabled('editar notas')) return;
    final updated = await showNoteEditorModal(
      context: context,
      existingNote: note,
      availablePins: _allPins,
    );
    if (updated == null) return;
    await widget.databaseService.updateNote(updated);
    await _loadData();
  }

  Future<void> _deleteNote(FieldNote note) async {
    if (!_requireMonitoringEnabled('excluir notas')) return;
    if (note.id == null) return;
    await widget.databaseService.deleteNote(note.id!);
    await _loadData();
  }

  Future<void> _managePinNotes(EstablishmentPin pin) async {
    final changed = await showPinNotesSheet(
      context: context,
      databaseService: widget.databaseService,
      pin: pin,
      isMonitoringEnabled: widget.isMonitoringEnabled,
    );
    if (changed) {
      await _loadData();
    }
  }

  Future<void> _deletePin(EstablishmentPin pin) async {
    if (!_requireMonitoringEnabled('remover registros')) return;
    final id = pin.id;
    if (id == null) return;
    await widget.databaseService.deletePin(id);
    await _loadData();
  }

  Future<void> _copyFullJson() async {
    final jsonStr = ReportExportService.buildFullJsonString(
      pins: _getFilteredPins(),
      trackPoints: _getFilteredTracks(),
      notes: _getFilteredNotes(),
      filterDescription: _currentFilterDescription,
    );
    await Clipboard.setData(ClipboardData(text: jsonStr));
    _showSnackBar(
      'Relatório JSON completo (notas, pins, questionários, quadras, ruas e caminhos) copiado!',
    );
  }

  Future<void> _runExport(String action) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    final pins = _getFilteredPins();
    final tracks = _getFilteredTracks();
    final notes = _getFilteredNotes();
    final qPins = pins
        .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
        .toList();

    try {
      ExportSaveResult? result;
      String label = 'Arquivo';

      switch (action) {
        case 'zip_all':
          label = 'Pacote completo (.ZIP)';
          final summaryPng = await ReportExportService.captureWidgetToPng(
            _summaryCaptureKey,
            pixelRatio: 2.5,
          );
          final zipBytes = await ReportExportService.buildResearchZipBytes(
            pins: pins,
            trackPoints: tracks,
            notes: notes,
            filterDescription: _currentFilterDescription,
            images: {
              'resumo_geral': ?summaryPng,
            },
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: zipBytes,
            baseFileName: 'pacote_pesquisa_radar_alimentar',
            extension: 'zip',
            mimeType: 'application/zip',
            shareSubject: 'Pacote Completo de Pesquisa - Radar Alimentar',
            shareText:
                'Pacote completo: PDFs, planilhas CSV, JSON, GeoJSON e imagens.',
          );
        case 'pdf_full':
          label = 'Relatório Final (.PDF)';
          final summaryPng = await ReportExportService.captureWidgetToPng(
            _summaryCaptureKey,
            pixelRatio: 2.5,
          );
          final pdfBytes = await ReportExportService.buildFullReportPdf(
            pins: pins,
            trackPoints: tracks,
            notes: notes,
            filterDescription: _currentFilterDescription,
            embeddedImages: {
              'Resumo Visual da Pesquisa': ?summaryPng,
            },
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: pdfBytes,
            baseFileName: 'relatorio_final_pesquisa',
            extension: 'pdf',
            mimeType: 'application/pdf',
            shareSubject: 'Relatório Final Completo - Radar Alimentar',
          );
        case 'pdf_questionnaires':
          label = 'Relatório de Questionários (.PDF)';
          final pdfBytes =
              await ReportExportService.buildQuestionnaireReportPdf(
            questionnairePins: qPins,
            allNotes: notes,
            filterDescription: _currentFilterDescription,
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: pdfBytes,
            baseFileName: 'relatorio_questionarios',
            extension: 'pdf',
            mimeType: 'application/pdf',
            shareSubject: 'Relatório Especial de Questionários',
          );
        case 'csv_pins':
          label = 'Planilha de Estabelecimentos (.CSV)';
          final csv = ReportExportService.buildPinsCsv(
            pins: pins,
            allNotes: notes,
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(csv)),
            baseFileName: 'estabelecimentos_pins',
            extension: 'csv',
            mimeType: 'text/csv',
          );
        case 'csv_questionnaires':
          label = 'Planilha de Questionários (.CSV)';
          final csv = ReportExportService.buildQuestionnaireSpreadsheetCsv(
            questionnairePins: qPins,
            allNotes: notes,
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(csv)),
            baseFileName: 'planilha_questionarios',
            extension: 'csv',
            mimeType: 'text/csv',
          );
        case 'csv_notes':
          label = 'Planilha de Notas (.CSV)';
          final csv = ReportExportService.buildNotesCsv(notes);
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(csv)),
            baseFileName: 'notas_campo',
            extension: 'csv',
            mimeType: 'text/csv',
          );
        case 'csv_tracks':
          label = 'Planilha de Caminhos (.CSV)';
          final csv = ReportExportService.buildTrackPointsCsv(tracks);
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(csv)),
            baseFileName: 'caminhos_percorridos',
            extension: 'csv',
            mimeType: 'text/csv',
          );
        case 'geojson':
          label = 'Mapa e Trajetos (.GeoJSON)';
          final geo = ReportExportService.buildGeoJsonString(
            pins: pins,
            trackPoints: tracks,
            notes: notes,
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(geo)),
            baseFileName: 'mapa_pesquisa',
            extension: 'geojson',
            mimeType: 'application/geo+json',
          );
        case 'png_summary':
          label = 'Imagem do Resumo (.PNG)';
          final png = await ReportExportService.captureWidgetToPng(
            _summaryCaptureKey,
            pixelRatio: 3.0,
          );
          if (png == null) {
            _showSnackBar('Não foi possível capturar a imagem do resumo.');
            return;
          }
          result = await ReportExportService.saveAndShareBytes(
            bytes: png,
            baseFileName: 'resumo_relatorio',
            extension: 'png',
            mimeType: 'image/png',
          );
        case 'json_file':
          label = 'Dados Completos (.JSON)';
          final jsonStr = ReportExportService.buildFullJsonString(
            pins: pins,
            trackPoints: tracks,
            notes: notes,
            filterDescription: _currentFilterDescription,
          );
          result = await ReportExportService.saveAndShareBytes(
            bytes: Uint8List.fromList(utf8.encode(jsonStr)),
            baseFileName: 'relatorio_completo',
            extension: 'json',
            mimeType: 'application/json',
          );
        case 'copy_json':
          await _copyFullJson();
          return;
      }

      if (result != null) {
        _showSnackBar(
          result.shared
              ? '$label exportado com sucesso!'
              : '$label salvo em: ${result.primaryPath}',
        );
      }
    } catch (e) {
      _showSnackBar('Erro ao exportar: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  void _showExportOptionsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);

        Widget option({
          required IconData icon,
          required Color color,
          required String title,
          required String subtitle,
          required String action,
        }) {
          return ListTile(
            leading: CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.12),
              child: Icon(icon, color: color, size: 20),
            ),
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
            onTap: () {
              Navigator.of(sheetContext).pop();
              _runExport(action);
            },
          );
        }

        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
            ),
            child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Exportar Dados da Pesquisa',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Inclui notas, estabelecimentos, pins, questionários, quadras, ruas e caminhos percorridos',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
                option(
                  icon: Icons.folder_zip_outlined,
                  color: const Color(0xFF1B5E20),
                  title: 'Pacote Completo de Pesquisa (.ZIP)',
                  subtitle:
                      'Tudo em 1 arquivo: PDFs, planilhas CSV, JSON, GeoJSON e imagens',
                  action: 'zip_all',
                ),
                option(
                  icon: Icons.picture_as_pdf_outlined,
                  color: const Color(0xFFC62828),
                  title: 'Relatório Final Completo (.PDF)',
                  subtitle:
                      'Quadras, ruas, pins, questionários, notas e caminhos percorridos',
                  action: 'pdf_full',
                ),
                option(
                  icon: Icons.assessment_outlined,
                  color: const Color(0xFF00695C),
                  title: 'Relatório Especial de Questionários (.PDF)',
                  subtitle:
                      'Estatísticas por pergunta, tabelas de frequência e notas',
                  action: 'pdf_questionnaires',
                ),
                const Divider(),
                option(
                  icon: Icons.table_chart_outlined,
                  color: const Color(0xFF2E7D32),
                  title: 'Planilha de Questionários (.CSV / Excel)',
                  subtitle:
                      'Respostas em colunas + notas de estabelecimento, rua e quadra',
                  action: 'csv_questionnaires',
                ),
                option(
                  icon: Icons.storefront_outlined,
                  color: const Color(0xFF1565C0),
                  title: 'Planilha de Estabelecimentos e Pins (.CSV)',
                  subtitle: 'Todos os locais, endereços, coordenadas e notas',
                  action: 'csv_pins',
                ),
                option(
                  icon: Icons.sticky_note_2_outlined,
                  color: const Color(0xFFE65100),
                  title: 'Planilha do Bloco de Notas (.CSV)',
                  subtitle: 'Todas as notas por estabelecimento, rua e quadra',
                  action: 'csv_notes',
                ),
                option(
                  icon: Icons.route,
                  color: const Color(0xFF455A64),
                  title: 'Planilha de Caminhos Percorridos (.CSV)',
                  subtitle: 'Coordenadas GPS, localidades e distâncias',
                  action: 'csv_tracks',
                ),
                const Divider(),
                option(
                  icon: Icons.image_outlined,
                  color: const Color(0xFF6A1B9A),
                  title: 'Exportar Imagem do Resumo (.PNG)',
                  subtitle:
                      'Dica: abra o Mapa da Quadra ou Questionários para exportar mapas e gráficos em PNG',
                  action: 'png_summary',
                ),
                option(
                  icon: Icons.map_outlined,
                  color: const Color(0xFF00838F),
                  title: 'Exportar Mapa e Trajetos (.GeoJSON)',
                  subtitle: 'Compatível com QGIS, ArcGIS e Google Earth',
                  action: 'geojson',
                ),
                option(
                  icon: Icons.data_object,
                  color: const Color(0xFF37474F),
                  title: 'Exportar JSON Completo (.JSON)',
                  subtitle: 'Arquivo JSON estruturado com toda a base filtrada',
                  action: 'json_file',
                ),
                option(
                  icon: Icons.copy_all_outlined,
                  color: Colors.grey.shade700,
                  title: 'Copiar JSON Completo',
                  subtitle: 'Copia todos os dados para a área de transferência',
                  action: 'copy_json',
                ),
              ],
            ),
          ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final availableKeys = _availableAddressKeys();
    final effectiveSelectedKey =
        _selectedAddressKey != null && availableKeys.contains(_selectedAddressKey)
            ? _selectedAddressKey
            : null;
    final groups = _buildFilteredGroups();

    final totalPins = groups.fold<int>(0, (sum, g) => sum + g.pins.length);
    final totalQuestionnaires = groups.fold<int>(
      0,
      (sum, g) => sum + g.questionnaireCount,
    );
    final totalNotes = _getFilteredNotes().length;
    final totalDistance = groups.fold<double>(
      0,
      (sum, g) => sum + g.distanceMeters,
    );
    final totalTrackPoints = groups.fold<int>(
      0,
      (sum, g) => sum + g.trackPoints.length,
    );
    final saudavelCount = groups.fold<int>(
      0,
      (sum, g) => sum + g.countByType(EstablishmentType.saudavel),
    );
    final mistoCount = groups.fold<int>(
      0,
      (sum, g) => sum + g.countByType(EstablishmentType.misto),
    );
    final naoSaudavelCount = groups.fold<int>(
      0,
      (sum, g) => sum + g.countByType(EstablishmentType.naoSaudavel),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Relatórios',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('reports_open_notes_button'),
            tooltip: 'Bloco de Notas',
            icon: const Icon(Icons.note_alt_outlined),
            onPressed: _openNotesScreen,
          ),
          IconButton(
            key: const Key('open_export_sheet_button'),
            tooltip: 'Exportar relatório completo (ZIP, PDF, CSV, PNG, JSON)',
            icon: _isExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
            onPressed: _isExporting ? null : _showExportOptionsSheet,
          ),
          IconButton(
            tooltip: 'Atualizar',
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  // 0. Acessos rápidos de pesquisa: Relatório Especial de Questionários, Mapa Geral e Exportar Tudo
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('open_questionnaire_report_button'),
                          onPressed: _openQuestionnaireReport,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF00695C),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 11,
                            ),
                          ),
                          icon: const Icon(Icons.bar_chart_rounded, size: 18),
                          label: const Text(
                            'Questionários',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('open_general_map_button'),
                          onPressed: (totalPins == 0 && totalTrackPoints == 0)
                              ? null
                              : _openGeneralMap,
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 11,
                            ),
                          ),
                          icon: const Icon(Icons.map_outlined, size: 18),
                          label: const Text(
                            'Mapa Geral',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // 1. Seletor: Por Quadra vs Por Rua
                  SegmentedButton<AddressGroupMode>(
                    segments: const [
                      ButtonSegment<AddressGroupMode>(
                        value: AddressGroupMode.quadra,
                        icon: Icon(Icons.grid_view_outlined, size: 18),
                        label: Text('Por Quadra', key: Key('group_by_quadra')),
                      ),
                      ButtonSegment<AddressGroupMode>(
                        value: AddressGroupMode.rua,
                        icon: Icon(Icons.signpost_outlined, size: 18),
                        label: Text('Por Rua', key: Key('group_by_rua')),
                      ),
                    ],
                    selected: {_groupMode},
                    onSelectionChanged: (selection) {
                      setState(() {
                        _groupMode = selection.first;
                        _selectedAddressKey = null;
                      });
                    },
                  ),
                  const SizedBox(height: 12),

                  // 2. Busca por localidade, estabelecimento ou nota
                  TextField(
                    key: const Key('reports_search_field'),
                    controller: _searchController,
                    onChanged: (value) {
                      setState(() => _searchQuery = value);
                    },
                    decoration: InputDecoration(
                      hintText:
                          'Filtrar localidade, ambiente ou nota (ex: quadra 403 norte)',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 3. Select direto de Quadra ou Rua
                  if (availableKeys.isNotEmpty) ...[
                    DropdownButtonFormField<String?>(
                      key: Key('reports_address_dropdown_${_groupMode.name}'),
                      initialValue: effectiveSelectedKey,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText:
                            'Selecionar ${_groupMode.singular.toLowerCase()}',
                        prefixIcon: Icon(
                          _groupMode == AddressGroupMode.quadra
                              ? Icons.location_city_outlined
                              : Icons.alt_route,
                          size: 20,
                        ),
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(_groupMode.allLabel),
                        ),
                        ...availableKeys.map(
                          (key) => DropdownMenuItem<String?>(
                            value: key,
                            child: Text(key, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                      onChanged: (value) {
                        setState(() => _selectedAddressKey = value);
                      },
                    ),
                    const SizedBox(height: 10),
                  ],

                  // 4. Filtros rápidos (Tipo + Questionário + Com notas)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: const Text('Todos'),
                          selected: _typeFilter == null,
                          onSelected: (_) => setState(() => _typeFilter = null),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 6),
                        for (final type in EstablishmentType.values) ...[
                          ChoiceChip(
                            avatar: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: type.pinColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            label: Text(type.label),
                            selected: _typeFilter == type,
                            onSelected: (selected) {
                              setState(() {
                                _typeFilter = selected ? type : null;
                              });
                            },
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 6),
                        ],
                        FilterChip(
                          avatar: const Icon(
                            Icons.assignment_outlined,
                            size: 16,
                          ),
                          label: const Text('Questionário'),
                          selected: _onlyWithQuestionnaire,
                          onSelected: (selected) {
                            setState(() => _onlyWithQuestionnaire = selected);
                          },
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 6),
                        FilterChip(
                          avatar: const Icon(
                            Icons.sticky_note_2_outlined,
                            size: 16,
                          ),
                          label: const Text('Com notas'),
                          selected: _onlyWithNotes,
                          onSelected: (selected) {
                            setState(() => _onlyWithNotes = selected);
                          },
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 5. Card de resumo geral (exportável como PNG)
                  RepaintBoundary(
                    key: _summaryCaptureKey,
                    child: _buildSummaryCard(
                      theme: theme,
                      totalPins: totalPins,
                      totalQuestionnaires: totalQuestionnaires,
                      totalNotes: totalNotes,
                      totalDistance: totalDistance,
                      totalTrackPoints: totalTrackPoints,
                      saudavelCount: saudavelCount,
                      mistoCount: mistoCount,
                      naoSaudavelCount: naoSaudavelCount,
                    ),
                  ),
                  const SizedBox(height: 16),

                  // 6. Grupos separados por Quadra ou por Rua
                  if (groups.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: theme.dividerColor.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.inbox_outlined,
                            size: 36,
                            color: Colors.grey.shade500,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Nenhum dado encontrado para este filtro.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.grey.shade700,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    )
                  else
                    for (var i = 0; i < groups.length; i++) ...[
                      _buildGroupCard(
                        theme: theme,
                        group: groups[i],
                        initiallyExpanded:
                            groups.length == 1 || effectiveSelectedKey != null,
                      ),
                      if (i < groups.length - 1) const SizedBox(height: 10),
                    ],
                ],
              ),
            ),
      ),
    );
  }

  Widget _buildSummaryCard({
    required ThemeData theme,
    required int totalPins,
    required int totalQuestionnaires,
    required int totalNotes,
    required double totalDistance,
    required int totalTrackPoints,
    required int saudavelCount,
    required int mistoCount,
    required int naoSaudavelCount,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _SummaryMetric(
                  label: 'Ambientes',
                  value: '$totalPins',
                  icon: Icons.storefront_outlined,
                  color: theme.colorScheme.primary,
                ),
              ),
              Expanded(
                child: _SummaryMetric(
                  label: 'Quest.',
                  value: '$totalQuestionnaires',
                  icon: Icons.assignment_turned_in_outlined,
                  color: const Color(0xFF00695C),
                ),
              ),
              Expanded(
                child: _SummaryMetric(
                  label: 'Notas',
                  value: '$totalNotes',
                  icon: Icons.sticky_note_2_outlined,
                  color: const Color(0xFFE65100),
                ),
              ),
              Expanded(
                child: _SummaryMetric(
                  label: 'Percorrido',
                  value: ReportExportService.formatDistance(totalDistance),
                  subtitle: '$totalTrackPoints pts',
                  icon: Icons.route,
                  color: const Color(0xFF1565C0),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceAround,
              spacing: 12,
              runSpacing: 6,
              children: [
                _TypeCountBadge(
                  type: EstablishmentType.saudavel,
                  count: saudavelCount,
                ),
                _TypeCountBadge(
                  type: EstablishmentType.misto,
                  count: mistoCount,
                ),
                _TypeCountBadge(
                  type: EstablishmentType.naoSaudavel,
                  count: naoSaudavelCount,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupCard({
    required ThemeData theme,
    required _AddressReportGroup group,
    required bool initiallyExpanded,
  }) {
    final isQuadra = _groupMode == AddressGroupMode.quadra;
    final hasMapGeometry = group.pins.isNotEmpty || group.trackPoints.isNotEmpty;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: theme.dividerColor.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey(
          '${_groupMode.name}_${group.groupName}_$initiallyExpanded',
        ),
        initiallyExpanded: initiallyExpanded,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: CircleAvatar(
          radius: 18,
          backgroundColor: theme.colorScheme.primaryContainer,
          child: Icon(
            isQuadra ? Icons.grid_view_rounded : Icons.signpost_rounded,
            size: 18,
            color: theme.colorScheme.onPrimaryContainer,
          ),
        ),
        title: Text(
          group.groupName,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                '${group.pins.length} ${group.pins.length == 1 ? 'ambiente' : 'ambientes'}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
              if (group.questionnaireCount > 0)
                Text(
                  '• ${group.questionnaireCount} ${group.questionnaireCount == 1 ? 'questionário' : 'questionários'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF00695C),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (group.allGroupNotes.isNotEmpty)
                Text(
                  '• ${group.allGroupNotes.length} ${group.allGroupNotes.length == 1 ? 'nota' : 'notas'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFFE65100),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (group.trackPoints.isNotEmpty)
                Text(
                  '• ${ReportExportService.formatDistance(group.distanceMeters)}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF1565C0),
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
        children: [
          // Botão para abrir a quadra/rua no mapa mostrando caminho percorrido + pins + botão de nota
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: FilledButton.tonalIcon(
                    key: Key('open_group_map_${group.groupName}'),
                    onPressed:
                        hasMapGeometry ? () => _openGroupMap(group) : null,
                    icon: const Icon(Icons.map_outlined, size: 17),
                    label: Text(
                      isQuadra ? 'Abrir mapa da quadra' : 'Abrir mapa da rua',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: OutlinedButton.icon(
                    onPressed: () => _addNoteForGroup(group),
                    icon: const Icon(Icons.note_add_outlined, size: 16),
                    label: const Text(
                      'Nota',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Resumo do espaço percorrido nesta Quadra/Rua
          if (group.trackPoints.isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD).withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.route,
                        size: 16,
                        color: Color(0xFF1565C0),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Espaço percorrido: ${ReportExportService.formatDistance(group.distanceMeters)} (${group.trackPoints.length} pontos)',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF0D47A1),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (group.subLocations.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${isQuadra ? 'Ruas / Alamedas' : 'Quadras'}: ${group.subLocations.join(', ')}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],

          // Notas vinculadas à Quadra / Rua
          if (group.localityNotes.isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF8E1).withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFFE082)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.sticky_note_2,
                        size: 15,
                        color: Color(0xFFE65100),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Notas de ${isQuadra ? 'Quadra / Ruas' : 'Rua'} (${group.localityNotes.length})',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFE65100),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final note in group.localityNotes) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${note.scope.label} (${note.targetLabel})${note.title.isNotEmpty ? ' • ${note.title}' : ''}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: note.scope.color,
                                  ),
                                ),
                                Text(
                                  note.content,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Editar nota',
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _editLocalityNote(note),
                          ),
                          IconButton(
                            tooltip: 'Excluir nota',
                            icon: const Icon(Icons.delete_outline, size: 16),
                            color: Colors.red.shade700,
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _deleteNote(note),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],

          // Ambientes registrados neste grupo
          if (group.pins.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'Nenhum ambiente registrado nesta localidade (apenas trajeto ou notas).',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Colors.grey.shade600,
                ),
              ),
            )
          else
            for (var i = 0; i < group.pins.length; i++) ...[
              _buildPinReportTile(theme, group.pins[i]),
              if (i < group.pins.length - 1) const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }

  Widget _buildPinReportTile(ThemeData theme, EstablishmentPin pin) {
    final hasAnswers = pin.questionnaireAnswers.isNotEmpty;
    final pinNotes = pin.notes.isNotEmpty
        ? pin.notes
        : ReportExportService.relatedNotesForPin(
            pin,
            _allNotes,
            scope: NoteScope.establishment,
          );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: pin.type.pinColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pin.environmentName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: pin.type.pinColor,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            pin.type.label,
                            style: TextStyle(
                              color: pin.type.foregroundColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (hasAnswers)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE0F2F1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Text(
                              'Questionário',
                              style: TextStyle(
                                color: Color(0xFF00695C),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        if (pinNotes.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF8E1),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: const Color(0xFFFFCA28),
                              ),
                            ),
                            child: Text(
                              'Notas (${pinNotes.length})',
                              style: const TextStyle(
                                color: Color(0xFFE65100),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: pinNotes.isEmpty
                    ? 'Adicionar nota'
                    : 'Notas do estabelecimento (${pinNotes.length})',
                icon: Icon(
                  pinNotes.isNotEmpty
                      ? Icons.sticky_note_2
                      : Icons.sticky_note_2_outlined,
                  size: 18,
                ),
                color: pinNotes.isNotEmpty
                    ? const Color(0xFFF57F17)
                    : Colors.grey.shade600,
                visualDensity: VisualDensity.compact,
                onPressed: () => _managePinNotes(pin),
              ),
              IconButton(
                tooltip: 'Remover registro',
                icon: const Icon(Icons.delete_outline, size: 18),
                color: Colors.grey.shade600,
                visualDensity: VisualDensity.compact,
                onPressed: () => _deletePin(pin),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (pin.address.displayAddress.isNotEmpty) ...[
            Text(
              'Endereço: ${pin.address.displayAddress}',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 2),
          ],
          Text(
            'Coordenadas: ${pin.latitude.toStringAsFixed(6)}, ${pin.longitude.toStringAsFixed(6)} • ${ReportExportService.formatDateTime(pin.createdAt)}',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
          ),

          if (pinNotes.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 8),
            const Text(
              'Notas do estabelecimento',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Color(0xFFE65100),
              ),
            ),
            const SizedBox(height: 6),
            for (final note in pinNotes) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFDF5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFFE082)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (note.title.isNotEmpty)
                      Text(
                        note.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    Text(
                      note.content,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ],

          if (hasAnswers) ...[
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Text(
              'Respostas do questionário',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 6),
            for (final answer in pin.questionnaireAnswers) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${answer.questionOrder}. ${answer.questionText}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      answer.answerText.isNotEmpty
                          ? answer.answerText
                          : 'Não respondida',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: answer.answerText.isNotEmpty
                            ? theme.colorScheme.onSurface
                            : Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _SummaryMetric extends StatelessWidget {
  const _SummaryMetric({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
    this.subtitle,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, size: 19, color: color),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: color,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: Colors.grey.shade700,
          ),
        ),
        if (subtitle != null)
          Text(
            subtitle!,
            style: TextStyle(
              fontSize: 10,
              color: Colors.grey.shade500,
            ),
          ),
      ],
    );
  }
}

class _TypeCountBadge extends StatelessWidget {
  const _TypeCountBadge({
    required this.type,
    required this.count,
  });

  final EstablishmentType type;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: type.pinColor,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          '${type.label}: $count',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
