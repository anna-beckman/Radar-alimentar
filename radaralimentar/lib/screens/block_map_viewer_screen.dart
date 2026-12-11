import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';
import '../services/database_service.dart';
import '../services/report_export_service.dart';
import '../widgets/pin_notes_sheet.dart';

class BlockMapViewerScreen extends StatefulWidget {
  const BlockMapViewerScreen({
    super.key,
    required this.title,
    required this.subtitle,
    required this.pins,
    required this.trackPoints,
    this.notes = const [],
    this.databaseService,
    this.tileProvider,
    this.isMonitoringEnabled = true,
  });

  final String title;
  final String subtitle;
  final List<EstablishmentPin> pins;
  final List<TrackPoint> trackPoints;
  final List<FieldNote> notes;
  final DatabaseService? databaseService;
  final TileProvider? tileProvider;
  final bool isMonitoringEnabled;

  @override
  State<BlockMapViewerScreen> createState() => _BlockMapViewerScreenState();
}

class _BlockMapViewerScreenState extends State<BlockMapViewerScreen> {
  static const LatLng _fallbackCenter = LatLng(-10.184, -48.3336);

  final MapController _mapController = MapController();
  final GlobalKey _mapCaptureKey = GlobalKey();

  late List<EstablishmentPin> _pins;
  late List<FieldNote> _notes;
  bool _showLabels = false;
  bool _isExporting = false;
  bool _mapReady = false;

  @override
  void initState() {
    super.initState();
    _pins = List<EstablishmentPin>.from(widget.pins);
    _notes = List<FieldNote>.from(widget.notes);
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  List<LatLng> get _allPoints {
    return [
      ...widget.trackPoints.map((pt) => pt.latLng),
      ..._pins.map((pin) => pin.latLng),
    ];
  }

  LatLng get _initialCenter {
    final pts = _allPoints;
    if (pts.isEmpty) return _fallbackCenter;
    double latSum = 0;
    double lngSum = 0;
    for (final pt in pts) {
      latSum += pt.latitude;
      lngSum += pt.longitude;
    }
    return LatLng(latSum / pts.length, lngSum / pts.length);
  }

  void _fitToBounds() {
    if (!_mapReady) return;
    final pts = _allPoints;
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _mapController.move(pts.first, 17.0);
      return;
    }
    final bounds = LatLngBounds.fromPoints(pts);
    // Se todos os pontos forem idênticos, evita erro de bounds degenerados.
    if ((bounds.north - bounds.south).abs() < 1e-6 &&
        (bounds.east - bounds.west).abs() < 1e-6) {
      _mapController.move(pts.first, 17.0);
      return;
    }
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: bounds,
        padding: const EdgeInsets.all(52),
        maxZoom: 18.0,
      ),
    );
  }

  Future<void> _exportMapPng() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final pngBytes = await ReportExportService.captureWidgetToPng(
        _mapCaptureKey,
        pixelRatio: 3.0,
      );
      if (pngBytes == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Não foi possível capturar a imagem do mapa.'),
          ),
        );
        return;
      }

      final result = await ReportExportService.saveAndShareBytes(
        bytes: pngBytes,
        baseFileName: 'mapa_${widget.title}',
        extension: 'png',
        mimeType: 'image/png',
        shareSubject: 'Mapa - ${widget.title}',
        shareText: 'Mapa da pesquisa (${widget.title}) - Radar Alimentar',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.shared
                ? 'Imagem PNG exportada e pronta para compartilhamento!'
                : 'Imagem PNG salva em: ${result.primaryPath}',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao exportar imagem: $e')),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportLocalityGeoJson() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final geoJson = ReportExportService.buildGeoJsonString(
        pins: _pins,
        trackPoints: widget.trackPoints,
        notes: _notes,
      );
      final result = await ReportExportService.saveAndShareBytes(
        bytes: Uint8List.fromList(utf8.encode(geoJson)),
        baseFileName: 'mapa_${widget.title}',
        extension: 'geojson',
        mimeType: 'application/geo+json',
        shareSubject: 'GeoJSON - ${widget.title}',
        shareText: 'Dados geográficos (${widget.title}) - Radar Alimentar',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.shared
                ? 'GeoJSON exportado com sucesso!'
                : 'GeoJSON salvo em: ${result.primaryPath}',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao exportar GeoJSON: $e')),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _openPinNotes(EstablishmentPin pin) async {
    final db = widget.databaseService;
    if (db == null) return;
    final changed = await showPinNotesSheet(
      context: context,
      databaseService: db,
      pin: pin,
      isMonitoringEnabled: widget.isMonitoringEnabled,
    );
    if (!changed || !mounted) return;
    final updatedNotes = await db.getNotes(
      pinId: pin.id,
      scope: NoteScope.establishment,
    );
    if (!mounted) return;
    setState(() {
      _pins = _pins
          .map((p) => p.id == pin.id ? p.copyWith(notes: updatedNotes) : p)
          .toList();
      _notes = [
        ..._notes.where(
          (n) => !(n.scope == NoteScope.establishment && n.pinId == pin.id),
        ),
        ...updatedNotes,
      ];
    });
  }

  void _showPinDetailsSheet(EstablishmentPin pin) {
    final pinNotes = pin.notes.isNotEmpty
        ? pin.notes
        : _notes
            .where((n) => n.scope == NoteScope.establishment && n.pinId == pin.id)
            .toList();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: pin.type.badgeBackground,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.location_on,
                      color: pin.type.pinColor,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          pin.environmentName,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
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
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (pin.address.displayAddress.isNotEmpty)
                Text(
                  'Endereço: ${pin.address.displayAddress}',
                  style: theme.textTheme.bodyMedium,
                ),
              const SizedBox(height: 4),
              Text(
                'Coordenadas: ${pin.latitude.toStringAsFixed(6)}, ${pin.longitude.toStringAsFixed(6)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.grey.shade700,
                ),
              ),
              Text(
                'Registrado em: ${ReportExportService.formatDateTime(pin.createdAt)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.grey.shade700,
                ),
              ),
              if (pin.questionnaireAnswers.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Divider(),
                Text(
                  'Respostas do Questionário',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                for (final ans in pin.questionnaireAnswers) ...[
                  Text(
                    '${ans.questionOrder}. ${ans.questionText}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: Colors.grey.shade700,
                    ),
                  ),
                  Text(
                    ans.answerText.isNotEmpty ? ans.answerText : 'Não respondida',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
              ],
              if (pinNotes.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Divider(),
                Text(
                  'Notas do Estabelecimento (${pinNotes.length})',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFFE65100),
                  ),
                ),
                const SizedBox(height: 6),
                for (final note in pinNotes) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFDF5),
                      borderRadius: BorderRadius.circular(10),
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
                              fontSize: 12.5,
                            ),
                          ),
                        Text(note.content, style: const TextStyle(fontSize: 12.5)),
                      ],
                    ),
                  ),
                ],
              ],
              if (widget.databaseService != null) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _openPinNotes(pin);
                    },
                    icon: const Icon(Icons.sticky_note_2_outlined),
                    label: Text(
                      pinNotes.isEmpty
                          ? 'Adicionar nota a este estabelecimento'
                          : 'Gerenciar notas (${pinNotes.length})',
                    ),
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

  void _showLocalityNotesSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
            ),
            child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Notas vinculadas a ${widget.title} (${_notes.length})',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                if (_notes.isEmpty)
                  Text(
                    'Nenhuma nota registrada nesta localidade.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.grey.shade700,
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _notes.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final note = _notes[index];
                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: note.scope.badgeBackground.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: note.scope.color.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    note.scope.icon,
                                    size: 14,
                                    color: note.scope.color,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '${note.scope.label} • ${note.targetLabel}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: note.scope.color,
                                    ),
                                  ),
                                ],
                              ),
                              if (note.title.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  note.title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 3),
                              Text(note.content),
                            ],
                          ),
                        );
                      },
                    ),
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
    final segments = ReportExportService.splitTrackSegments(widget.trackPoints);
    final distanceMeters =
        ReportExportService.calculateDistanceMeters(widget.trackPoints);
    final saudaveis =
        _pins.where((p) => p.type == EstablishmentType.saudavel).length;
    final mistos = _pins.where((p) => p.type == EstablishmentType.misto).length;
    final naoSaudaveis =
        _pins.where((p) => p.type == EstablishmentType.naoSaudavel).length;
    final qCount = _pins
        .where((p) => p.hasQuestionnaire || p.questionnaireAnswers.isNotEmpty)
        .length;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              widget.subtitle,
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _showLabels ? 'Ocultar rótulos' : 'Mostrar rótulos',
            icon: Icon(
              _showLabels ? Icons.label : Icons.label_outline,
            ),
            onPressed: () => setState(() => _showLabels = !_showLabels),
          ),
          IconButton(
            tooltip: 'Reenquadrar mapa',
            icon: const Icon(Icons.fit_screen),
            onPressed: _fitToBounds,
          ),
          IconButton(
            key: const Key('export_block_map_png_button'),
            tooltip: 'Exportar imagem do mapa (PNG)',
            icon: _isExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.image_outlined),
            onPressed: _isExporting ? null : _exportMapPng,
          ),
          PopupMenuButton<String>(
            tooltip: 'Mais opções de exportação',
            onSelected: (value) {
              if (value == 'png') _exportMapPng();
              if (value == 'geojson') _exportLocalityGeoJson();
              if (value == 'notes') _showLocalityNotesSheet();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'png',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.image_outlined),
                  title: Text('Exportar mapa como PNG'),
                ),
              ),
              const PopupMenuItem(
                value: 'geojson',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.map_outlined),
                  title: Text('Exportar GeoJSON (QGIS)'),
                ),
              ),
              PopupMenuItem(
                value: 'notes',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.sticky_note_2_outlined),
                  title: Text('Ver notas (${_notes.length})'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RepaintBoundary(
        key: _mapCaptureKey,
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: _initialCenter,
                      initialZoom: 16.0,
                      onMapReady: () {
                        _mapReady = true;
                        _fitToBounds();
                      },
                    ),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.example.radaralimentar',
                        tileProvider: widget.tileProvider,
                      ),
                      if (segments.any((s) => s.length >= 2))
                        PolylineLayer(
                          polylines: [
                            for (final seg in segments)
                              if (seg.length >= 2)
                                Polyline(
                                  points: seg.map((p) => p.latLng).toList(),
                                  strokeWidth: 5.0,
                                  color: const Color(0xFF1565C0),
                                  borderStrokeWidth: 2.5,
                                  borderColor: Colors.white,
                                ),
                          ],
                        ),
                      if (widget.trackPoints.isNotEmpty)
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: widget.trackPoints.first.latLng,
                              width: 24,
                              height: 24,
                              child: Tooltip(
                                message: 'Início do caminho',
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1565C0),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2.5,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.play_arrow,
                                    size: 13,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                            if (widget.trackPoints.length > 1)
                              Marker(
                                point: widget.trackPoints.last.latLng,
                                width: 24,
                                height: 24,
                                child: Tooltip(
                                  message: 'Fim do caminho',
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0D47A1),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2.5,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.flag,
                                      size: 12,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      MarkerLayer(
                        markers: _pins.map(_buildPinMarker).toList(),
                      ),
                    ],
                  ),
                  // Selo de título no topo para ficar registrado na exportação PNG
                  Positioned(
                    top: 10,
                    left: 10,
                    right: 10,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black26,
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              widget.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                                color: Color(0xFF111827),
                              ),
                            ),
                            _LegendDot(
                              color: EstablishmentType.saudavel.pinColor,
                              label: '$saudaveis',
                            ),
                            _LegendDot(
                              color: EstablishmentType.misto.pinColor,
                              label: '$mistos',
                            ),
                            _LegendDot(
                              color: EstablishmentType.naoSaudavel.pinColor,
                              label: '$naoSaudaveis',
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 14,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1565C0),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  ReportExportService.formatDistance(
                                    distanceMeters,
                                  ),
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF0D47A1),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 6,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        '© OpenStreetMap • Radar Alimentar',
                        style: TextStyle(fontSize: 10, color: Colors.black87),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Barra inferior com métricas da quadra/rua + atalho de notas e exportação
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(
                  top: BorderSide(color: Colors.grey.shade300),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _MiniStat(
                            icon: Icons.location_on,
                            color: const Color(0xFF2E7D32),
                            label: 'Pins',
                            value: '${_pins.length}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        flex: 2,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _MiniStat(
                            icon: Icons.route,
                            color: const Color(0xFF1565C0),
                            label: 'Caminho',
                            value:
                                '${ReportExportService.formatDistance(distanceMeters)} (${widget.trackPoints.length} pts)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _MiniStat(
                            icon: Icons.assignment_turned_in_outlined,
                            color: const Color(0xFF00695C),
                            label: 'Quest.',
                            value: '$qCount',
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: _showLocalityNotesSheet,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: _MiniStat(
                                icon: Icons.sticky_note_2,
                                color: const Color(0xFFE65100),
                                label: 'Notas',
                                value: '${_notes.length}',
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  Marker _buildPinMarker(EstablishmentPin pin) {
    final hasNotes = pin.hasNotes ||
        _notes.any((n) => n.scope == NoteScope.establishment && n.pinId == pin.id);

    return Marker(
      point: pin.latLng,
      width: _showLabels ? 120 : 44,
      height: _showLabels ? 62 : 44,
      alignment: Alignment.topCenter,
      child: GestureDetector(
        onTap: () => _showPinDetailsSheet(pin),
        child: Tooltip(
          message: '${pin.environmentName} (${pin.type.label})',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showLabels)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1.5,
                  ),
                  margin: const EdgeInsets.only(bottom: 1),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: pin.type.pinColor,
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    pin.environmentName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.black87,
                    ),
                  ),
                ),
              SizedBox(
                width: 42,
                height: 42,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(
                      Icons.location_on,
                      size: 40,
                      color: Colors.black.withValues(alpha: 0.35),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Icon(
                        Icons.location_on,
                        size: 36,
                        color: pin.type.pinColor,
                      ),
                    ),
                    Positioned(
                      top: 9,
                      child: Container(
                        width: 9,
                        height: 9,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    if (hasNotes)
                      Positioned(
                        top: 2,
                        right: 4,
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: const BoxDecoration(
                            color: Color(0xFFFFB300),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.sticky_note_2,
                            size: 10,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({
    required this.color,
    required this.label,
  });

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black26, width: 0.6),
          ),
        ),
        const SizedBox(width: 3),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: Colors.black87,
          ),
        ),
      ],
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ],
        ),
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: Colors.grey.shade700),
        ),
      ],
    );
  }
}
