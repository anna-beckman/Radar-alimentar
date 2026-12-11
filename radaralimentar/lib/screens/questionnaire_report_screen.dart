import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../services/database_service.dart';
import '../services/report_export_service.dart';
import '../widgets/pin_notes_sheet.dart';
import '../widgets/research_charts.dart';

class QuestionnaireReportScreen extends StatefulWidget {
  const QuestionnaireReportScreen({
    super.key,
    required this.databaseService,
    this.isMonitoringEnabled = true,
  });

  final DatabaseService databaseService;
  final bool isMonitoringEnabled;

  @override
  State<QuestionnaireReportScreen> createState() =>
      _QuestionnaireReportScreenState();
}

class _QuestionnaireReportScreenState extends State<QuestionnaireReportScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();

  final GlobalKey _typeChartKey = GlobalKey();
  final GlobalKey _envChartKey = GlobalKey();
  final GlobalKey _blockChartKey = GlobalKey();
  final Map<String, GlobalKey> _questionChartKeys = {};

  bool _isLoading = true;
  bool _isExporting = false;

  List<EstablishmentPin> _allPins = [];
  List<FieldNote> _allNotes = [];

  String? _selectedEnvironment;
  String? _selectedBlock;
  EstablishmentType? _typeFilter;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        widget.databaseService.getPins(),
        widget.databaseService.getNotes(),
      ]);
      if (!mounted) return;
      setState(() {
        _allPins = results[0] as List<EstablishmentPin>;
        _allNotes = results[1] as List<FieldNote>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showMessage('Erro ao carregar relatório de questionários: $e');
    }
  }

  List<EstablishmentPin> get _allQuestionnairePins => _allPins
      .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
      .toList();

  List<String> get _availableEnvironments {
    final set = <String>{
      for (final p in _allQuestionnairePins) p.environmentName,
    };
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<String> get _availableBlocks {
    final set = <String>{
      for (final p in _allQuestionnairePins) p.address.effectiveBlock,
    };
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<EstablishmentPin> get _filteredQuestionnairePins {
    final query = _searchQuery.trim();
    final normQuery = AddressInfo.normalizeForSearch(query);

    return _allQuestionnairePins.where((pin) {
      if (_typeFilter != null && pin.type != _typeFilter) return false;
      if (_selectedEnvironment != null &&
          pin.environmentName != _selectedEnvironment) {
        return false;
      }
      if (_selectedBlock != null &&
          pin.address.effectiveBlock != _selectedBlock) {
        return false;
      }
      if (normQuery.isNotEmpty) {
        final envMatch = AddressInfo.normalizeForSearch(pin.environmentName)
            .contains(normQuery);
        final addrMatch = pin.address.matchesQuery(query);
        final ansMatch = pin.questionnaireAnswers.any(
          (a) =>
              AddressInfo.normalizeForSearch(a.questionText)
                  .contains(normQuery) ||
              AddressInfo.normalizeForSearch(a.answerText).contains(normQuery),
        );
        final notesMatch = _relatedNotesCount(pin) > 0 &&
            [
              ...ReportExportService.relatedNotesForPin(
                pin,
                _allNotes,
                scope: NoteScope.establishment,
              ),
              ...ReportExportService.relatedNotesForPin(
                pin,
                _allNotes,
                scope: NoteScope.street,
              ),
              ...ReportExportService.relatedNotesForPin(
                pin,
                _allNotes,
                scope: NoteScope.block,
              ),
            ].any((n) => n.matchesQuery(query));
        if (!envMatch && !addrMatch && !ansMatch && !notesMatch) return false;
      }
      return true;
    }).toList();
  }

  int _relatedNotesCount(EstablishmentPin pin) {
    return ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.establishment,
        ).length +
        ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.street,
        ).length +
        ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.block,
        ).length;
  }

  String get _filterDescription {
    final parts = <String>[
      if (_selectedEnvironment != null) 'Ambiente: $_selectedEnvironment',
      if (_selectedBlock != null) 'Quadra: $_selectedBlock',
      if (_typeFilter != null) 'Tipo: ${_typeFilter!.label}',
      if (_searchQuery.trim().isNotEmpty) 'Busca: ${_searchQuery.trim()}',
    ];
    return parts.join(' | ');
  }

  GlobalKey _keyForQuestion(String questionKey) {
    return _questionChartKeys.putIfAbsent(questionKey, () => GlobalKey());
  }

  void _showMessage(String message) {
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

  Future<void> _exportSingleChartPng(GlobalKey key, String chartName) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final png = await ReportExportService.captureWidgetToPng(
        key,
        pixelRatio: 3.0,
      );
      if (png == null) {
        _showMessage('Role até o gráfico antes de exportar sua imagem.');
        return;
      }
      final result = await ReportExportService.saveAndShareBytes(
        bytes: png,
        baseFileName: 'grafico_$chartName',
        extension: 'png',
        mimeType: 'image/png',
        shareSubject: 'Gráfico - $chartName',
        shareText: 'Gráfico da pesquisa - Radar Alimentar',
      );
      _showMessage(
        result.shared
            ? 'Imagem PNG do gráfico exportada!'
            : 'Gráfico salvo em: ${result.primaryPath}',
      );
    } catch (e) {
      _showMessage('Erro ao exportar gráfico: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<Map<String, Uint8List>> _captureVisibleCharts(
    List<QuestionFrequencyStat> stats,
  ) async {
    final images = <String, Uint8List>{};

    Future<void> tryCapture(String name, GlobalKey key) async {
      final bytes = await ReportExportService.captureWidgetToPng(
        key,
        pixelRatio: 2.5,
      );
      if (bytes != null) {
        images[name] = bytes;
      }
    }

    await tryCapture('distribuicao_classificacao', _typeChartKey);
    await tryCapture('questionarios_por_ambiente', _envChartKey);
    await tryCapture('questionarios_por_quadra', _blockChartKey);

    var idx = 1;
    for (final stat in stats) {
      if (stat.questionType == QuestionType.texto) continue;
      final key = _questionChartKeys[stat.questionKey];
      if (key != null) {
        await tryCapture('pergunta_$idx', key);
      }
      idx++;
    }
    return images;
  }

  Future<void> _exportAllChartsPng(List<QuestionFrequencyStat> stats) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final images = await _captureVisibleCharts(stats);
      if (images.isEmpty) {
        _showMessage(
          'Abra a aba "Gráficos" para capturar e exportar as imagens.',
        );
        return;
      }
      final result = await ReportExportService.saveAndShareMultipleFiles(
        filesByName: images,
        extension: 'png',
        mimeType: 'image/png',
        shareSubject: 'Gráficos dos Questionários - Radar Alimentar',
        shareText: '${images.length} gráficos PNG gerados pela pesquisa.',
      );
      _showMessage(
        result.shared
            ? '${images.length} gráficos PNG exportados!'
            : '${images.length} imagens salvas em: ${result.primaryPath}',
      );
    } catch (e) {
      _showMessage('Erro ao exportar gráficos: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportSpreadsheetCsv(List<EstablishmentPin> qPins) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final csv = ReportExportService.buildQuestionnaireSpreadsheetCsv(
        questionnairePins: qPins,
        allNotes: _allNotes,
      );
      final result = await ReportExportService.saveAndShareBytes(
        bytes: Uint8List.fromList(utf8.encode(csv)),
        baseFileName: 'planilha_questionarios',
        extension: 'csv',
        mimeType: 'text/csv',
        shareSubject: 'Planilha de Questionários - Radar Alimentar',
        shareText: 'Planilha CSV com respostas dos questionários e notas.',
      );
      _showMessage(
        result.shared
            ? 'Planilha CSV exportada com sucesso!'
            : 'Planilha CSV salva em: ${result.primaryPath}',
      );
    } catch (e) {
      _showMessage('Erro ao exportar CSV: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _copySpreadsheetTsv(List<EstablishmentPin> qPins) async {
    final tsv = ReportExportService.buildQuestionnaireSpreadsheetTsv(
      questionnairePins: qPins,
      allNotes: _allNotes,
    );
    await Clipboard.setData(ClipboardData(text: tsv));
    _showMessage(
      'Planilha copiada! Cole diretamente no Excel ou Google Sheets.',
    );
  }

  Future<void> _exportQuestionnairePdf(
    List<EstablishmentPin> qPins,
    List<QuestionFrequencyStat> stats,
  ) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final chartImages = await _captureVisibleCharts(stats);
      final pdfBytes = await ReportExportService.buildQuestionnaireReportPdf(
        questionnairePins: qPins,
        allNotes: _allNotes,
        filterDescription: _filterDescription,
        chartImages: chartImages,
      );
      final result = await ReportExportService.saveAndShareBytes(
        bytes: pdfBytes,
        baseFileName: 'relatorio_questionarios',
        extension: 'pdf',
        mimeType: 'application/pdf',
        shareSubject: 'Relatório Especial de Questionários - Radar Alimentar',
        shareText:
            'Relatório PDF completo dos questionários, estatísticas e notas.',
      );
      _showMessage(
        result.shared
            ? 'Relatório PDF dos questionários exportado!'
            : 'PDF salvo em: ${result.primaryPath}',
      );
    } catch (e) {
      _showMessage('Erro ao gerar PDF: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportQuestionnaireJson(List<EstablishmentPin> qPins) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final payload = {
        'relatorio': 'Relatório Especial de Questionários',
        'gerado_em': DateTime.now().toIso8601String(),
        if (_filterDescription.isNotEmpty) 'filtro': _filterDescription,
        'total_questionarios': qPins.length,
        'estatisticas_perguntas': ReportExportService.computeQuestionStats(
          qPins,
        ).map((s) {
          return {
            'pergunta': s.questionText,
            'tipo': s.questionType.label,
            'total_respostas': s.totalResponses,
            if (s.questionType != QuestionType.texto)
              'frequencias': s.counts,
            if (s.questionType == QuestionType.texto)
              'respostas_abertas': s.openResponses
                  .map(
                    (o) => {
                      'ambiente': o.environmentName,
                      'localidade': o.locality,
                      'resposta': o.answer,
                      'data': o.createdAt.toIso8601String(),
                    },
                  )
                  .toList(),
          };
        }).toList(),
        'registros': qPins.map((pin) {
          return {
            ...pin.toExportJson(),
            'notas_estabelecimento': ReportExportService.relatedNotesForPin(
              pin,
              _allNotes,
              scope: NoteScope.establishment,
            ).map((n) => n.toExportJson()).toList(),
            'notas_rua': ReportExportService.relatedNotesForPin(
              pin,
              _allNotes,
              scope: NoteScope.street,
            ).map((n) => n.toExportJson()).toList(),
            'notas_quadra': ReportExportService.relatedNotesForPin(
              pin,
              _allNotes,
              scope: NoteScope.block,
            ).map((n) => n.toExportJson()).toList(),
          };
        }).toList(),
      };
      final jsonStr = const JsonEncoder.withIndent('  ').convert(payload);
      final result = await ReportExportService.saveAndShareBytes(
        bytes: Uint8List.fromList(utf8.encode(jsonStr)),
        baseFileName: 'questionarios_pesquisa',
        extension: 'json',
        mimeType: 'application/json',
        shareSubject: 'JSON dos Questionários - Radar Alimentar',
      );
      _showMessage(
        result.shared
            ? 'JSON dos questionários exportado!'
            : 'JSON salvo em: ${result.primaryPath}',
      );
    } catch (e) {
      _showMessage('Erro ao exportar JSON: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qPins = _filteredQuestionnairePins;
    final stats = ReportExportService.computeQuestionStats(qPins);
    final availableEnvs = _availableEnvironments;
    final availableBlocks = _availableBlocks;

    final effectiveEnv = _selectedEnvironment != null &&
            availableEnvs.contains(_selectedEnvironment)
        ? _selectedEnvironment
        : null;
    final effectiveBlock =
        _selectedBlock != null && availableBlocks.contains(_selectedBlock)
            ? _selectedBlock
            : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Relatório de Questionários',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: 'Atualizar',
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
          PopupMenuButton<String>(
            key: const Key('q_report_export_menu'),
            tooltip: 'Exportar relatório de questionários',
            icon: _isExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
            onSelected: (action) {
              if (qPins.isEmpty) {
                _showMessage('Nenhum questionário disponível para exportar.');
                return;
              }
              switch (action) {
                case 'csv':
                  _exportSpreadsheetCsv(qPins);
                case 'tsv':
                  _copySpreadsheetTsv(qPins);
                case 'pdf':
                  _exportQuestionnairePdf(qPins, stats);
                case 'png_all':
                  _exportAllChartsPng(stats);
                case 'json':
                  _exportQuestionnaireJson(qPins);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'csv',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.table_chart_outlined),
                  title: Text('Exportar Planilha (CSV / Excel)'),
                ),
              ),
              PopupMenuItem(
                value: 'tsv',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.copy_all_outlined),
                  title: Text('Copiar Tabela (colar no Excel/Sheets)'),
                ),
              ),
              PopupMenuItem(
                value: 'pdf',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.picture_as_pdf_outlined),
                  title: Text('Exportar Relatório Especial (PDF)'),
                ),
              ),
              PopupMenuItem(
                value: 'png_all',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.collections_outlined),
                  title: Text('Exportar Todos os Gráficos (PNG)'),
                ),
              ),
              PopupMenuItem(
                value: 'json',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.data_object),
                  title: Text('Exportar Dados Estruturados (JSON)'),
                ),
              ),
            ],
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(
              key: Key('q_tab_charts'),
              icon: Icon(Icons.bar_chart, size: 18),
              text: 'Gráficos',
            ),
            Tab(
              key: Key('q_tab_spreadsheet'),
              icon: Icon(Icons.table_chart_outlined, size: 18),
              text: 'Planilha',
            ),
            Tab(
              key: Key('q_tab_records'),
              icon: Icon(Icons.sticky_note_2_outlined, size: 18),
              text: 'Registros & Notas',
            ),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : Column(
              children: [
                _buildFiltersBar(
                  theme: theme,
                  availableEnvs: availableEnvs,
                  effectiveEnv: effectiveEnv,
                  availableBlocks: availableBlocks,
                  effectiveBlock: effectiveBlock,
                ),
                const Divider(height: 1),
                Expanded(
                  child: qPins.isEmpty
                      ? _buildEmptyState(theme)
                      : TabBarView(
                          controller: _tabController,
                          children: [
                            _buildChartsTab(theme, qPins, stats),
                            _buildSpreadsheetTab(theme, qPins),
                            _buildRecordsAndNotesTab(theme, qPins),
                          ],
                        ),
                ),
              ],
            ),
      ),
    );
  }

  Widget _buildFiltersBar({
    required ThemeData theme,
    required List<String> availableEnvs,
    required String? effectiveEnv,
    required List<String> availableBlocks,
    required String? effectiveBlock,
  }) {
    return Container(
      color: theme.colorScheme.surfaceContainerLowest,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('q_report_search_field'),
                  controller: _searchController,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    hintText: 'Buscar em respostas, notas ou locais...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (availableEnvs.isNotEmpty || availableBlocks.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (availableEnvs.isNotEmpty)
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: effectiveEnv,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Ambiente',
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Todos', overflow: TextOverflow.ellipsis),
                        ),
                        ...availableEnvs.map(
                          (e) => DropdownMenuItem<String?>(
                            value: e,
                            child: Text(e, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => _selectedEnvironment = v),
                    ),
                  ),
                if (availableEnvs.isNotEmpty && availableBlocks.isNotEmpty)
                  const SizedBox(width: 8),
                if (availableBlocks.isNotEmpty)
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: effectiveBlock,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Quadra',
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Todas', overflow: TextOverflow.ellipsis),
                        ),
                        ...availableBlocks.map(
                          (b) => DropdownMenuItem<String?>(
                            value: b,
                            child: Text(b, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => _selectedBlock = v),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 6),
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
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: type.pinColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    label: Text(type.label),
                    selected: _typeFilter == type,
                    onSelected: (selected) {
                      setState(() => _typeFilter = selected ? type : null);
                    },
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.assignment_outlined,
              size: 48,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 10),
            Text(
              'Nenhum questionário encontrado neste recorte.',
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.grey.shade700,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              'Registre estabelecimentos com questionário ou limpe os filtros acima.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: Colors.grey.shade600,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChartsTab(
    ThemeData theme,
    List<EstablishmentPin> qPins,
    List<QuestionFrequencyStat> stats,
  ) {
    final saudaveis =
        qPins.where((p) => p.type == EstablishmentType.saudavel).length;
    final mistos = qPins.where((p) => p.type == EstablishmentType.misto).length;
    final naoSaudaveis =
        qPins.where((p) => p.type == EstablishmentType.naoSaudavel).length;
    final coveragePct =
        _allPins.isEmpty ? 0.0 : (qPins.length / _allPins.length) * 100;

    final envCounts = <String, int>{};
    final blockCounts = <String, int>{};
    var linkedNotesTotal = 0;

    for (final pin in qPins) {
      envCounts[pin.environmentName] =
          (envCounts[pin.environmentName] ?? 0) + 1;
      final block = pin.address.effectiveBlock;
      blockCounts[block] = (blockCounts[block] ?? 0) + 1;
      linkedNotesTotal += _relatedNotesCount(pin);
    }

    final envEntries = envCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final blockEntries = blockCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        // KPIs + Ação rápida de exportar gráficos
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFE0F2F1).withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFF80CBC4)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _KpiTile(
                      label: 'Questionários',
                      value: '${qPins.length}',
                      color: const Color(0xFF004D40),
                    ),
                  ),
                  Expanded(
                    child: _KpiTile(
                      label: 'Cobertura',
                      value: '${coveragePct.toStringAsFixed(0)}%',
                      color: const Color(0xFF1565C0),
                    ),
                  ),
                  Expanded(
                    child: _KpiTile(
                      label: 'Quadras',
                      value: '${blockCounts.length}',
                      color: const Color(0xFF2E7D32),
                    ),
                  ),
                  Expanded(
                    child: _KpiTile(
                      label: 'Notas vinc.',
                      value: '$linkedNotesTotal',
                      color: const Color(0xFFE65100),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('export_all_charts_png_button'),
                      onPressed: _isExporting
                          ? null
                          : () => _exportAllChartsPng(stats),
                      icon: const Icon(Icons.image_outlined, size: 16),
                      label: const Text('Exportar gráficos (PNG)'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('export_q_pdf_button'),
                      onPressed: _isExporting
                          ? null
                          : () => _exportQuestionnairePdf(qPins, stats),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF00695C),
                      ),
                      icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                      label: const Text('Gerar PDF'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Gráfico 1: Classificação
        DonutChartCard(
          title: 'Distribuição por Classificação',
          subtitle: 'Proporção de questionários por tipo de ambiente',
          repaintKey: _typeChartKey,
          onExportPng: () =>
              _exportSingleChartPng(_typeChartKey, 'classificacao'),
          slices: [
            ChartSlice(
              label: EstablishmentType.saudavel.label,
              value: saudaveis.toDouble(),
              color: EstablishmentType.saudavel.pinColor,
            ),
            ChartSlice(
              label: EstablishmentType.misto.label,
              value: mistos.toDouble(),
              color: EstablishmentType.misto.pinColor,
            ),
            ChartSlice(
              label: EstablishmentType.naoSaudavel.label,
              value: naoSaudaveis.toDouble(),
              color: EstablishmentType.naoSaudavel.pinColor,
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Gráfico 2: Por Ambiente
        HorizontalBarChartCard(
          title: 'Questionários por Ambiente',
          subtitle: 'Quantidade de questionários respondidos por categoria',
          repaintKey: _envChartKey,
          onExportPng: () =>
              _exportSingleChartPng(_envChartKey, 'por_ambiente'),
          bars: [
            for (var i = 0; i < envEntries.length; i++)
              ChartSlice(
                label: envEntries[i].key,
                value: envEntries[i].value.toDouble(),
                color: kResearchChartPalette[i % kResearchChartPalette.length],
              ),
          ],
        ),
        const SizedBox(height: 12),

        // Gráfico 3: Por Quadra
        HorizontalBarChartCard(
          title: 'Questionários por Quadra',
          subtitle: 'Distribuição territorial dos questionários aplicados',
          repaintKey: _blockChartKey,
          onExportPng: () =>
              _exportSingleChartPng(_blockChartKey, 'por_quadra'),
          bars: [
            for (var i = 0; i < blockEntries.length; i++)
              ChartSlice(
                label: blockEntries[i].key,
                value: blockEntries[i].value.toDouble(),
                color: kResearchChartPalette[
                    (i + 1) % kResearchChartPalette.length],
              ),
          ],
        ),

        if (stats.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            'Análise Estatística por Pergunta',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Frequência de respostas fechadas e síntese das respostas abertas',
            style: theme.textTheme.bodySmall?.copyWith(
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < stats.length; i++) ...[
            _buildQuestionStatCard(theme, i + 1, stats[i]),
            const SizedBox(height: 12),
          ],
        ],
      ],
    );
  }

  Widget _buildQuestionStatCard(
    ThemeData theme,
    int order,
    QuestionFrequencyStat stat,
  ) {
    if (stat.questionType == QuestionType.texto) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade300),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'P$order. ${stat.questionText}',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Respostas abertas (${stat.openResponses.length} preenchidas)',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 10),
            if (stat.openResponses.isEmpty)
              Text(
                'Nenhuma resposta aberta preenchida.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              )
            else
              for (final resp in stat.openResponses) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: resp.type.pinColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              resp.locality.isNotEmpty
                                  ? '${resp.environmentName} • ${resp.locality}'
                                  : resp.environmentName,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey.shade800,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        resp.answer,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ],
          ],
        ),
      );
    }

    final key = _keyForQuestion(stat.questionKey);
    final entries = stat.counts.entries.toList();
    final slices = <ChartSlice>[
      for (var i = 0; i < entries.length; i++)
        ChartSlice(
          label: entries[i].key,
          value: entries[i].value.toDouble(),
          color: _colorForOption(entries[i].key, i),
        ),
    ];

    if (stat.questionType == QuestionType.simNao && slices.length <= 3) {
      return DonutChartCard(
        title: 'P$order. ${stat.questionText}',
        subtitle:
            '${stat.questionType.label} • ${stat.totalResponses} respostas',
        repaintKey: key,
        onExportPng: () => _exportSingleChartPng(key, 'pergunta_$order'),
        slices: slices,
      );
    }

    return HorizontalBarChartCard(
      title: 'P$order. ${stat.questionText}',
      subtitle: '${stat.questionType.label} • ${stat.totalResponses} respostas',
      repaintKey: key,
      onExportPng: () => _exportSingleChartPng(key, 'pergunta_$order'),
      bars: slices,
    );
  }

  Color _colorForOption(String label, int index) {
    final norm = AddressInfo.normalizeForSearch(label);
    if (norm == 'sim' || norm == 'otima' || norm == 'bom') {
      return const Color(0xFF2E7D32);
    }
    if (norm == 'nao' || norm == 'ruim') {
      return const Color(0xFFD32F2F);
    }
    if (norm == 'regular') {
      return const Color(0xFFFBC02D);
    }
    if (norm == 'nao respondida') {
      return Colors.grey.shade500;
    }
    return kResearchChartPalette[index % kResearchChartPalette.length];
  }

  Widget _buildSpreadsheetTab(ThemeData theme, List<EstablishmentPin> qPins) {
    final questionHeaders =
        ReportExportService.extractUniqueQuestionHeaders(qPins);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const Key('export_q_csv_button'),
                  onPressed:
                      _isExporting ? null : () => _exportSpreadsheetCsv(qPins),
                  icon: const Icon(Icons.table_chart_outlined, size: 17),
                  label: const Text('Exportar Planilha CSV'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('copy_q_tsv_button'),
                  onPressed: () => _copySpreadsheetTsv(qPins),
                  icon: const Icon(Icons.copy_all_outlined, size: 17),
                  label: const Text('Copiar p/ Excel'),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Icon(Icons.swipe, size: 15, color: Colors.grey.shade600),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${qPins.length} linhas • ${10 + questionHeaders.length} colunas (deslize horizontalmente para ver todas as perguntas e notas)',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(10),
                ),
                clipBehavior: Clip.antiAlias,
                child: DataTable(
                  headingRowColor: WidgetStateProperty.all(
                    const Color(0xFF004D40).withValues(alpha: 0.1),
                  ),
                  dataRowMinHeight: 44,
                  dataRowMaxHeight: 84,
                  columnSpacing: 18,
                  horizontalMargin: 12,
                  headingTextStyle: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                    color: Color(0xFF004D40),
                  ),
                  dataTextStyle: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF1F2937),
                  ),
                  columns: [
                    const DataColumn(label: Text('#')),
                    const DataColumn(label: Text('Data/Hora')),
                    const DataColumn(label: Text('Ambiente')),
                    const DataColumn(label: Text('Tipo')),
                    const DataColumn(label: Text('Quadra')),
                    const DataColumn(label: Text('Rua')),
                    const DataColumn(label: Text('Coordenadas')),
                    const DataColumn(label: Text('Notas Estab.')),
                    const DataColumn(label: Text('Notas Rua')),
                    const DataColumn(label: Text('Notas Quadra')),
                    for (var i = 0; i < questionHeaders.length; i++)
                      DataColumn(
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            'P${i + 1}: ${questionHeaders[i]}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                  rows: [
                    for (var rowIdx = 0; rowIdx < qPins.length; rowIdx++)
                      _buildSpreadsheetRow(rowIdx, qPins[rowIdx], questionHeaders),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  DataRow _buildSpreadsheetRow(
    int rowIdx,
    EstablishmentPin pin,
    List<String> questionHeaders,
  ) {
    final answerMap = <String, String>{};
    for (final a in pin.questionnaireAnswers) {
      final label = a.questionText.trim().isNotEmpty
          ? a.questionText.trim()
          : a.questionId;
      answerMap[label] = a.answerText.trim();
    }

    final estNotes = ReportExportService.relatedNotesForPin(
      pin,
      _allNotes,
      scope: NoteScope.establishment,
    ).map((n) => n.summaryText).join(' | ');
    final streetNotes = ReportExportService.relatedNotesForPin(
      pin,
      _allNotes,
      scope: NoteScope.street,
    ).map((n) => n.summaryText).join(' | ');
    final blockNotes = ReportExportService.relatedNotesForPin(
      pin,
      _allNotes,
      scope: NoteScope.block,
    ).map((n) => n.summaryText).join(' | ');

    Widget boundedCell(String text, {double maxWidth = 180}) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Text(
          text.isEmpty ? '—' : text,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }

    return DataRow(
      color: WidgetStateProperty.all(
        rowIdx.isOdd ? Colors.grey.shade50 : Colors.white,
      ),
      cells: [
        DataCell(Text('${rowIdx + 1}')),
        DataCell(Text(ReportExportService.formatDateTime(pin.createdAt))),
        DataCell(boundedCell(pin.environmentName, maxWidth: 150)),
        DataCell(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: pin.type.pinColor,
              borderRadius: BorderRadius.circular(8),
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
        ),
        DataCell(boundedCell(pin.address.block, maxWidth: 130)),
        DataCell(boundedCell(pin.address.street, maxWidth: 130)),
        DataCell(
          Text(
            '${pin.latitude.toStringAsFixed(5)}, ${pin.longitude.toStringAsFixed(5)}',
          ),
        ),
        DataCell(boundedCell(estNotes, maxWidth: 190)),
        DataCell(boundedCell(streetNotes, maxWidth: 180)),
        DataCell(boundedCell(blockNotes, maxWidth: 180)),
        for (final header in questionHeaders)
          DataCell(boundedCell(answerMap[header] ?? '', maxWidth: 180)),
      ],
    );
  }

  Widget _buildRecordsAndNotesTab(
    ThemeData theme,
    List<EstablishmentPin> qPins,
  ) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      itemCount: qPins.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final pin = qPins[index];
        final estNotes = ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.establishment,
        );
        final streetNotes = ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.street,
        );
        final blockNotes = ReportExportService.relatedNotesForPin(
          pin,
          _allNotes,
          scope: NoteScope.block,
        );

        return Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      margin: const EdgeInsets.only(top: 3),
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
                              fontSize: 14.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${pin.type.label}${pin.address.localityLabel.isNotEmpty ? ' • ${pin.address.localityLabel}' : ''}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          Text(
                            ReportExportService.formatDateTime(pin.createdAt),
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: estNotes.isEmpty
                          ? 'Adicionar nota'
                          : 'Notas do estabelecimento (${estNotes.length})',
                      icon: Icon(
                        estNotes.isNotEmpty
                            ? Icons.sticky_note_2
                            : Icons.note_add_outlined,
                        color: estNotes.isNotEmpty
                            ? const Color(0xFFF57F17)
                            : Colors.grey.shade600,
                      ),
                      onPressed: () => _managePinNotes(pin),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 8),
                for (final ans in pin.questionnaireAnswers) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${ans.questionOrder}. ${ans.questionText}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        Text(
                          ans.answerText.isNotEmpty
                              ? ans.answerText
                              : 'Não respondida',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (estNotes.isNotEmpty ||
                    streetNotes.isNotEmpty ||
                    blockNotes.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  const Divider(height: 1),
                  const SizedBox(height: 8),
                  const Text(
                    'Registros de Notas Associados',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFE65100),
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final note in [
                    ...estNotes,
                    ...streetNotes,
                    ...blockNotes,
                  ])
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: note.scope.badgeBackground.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: note.scope.color.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${note.scope.label} (${note.targetLabel})',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: note.scope.color,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            note.summaryText,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _KpiTile extends StatelessWidget {
  const _KpiTile({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
        Text(
          label,
          style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}
