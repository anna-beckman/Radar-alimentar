import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';
import '../services/config_service.dart';
import '../services/database_service.dart';
import '../services/geocoding_service.dart';
import '../services/location_service.dart';
import '../widgets/note_editor_modal.dart';
import '../widgets/pin_notes_sheet.dart';
import '../widgets/questionnaire_modal.dart';
import 'notes_screen.dart';
import 'reports_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.databaseService,
    this.locationService,
    this.geocodingService,
    this.configService,
    this.tileProvider,
    this.initialMonitoringEnabled = true,
  });

  final DatabaseService? databaseService;
  final LocationService? locationService;
  final GeocodingService? geocodingService;
  final ConfigService? configService;
  final TileProvider? tileProvider;
  final bool initialMonitoringEnabled;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const LatLng _defaultCenter = LatLng(-10.184, -48.3336);
  static const double _defaultZoom = 16.0;
  static const double _minTrackDistanceMeters = 3.0;

  late final DatabaseService _databaseService;
  late final LocationService _locationService;
  late final GeocodingService _geocodingService;
  late final ConfigService _configService;

  final MapController _mapController = MapController();
  final TextEditingController _latController = TextEditingController();
  final TextEditingController _lngController = TextEditingController();
  final Distance _distanceCalculator = const Distance();

  StreamSubscription<LatLng>? _positionSubscription;

  EnvironmentCatalog _catalog = const EnvironmentCatalog(
    environments: [],
    questionnaires: [],
  );

  List<EstablishmentPin> _pins = [];
  List<TrackPoint> _trackPoints = [];
  List<FieldNote> _notes = [];
  LatLng? _currentPosition;

  AddressInfo _autoAddress = AddressInfo.empty;
  AddressInfo? _manualAddress;

  EnvironmentConfig? _selectedEnvironment;
  EstablishmentType? _selectedType;
  bool _isFilteredByType = false;

  bool _isLoadingData = true;
  bool _isSavingPin = false;
  late bool _isMonitoringEnabled;
  bool _isTrackingPath = true;
  bool _followUser = true;
  bool _mapReady = false;

  LocationAccessStatus _locationStatus = LocationAccessStatus.ready;
  String _locationMessage = 'Buscando GPS...';

  AddressInfo get _activeAddress => _manualAddress ?? _autoAddress;

  List<EnvironmentConfig> get _visibleEnvironments {
    if (_isFilteredByType && _selectedType != null) {
      return _catalog.environmentsForType(_selectedType);
    }
    return _catalog.environments;
  }

  @override
  void initState() {
    super.initState();
    _isMonitoringEnabled = widget.initialMonitoringEnabled;
    _isTrackingPath = widget.initialMonitoringEnabled;
    if (!_isMonitoringEnabled) {
      _locationMessage = 'Monitoramento desligado';
    }
    _databaseService = widget.databaseService ?? DatabaseService();
    _locationService =
        widget.locationService ?? const GeolocatorLocationService();
    _geocodingService = widget.geocodingService ?? NominatimGeocodingService();
    _configService = widget.configService ?? const ConfigService();
    _initialize();
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _latController.dispose();
    _lngController.dispose();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    await Future.wait([
      _loadCatalog(),
      _loadSavedData(),
    ]);
    if (_isMonitoringEnabled) {
      await _startLocationTracking();
    }
  }

  bool _requireMonitoringEnabled(String actionDescription) {
    if (_isMonitoringEnabled) return true;
    _showSnackBar(
      'Monitoramento desligado. Ligue o interruptor para $actionDescription.',
      isError: true,
    );
    return false;
  }

  Future<void> _setMonitoringEnabled(bool enabled) async {
    if (_isMonitoringEnabled == enabled) return;

    setState(() {
      _isMonitoringEnabled = enabled;
      if (!enabled) {
        _isTrackingPath = false;
        _locationMessage = 'Monitoramento desligado';
      } else {
        _isTrackingPath = true;
      }
    });

    if (!enabled) {
      await _positionSubscription?.cancel();
      _positionSubscription = null;
      if (mounted) {
        _showSnackBar(
          'Monitoramento desligado. Trajeto, pins, questionários e novos registros pausados.',
        );
      }
    } else {
      await _startLocationTracking();
      if (mounted) {
        _showSnackBar('Monitoramento ligado. GPS e registros ativados.');
      }
    }
  }

  Future<void> _loadCatalog() async {
    try {
      final catalog = await _configService.loadCatalog();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
      });
    } catch (e) {
      if (!mounted) return;
      _showSnackBar('Erro ao carregar configurações JSON: $e', isError: true);
    }
  }

  Future<void> _loadSavedData() async {
    try {
      final results = await Future.wait([
        _databaseService.getPins(),
        _databaseService.getTrackPoints(),
        _databaseService.getNotes(),
      ]);

      if (!mounted) return;

      final pins = results[0] as List<EstablishmentPin>;
      final trackPoints = results[1] as List<TrackPoint>;
      final notes = results[2] as List<FieldNote>;

      setState(() {
        _pins = pins;
        _trackPoints = trackPoints;
        _notes = notes;
        _isLoadingData = false;
      });

      if (_currentPosition == null && trackPoints.isNotEmpty) {
        final lastPoint = trackPoints.last.latLng;
        _updateCoordinateFields(lastPoint);
        _moveMapSafely(lastPoint, _defaultZoom);
        if (_autoAddress.isEmpty && trackPoints.last.address.hasAny) {
          setState(() => _autoAddress = trackPoints.last.address);
        }
      } else if (_currentPosition == null && pins.isNotEmpty) {
        _moveMapSafely(pins.first.latLng, _defaultZoom);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingData = false;
      });
      _showSnackBar('Erro ao carregar dados do SQLite: $e', isError: true);
    }
  }

  Future<void> _startLocationTracking() async {
    await _positionSubscription?.cancel();
    _positionSubscription = null;

    if (!mounted || !_isMonitoringEnabled) return;
    setState(() {
      _locationMessage = 'Buscando GPS...';
    });

    final access = await _locationService.ensureAccess();
    if (!mounted || !_isMonitoringEnabled) return;

    setState(() {
      _locationStatus = access.status;
      _locationMessage = access.message;
    });

    if (!access.isReady) {
      return;
    }

    final initialPos = await _locationService.getCurrentLocation();
    if (!mounted || !_isMonitoringEnabled) return;

    if (initialPos != null) {
      await _onPositionReceived(initialPos, forceMove: true);
    }

    if (!mounted || !_isMonitoringEnabled) return;
    _positionSubscription = _locationService.getPositionStream().listen(
      (position) {
        _onPositionReceived(position);
      },
      onError: (_) {
        if (!mounted || !_isMonitoringEnabled) return;
        setState(() {
          _locationStatus = LocationAccessStatus.unavailable;
          _locationMessage = 'Falha ao acompanhar GPS. Toque para tentar.';
        });
      },
    );
  }

  Future<void> _onPositionReceived(
    LatLng position, {
    bool forceMove = false,
  }) async {
    if (!mounted || !_isMonitoringEnabled) return;

    setState(() {
      _currentPosition = position;
      _locationStatus = LocationAccessStatus.ready;
      _locationMessage = _isTrackingPath ? 'GPS ativo' : 'GPS pausado';
    });

    _updateCoordinateFields(position);

    if (forceMove || _followUser) {
      final zoom = _mapReady ? _mapController.camera.zoom : _defaultZoom;
      _moveMapSafely(position, zoom < 14 ? _defaultZoom : zoom);
    }

    AddressInfo resolvedAddress = _activeAddress;
    if (_manualAddress == null) {
      final geocoded = await _geocodingService.reverseGeocode(position);
      if (mounted && geocoded.hasAny) {
        setState(() {
          _autoAddress = geocoded;
        });
        resolvedAddress = geocoded;
      }
    }

    if (_isTrackingPath) {
      await _recordTrackPointIfMoved(position, address: resolvedAddress);
    }
  }

  Future<void> _recordTrackPointIfMoved(
    LatLng position, {
    AddressInfo? address,
  }) async {
    if (!_isMonitoringEnabled) return;
    if (_trackPoints.isNotEmpty) {
      final last = _trackPoints.last.latLng;
      final meters = _distanceCalculator.as(LengthUnit.Meter, last, position);
      if (meters < _minTrackDistanceMeters) {
        return;
      }
    }

    final effectiveAddress = address ?? _activeAddress;
    final newPoint = TrackPoint(
      latitude: position.latitude,
      longitude: position.longitude,
      recordedAt: DateTime.now(),
      address: effectiveAddress,
      localityLabel: effectiveAddress.localityLabel,
    );

    try {
      final saved = await _databaseService.insertTrackPoint(newPoint);
      if (!mounted) return;
      setState(() {
        _trackPoints = [..._trackPoints, saved];
      });
    } catch (_) {
      // Ignore transient DB write failures during background location ticks.
    }
  }

  void _updateCoordinateFields(LatLng position) {
    _latController.text = position.latitude.toStringAsFixed(6);
    _lngController.text = position.longitude.toStringAsFixed(6);
  }

  void _moveMapSafely(LatLng target, double zoom) {
    if (!_mapReady) return;
    _mapController.move(target, zoom);
  }

  LatLng? _parseCoordinatesFromFields() {
    final latText = _latController.text.trim().replaceAll(',', '.');
    final lngText = _lngController.text.trim().replaceAll(',', '.');

    final lat = double.tryParse(latText);
    final lng = double.tryParse(lngText);

    if (lat == null || lng == null) {
      return null;
    }
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) {
      return null;
    }

    return LatLng(lat, lng);
  }

  void _onEnvironmentSelected(String? environmentName) {
    if (environmentName == null) return;
    final env = _catalog.findEnvironment(environmentName);
    if (env == null) return;

    setState(() {
      _selectedEnvironment = env;
      // Ao escolher o ambiente, o tipo ajusta-se automaticamente
      _selectedType = env.type;
    });
  }

  void _onTypeSelected(EstablishmentType? type) {
    setState(() {
      if (type == null) {
        _isFilteredByType = false;
        _selectedType = null;
        _selectedEnvironment = null;
      } else {
        // Ao escolher o tipo primeiro, os ambientes são filtrados
        _isFilteredByType = true;
        _selectedType = type;
        if (_selectedEnvironment != null &&
            _selectedEnvironment!.type != type) {
          _selectedEnvironment = null;
        }
      }
    });
  }

  void _clearTypeFilter() {
    setState(() {
      _isFilteredByType = false;
      if (_selectedEnvironment == null) {
        _selectedType = null;
      }
    });
  }

  Future<AddressInfo> _resolveAddressForCoordinates(LatLng coords) async {
    if (_manualAddress != null) {
      return _manualAddress!;
    }
    final geocoded = await _geocodingService.reverseGeocode(coords);
    if (geocoded.hasAny) {
      if (mounted) {
        setState(() => _autoAddress = geocoded);
      }
      return geocoded;
    }
    return _autoAddress;
  }

  Future<void> _addPin() async {
    if (_isSavingPin) return;
    if (!_requireMonitoringEnabled('adicionar pins ou questionários')) return;

    final selectedEnv = _selectedEnvironment;
    if (selectedEnv == null) {
      _showSnackBar(
        'Selecione um ambiente antes de adicionar o pin.',
        isError: true,
      );
      return;
    }

    final coords = _parseCoordinatesFromFields() ?? _currentPosition;
    if (coords == null) {
      _showSnackBar(
        'Aguarde o GPS ou informe Latitude e Longitude válidas.',
        isError: true,
      );
      return;
    }

    setState(() {
      _isSavingPin = true;
    });

    try {
      var address = await _resolveAddressForCoordinates(coords);
      if (!mounted) return;

      var answers = const <QuestionnaireAnswer>[];
      var hasQuestionnaire = false;

      if (selectedEnv.hasQuestionnaire) {
        final questionnaire = _catalog.findQuestionnaire(
          selectedEnv.name,
          type: selectedEnv.type,
        );

        if (questionnaire != null) {
          setState(() => _isSavingPin = false);

          final modalResult = await showQuestionnaireModal(
            context: context,
            questionnaire: questionnaire,
            type: selectedEnv.type,
            coordinates: coords,
            initialAddress: address,
          );

          if (!mounted || modalResult == null) {
            return;
          }

          setState(() => _isSavingPin = true);
          answers = modalResult.answers;
          address = modalResult.address;
          hasQuestionnaire = true;
        }
      }

      final pin = EstablishmentPin(
        latitude: coords.latitude,
        longitude: coords.longitude,
        category: selectedEnv.name,
        type: selectedEnv.type,
        createdAt: DateTime.now(),
        hasQuestionnaire: hasQuestionnaire,
        address: address,
        questionnaireAnswers: answers,
      );

      final savedPin = await _databaseService.insertPin(pin);
      if (!mounted) return;

      setState(() {
        _pins = [savedPin, ..._pins];
        _isSavingPin = false;
      });

      _updateCoordinateFields(coords);
      _moveMapSafely(
        coords,
        _mapReady && _mapController.camera.zoom >= 15
            ? _mapController.camera.zoom
            : _defaultZoom,
      );

      _showSnackBar(
        hasQuestionnaire
            ? 'Registro e questionário salvos: ${savedPin.environmentName}'
            : 'Pin salvo: ${savedPin.environmentName} (${savedPin.type.label})',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSavingPin = false;
      });
      _showSnackBar('Erro ao salvar pin: $e', isError: true);
    }
  }

  Future<void> _deletePin(EstablishmentPin pin) async {
    if (!_requireMonitoringEnabled('remover registros')) return;
    final id = pin.id;
    if (id == null) return;

    await _databaseService.deletePin(id);
    if (!mounted) return;

    setState(() {
      _pins = _pins.where((item) => item.id != id).toList();
    });

    _showSnackBar('Pin removido.');
  }

  Future<void> _openReports() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReportsScreen(
          databaseService: _databaseService,
          tileProvider: widget.tileProvider,
          isMonitoringEnabled: _isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadSavedData();
    }
  }

  Future<void> _openNotesScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NotesScreen(
          databaseService: _databaseService,
          initialAddress: _activeAddress,
          currentCoordinates: _currentPosition ?? _parseCoordinatesFromFields(),
          isMonitoringEnabled: _isMonitoringEnabled,
        ),
      ),
    );
    if (mounted) {
      await _loadSavedData();
    }
  }

  Future<void> _openQuickLocalityNote() async {
    if (!_requireMonitoringEnabled('adicionar notas')) return;
    final blocks = <String>{
      if (_activeAddress.block.trim().isNotEmpty) _activeAddress.block.trim(),
      ..._pins
          .map((p) => p.address.block.trim())
          .where((b) => b.isNotEmpty),
      ..._trackPoints
          .map((t) => t.address.block.trim())
          .where((b) => b.isNotEmpty),
    }.toList()
      ..sort();

    final streets = <String>{
      if (_activeAddress.street.trim().isNotEmpty) _activeAddress.street.trim(),
      ..._pins
          .map((p) => p.address.street.trim())
          .where((s) => s.isNotEmpty),
      ..._trackPoints
          .map((t) => t.address.street.trim())
          .where((s) => s.isNotEmpty),
    }.toList()
      ..sort();

    final initialScope = _activeAddress.street.trim().isNotEmpty
        ? NoteScope.street
        : NoteScope.block;

    final note = await showNoteEditorModal(
      context: context,
      initialScope: initialScope,
      initialAddress: _activeAddress,
      currentCoordinates: _currentPosition ?? _parseCoordinatesFromFields(),
      availablePins: _pins,
      knownBlocks: blocks,
      knownStreets: streets,
    );
    if (note == null) return;

    await _databaseService.insertNote(note);
    await _loadSavedData();
    _showSnackBar('Nota salva (${note.scope.label}: ${note.targetLabel}).');
  }

  Future<void> _openPinNotes(EstablishmentPin pin) async {
    final changed = await showPinNotesSheet(
      context: context,
      databaseService: _databaseService,
      pin: pin,
      isMonitoringEnabled: _isMonitoringEnabled,
    );
    if (changed && mounted) {
      await _loadSavedData();
    }
  }

  Future<void> _showLocalityEditor() async {
    if (!_requireMonitoringEnabled('editar a localidade')) return;
    final blockController = TextEditingController(text: _activeAddress.block);
    final streetController = TextEditingController(text: _activeAddress.street);
    final neighborhoodController = TextEditingController(
      text: _activeAddress.neighborhood,
    );

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final insets = MediaQuery.viewInsetsOf(sheetContext);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + insets.bottom),
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Localidade atual do trajeto',
                style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'O endereço é detectado automaticamente pelo GPS, ou você pode informar a quadra/rua manualmente.',
                style: Theme.of(sheetContext).textTheme.bodySmall?.copyWith(
                  color: Colors.grey.shade700,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('locality_block_input'),
                controller: blockController,
                decoration: const InputDecoration(
                  labelText: 'Quadra',
                  hintText: 'Ex: Quadra 403 Norte',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('locality_street_input'),
                controller: streetController,
                decoration: const InputDecoration(
                  labelText: 'Rua / Alameda',
                  hintText: 'Ex: Alameda 9',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('locality_neighborhood_input'),
                controller: neighborhoodController,
                decoration: const InputDecoration(
                  labelText: 'Bairro / Setor (opcional)',
                  hintText: 'Ex: Plano Diretor Norte',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (_manualAddress != null) ...[
                    TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop('auto'),
                      child: const Text('Usar GPS'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      key: const Key('locality_save_button'),
                      onPressed: () => Navigator.of(sheetContext).pop('save'),
                      child: const Text('Aplicar'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          ),
        );
      },
    );

    if (action == 'auto') {
      setState(() => _manualAddress = null);
    } else if (action == 'save') {
      final block = blockController.text.trim();
      final street = streetController.text.trim();
      final neighborhood = neighborhoodController.text.trim();

      if (block.isEmpty && street.isEmpty && neighborhood.isEmpty) {
        setState(() => _manualAddress = null);
      } else {
        setState(() {
          _manualAddress = _autoAddress.copyWith(
            block: block,
            street: street,
            neighborhood: neighborhood,
          );
        });
      }
    }

    blockController.dispose();
    streetController.dispose();
    neighborhoodController.dispose();
  }

  Future<void> _confirmClearTrack() async {
    if (!_requireMonitoringEnabled('limpar o caminho percorrido')) return;
    if (_trackPoints.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Limpar caminho percorrido?'),
          content: const Text(
            'Todo o trajeto salvo no SQLite será apagado. Os pins marcados continuarão salvos.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFD32F2F),
              ),
              child: const Text('Limpar'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    await _databaseService.clearTrackPoints();
    if (!mounted) return;

    setState(() {
      _trackPoints = [];
    });

    if (_currentPosition != null && _isTrackingPath) {
      await _recordTrackPointIfMoved(_currentPosition!);
    }

    _showSnackBar('Caminho limpo com sucesso.');
  }

  void _recenterOnUser() {
    setState(() {
      _followUser = true;
    });

    if (_currentPosition != null) {
      _updateCoordinateFields(_currentPosition!);
      _moveMapSafely(_currentPosition!, _defaultZoom);
    } else if (_isMonitoringEnabled) {
      _startLocationTracking();
    } else {
      _showSnackBar(
        'Monitoramento desligado. Ligue o interruptor para ativar o GPS.',
        isError: true,
      );
    }
  }

  void _togglePathTracking() {
    if (!_requireMonitoringEnabled('registrar o trajeto no mapa')) return;
    setState(() {
      _isTrackingPath = !_isTrackingPath;
      if (_locationStatus == LocationAccessStatus.ready) {
        _locationMessage = _isTrackingPath ? 'GPS ativo' : 'Trajeto pausado';
      }
    });

    if (_isTrackingPath && _currentPosition != null) {
      _recordTrackPointIfMoved(_currentPosition!);
    }
  }

  void _onMapLongPress(TapPosition tapPosition, LatLng point) {
    if (!_requireMonitoringEnabled('ajustar coordenadas para registro')) return;
    setState(() {
      _followUser = false;
    });
    _updateCoordinateFields(point);
    _resolveAddressForCoordinates(point);
    _showSnackBar('Coordenadas ajustadas pelo toque no mapa.');
  }

  void _showPinDetails(EstablishmentPin pin) {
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
                        size: 28,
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
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: pin.type.pinColor,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              pin.type.label,
                              style: TextStyle(
                                color: pin.type.foregroundColor,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (pin.address.displayAddress.isNotEmpty) ...[
                  Text(
                    'Endereço: ${pin.address.displayAddress}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  'Coordenadas: ${pin.latitude.toStringAsFixed(6)}, ${pin.longitude.toStringAsFixed(6)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.grey.shade800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Registrado em: ${_formatDateTime(pin.createdAt)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.grey.shade700,
                  ),
                ),
                if (pin.questionnaireAnswers.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 8),
                  Text(
                    'Respostas do questionário',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final answer in pin.questionnaireAnswers) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${answer.questionOrder}. ${answer.questionText}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: Colors.grey.shade700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            answer.answerText.isNotEmpty
                                ? answer.answerText
                                : 'Não respondida',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
                if (pin.notes.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 8),
                  Text(
                    'Notas do estabelecimento (${pin.notes.length})',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFFE65100),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final note in pin.notes) ...[
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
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
                                fontSize: 13,
                              ),
                            ),
                          Text(note.content, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _openPinNotes(pin);
                    },
                    icon: Icon(
                      pin.hasNotes
                          ? Icons.sticky_note_2
                          : Icons.note_add_outlined,
                      color: const Color(0xFFF57F17),
                    ),
                    label: Text(
                      pin.hasNotes
                          ? 'Ver / Editar notas (${pin.noteCount})'
                          : 'Adicionar nota ao estabelecimento',
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          setState(() => _followUser = false);
                          _moveMapSafely(pin.latLng, 17);
                        },
                        icon: const Icon(Icons.center_focus_strong),
                        label: const Text('Centralizar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          _deletePin(pin);
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFD32F2F),
                        ),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Remover'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? const Color(0xFFC62828) : null,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  double _calculateTotalTrailMeters() {
    if (_trackPoints.length < 2) return 0;
    double total = 0;
    for (var i = 1; i < _trackPoints.length; i++) {
      total += _distanceCalculator.as(
        LengthUnit.Meter,
        _trackPoints[i - 1].latLng,
        _trackPoints[i].latLng,
      );
    }
    return total;
  }

  String _formatDistance(double meters) {
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(2)} km';
    }
    return '${meters.toStringAsFixed(0)} m';
  }

  String _formatDateTime(DateTime dt) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    return '${twoDigits(dt.day)}/${twoDigits(dt.month)}/${dt.year} '
        '${twoDigits(dt.hour)}:${twoDigits(dt.minute)}';
  }

  int _countByType(EstablishmentType type) {
    return _pins.where((pin) => pin.type == type).length;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trailPoints = _trackPoints.map((point) => point.latLng).toList();
    final initialCenter =
        _currentPosition ??
        (trailPoints.isNotEmpty
            ? trailPoints.last
            : (_pins.isNotEmpty ? _pins.first.latLng : _defaultCenter));
    final visibleEnvs = _visibleEnvironments;
    final selectedEnvValue =
        _selectedEnvironment != null &&
            visibleEnvs.any((e) => e.name == _selectedEnvironment!.name)
        ? _selectedEnvironment!.name
        : null;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 14,
        title: const Row(
          children: [
            Icon(Icons.radar, size: 22),
            SizedBox(width: 8),
            Flexible(
              child: Text(
                'Radar Alimentar',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('open_notes_button'),
            tooltip: 'Bloco de Notas',
            icon: _notes.isEmpty
                ? const Icon(Icons.note_alt_outlined)
                : Badge.count(
                    count: _notes.length,
                    child: const Icon(Icons.note_alt_outlined),
                  ),
            onPressed: _openNotesScreen,
          ),
          IconButton(
            key: const Key('open_reports_button'),
            tooltip: 'Relatórios',
            icon: const Icon(Icons.assessment_outlined),
            onPressed: _openReports,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: _buildGpsStatusChip(),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
        children: [
          // Interruptor principal grande e sempre visível para ligar/desligar monitoramento e registros
          _buildMonitoringMasterSwitch(theme),

          // Top ~36% of remaining screen: Interactive OpenStreetMap
          Expanded(
            flex: 36,
            child: _buildMapSection(
              initialCenter: initialCenter,
              trailPoints: trailPoints,
            ),
          ),

          // Bottom ~64% of remaining screen: Locality + Coordinates + Automated Selects + Saved Pins
          Expanded(
            flex: 64,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 8,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_isMonitoringEnabled &&
                        _locationStatus != LocationAccessStatus.ready) ...[
                      _buildLocationWarningBanner(),
                      const SizedBox(height: 8),
                    ],

                    // Barra compacta de localidade atual (Quadra / Rua)
                    Opacity(
                      opacity: _isMonitoringEnabled ? 1.0 : 0.65,
                      child: _buildLocalityBar(theme),
                    ),
                    const SizedBox(height: 10),

                    // Coordenadas + Botão Pin
                    _buildCoordinatesAndAddRow(),
                    const SizedBox(height: 12),

                    // Select 1: Ambiente (carregado de assets/data/ambientes.json)
                    Opacity(
                      opacity: _isMonitoringEnabled ? 1.0 : 0.65,
                      child: _buildEnvironmentDropdown(
                        theme: theme,
                        environments: visibleEnvs,
                        selectedValue: selectedEnvValue,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Select 2: Tipo do ambiente (ajusta automaticamente ou filtra ambientes)
                    Opacity(
                      opacity: _isMonitoringEnabled ? 1.0 : 0.65,
                      child: _buildTypeDropdown(theme),
                    ),

                    if (_isFilteredByType && _selectedType != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.filter_list,
                            size: 14,
                            color: _selectedType!.pinColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Ambientes filtrados: ${_selectedType!.label} (${visibleEnvs.length})',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade700,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          TextButton(
                            key: const Key('clear_type_filter_button'),
                            onPressed: _clearTypeFilter,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            child: const Text(
                              'Ver todos',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),

                    // Resumo e lista de pins salvos
                    _buildSavedPinsSection(theme),
                  ],
                ),
              ),
            ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _buildMonitoringMasterSwitch(ThemeData theme) {
    final isOn = _isMonitoringEnabled;
    final accentColor = isOn
        ? const Color(0xFF1B5E20)
        : const Color(0xFFB71C1C);
    final bgColor = isOn
        ? const Color(0xFFE8F5E9)
        : const Color(0xFFFFEBEE);
    final borderColor = isOn
        ? const Color(0xFF66BB6A)
        : const Color(0xFFEF9A9A);

    return Material(
      color: bgColor,
      child: InkWell(
        key: const Key('monitoring_master_banner'),
        onTap: () => _setMonitoringEnabled(!isOn),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: borderColor, width: 1.5),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accentColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isOn ? Icons.sensors : Icons.sensors_off,
                  color: Colors.white,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isOn
                          ? 'Monitoramento LIGADO'
                          : 'Monitoramento DESLIGADO',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: accentColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isOn
                          ? 'GPS, trajeto e registros no mapa ativos'
                          : 'Ligue para registrar pins, questionários ou notas',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: accentColor.withValues(alpha: 0.88),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Transform.scale(
                scale: 1.35,
                child: Switch(
                  key: const Key('monitoring_master_switch'),
                  value: isOn,
                  onChanged: _setMonitoringEnabled,
                  activeThumbColor: Colors.white,
                  activeTrackColor: const Color(0xFF2E7D32),
                  inactiveThumbColor: Colors.white,
                  inactiveTrackColor: const Color(0xFFD32F2F),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalityBar(ThemeData theme) {
    final address = _activeAddress;
    final hasLocality = address.localityLabel.isNotEmpty;

    return InkWell(
      key: const Key('locality_bar'),
      borderRadius: BorderRadius.circular(10),
      onTap: _showLocalityEditor,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: theme.dividerColor.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.location_city_outlined,
              size: 16,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hasLocality
                    ? address.localityLabel
                    : 'Localidade não detectada (toque para definir quadra/rua)',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: hasLocality ? FontWeight.w600 : FontWeight.w400,
                  color: hasLocality
                      ? theme.colorScheme.onSurface
                      : Colors.grey.shade600,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_manualAddress != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Manual',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ],
            Icon(
              Icons.edit_outlined,
              size: 15,
              color: Colors.grey.shade600,
            ),
            const SizedBox(width: 6),
            InkWell(
              key: const Key('quick_locality_note_button'),
              borderRadius: BorderRadius.circular(8),
              onTap: _openQuickLocalityNote,
              child: Tooltip(
                message: 'Anotar sobre esta rua ou quadra',
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF8E1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFFFE082)),
                  ),
                  child: const Icon(
                    Icons.note_add_outlined,
                    size: 15,
                    color: Color(0xFFE65100),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEnvironmentDropdown({
    required ThemeData theme,
    required List<EnvironmentConfig> environments,
    required String? selectedValue,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: _isFilteredByType && _selectedType != null
            ? 'Ambiente (${_selectedType!.label})'
            : 'Ambiente',
        prefixIcon: const Icon(Icons.storefront_outlined),
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: const Key('category_dropdown'),
          value: selectedValue,
          isExpanded: true,
          hint: Text(
            environments.isEmpty
                ? 'Carregando ambientes...'
                : 'Selecione o ambiente',
            style: TextStyle(color: Colors.grey.shade600),
          ),
          items: environments.map((env) {
            return DropdownMenuItem<String>(
              value: env.name,
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: env.type.pinColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      env.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (env.hasQuestionnaire) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.assignment_outlined,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                ],
              ),
            );
          }).toList(),
          onChanged: _isMonitoringEnabled ? _onEnvironmentSelected : null,
        ),
      ),
    );
  }

  Widget _buildTypeDropdown(ThemeData theme) {
    return InputDecorator(
      decoration: const InputDecoration(
        labelText: 'Tipo do ambiente',
        prefixIcon: Icon(Icons.health_and_safety_outlined),
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<EstablishmentType?>(
          key: const Key('type_dropdown'),
          value: _selectedType,
          isExpanded: true,
          hint: Text(
            'Todos os tipos (ou filtre por tipo)',
            style: TextStyle(color: Colors.grey.shade600),
          ),
          items: [
            const DropdownMenuItem<EstablishmentType?>(
              value: null,
              child: Text('Todos os tipos'),
            ),
            ...EstablishmentType.values.map((type) {
              return DropdownMenuItem<EstablishmentType?>(
                value: type,
                child: Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: type.pinColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black26,
                          width: 0.8,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(type.label),
                  ],
                ),
              );
            }),
          ],
          onChanged: _isMonitoringEnabled ? _onTypeSelected : null,
        ),
      ),
    );
  }

  Widget _buildGpsStatusChip() {
    if (!_isMonitoringEnabled) {
      const Color offColor = Color(0xFFB71C1C);
      return ActionChip(
        avatar: const Icon(
          Icons.power_settings_new,
          size: 16,
          color: offColor,
        ),
        label: const Text(
          'Desligado',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: offColor,
          ),
        ),
        side: BorderSide(color: offColor.withValues(alpha: 0.45)),
        backgroundColor: offColor.withValues(alpha: 0.08),
        visualDensity: VisualDensity.compact,
        onPressed: () => _setMonitoringEnabled(true),
      );
    }

    final bool isReady = _locationStatus == LocationAccessStatus.ready;
    final Color color = isReady
        ? (_isTrackingPath ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00))
        : const Color(0xFFC62828);

    return ActionChip(
      avatar: Icon(
        isReady
            ? (_isTrackingPath ? Icons.gps_fixed : Icons.pause_circle)
            : Icons.gps_off,
        size: 16,
        color: color,
      ),
      label: Text(
        isReady ? (_isTrackingPath ? 'GPS ativo' : 'Pausado') : 'Sem GPS',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
      side: BorderSide(color: color.withValues(alpha: 0.4)),
      backgroundColor: color.withValues(alpha: 0.08),
      visualDensity: VisualDensity.compact,
      onPressed: () {
        if (isReady) {
          _recenterOnUser();
        } else {
          _startLocationTracking();
        }
      },
    );
  }

  Widget _buildMapSection({
    required LatLng initialCenter,
    required List<LatLng> trailPoints,
  }) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: initialCenter,
            initialZoom: _defaultZoom,
            onMapReady: () {
              _mapReady = true;
              if (_currentPosition != null) {
                _moveMapSafely(_currentPosition!, _defaultZoom);
              } else if (_trackPoints.isNotEmpty) {
                _moveMapSafely(_trackPoints.last.latLng, _defaultZoom);
              }
            },
            onPositionChanged: (camera, hasGesture) {
              if (hasGesture && _followUser) {
                setState(() {
                  _followUser = false;
                });
              }
            },
            onLongPress: _onMapLongPress,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.radaralimentar',
              tileProvider: widget.tileProvider,
            ),
            if (trailPoints.length >= 2)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: trailPoints,
                    strokeWidth: 5.0,
                    color: const Color(0xFF1565C0),
                    borderStrokeWidth: 2.5,
                    borderColor: Colors.white,
                  ),
                ],
              ),
            MarkerLayer(
              markers: _pins.map(_buildPinMarker).toList(),
            ),
            if (_currentPosition != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: _currentPosition!,
                    width: 34,
                    height: 34,
                    child: _buildCurrentLocationMarker(),
                  ),
                ],
              ),
          ],
        ),

        // Top-left Legend Overlay
        Positioned(
          top: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(20),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 4,
                  offset: Offset(0, 1),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildLegendDot(
                  EstablishmentType.saudavel.pinColor,
                  _countByType(EstablishmentType.saudavel),
                ),
                const SizedBox(width: 8),
                _buildLegendDot(
                  EstablishmentType.misto.pinColor,
                  _countByType(EstablishmentType.misto),
                ),
                const SizedBox(width: 8),
                _buildLegendDot(
                  EstablishmentType.naoSaudavel.pinColor,
                  _countByType(EstablishmentType.naoSaudavel),
                ),
              ],
            ),
          ),
        ),

        // Top-right monitoring OFF pill overlay
        if (!_isMonitoringEnabled)
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFB71C1C).withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(20),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline, size: 13, color: Colors.white),
                  SizedBox(width: 4),
                  Text(
                    'Registros bloqueados',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Bottom-left OpenStreetMap attribution
        Positioned(
          bottom: 6,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              '© OpenStreetMap',
              style: TextStyle(fontSize: 10, color: Colors.black87),
            ),
          ),
        ),

        // Bottom-right Interactive Map Controls
        Positioned(
          right: 10,
          bottom: 10,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_trackPoints.isNotEmpty) ...[
                _MapControlButton(
                  tooltip: 'Limpar caminho',
                  icon: Icons.cleaning_services_outlined,
                  iconColor: const Color(0xFFC62828),
                  onPressed: _confirmClearTrack,
                ),
                const SizedBox(height: 8),
              ],
              _MapControlButton(
                tooltip: _isTrackingPath
                    ? 'Pausar pintura do caminho'
                    : 'Retomar pintura do caminho',
                icon: _isTrackingPath ? Icons.route : Icons.pause,
                iconColor: _isTrackingPath
                    ? const Color(0xFF1565C0)
                    : Colors.grey.shade700,
                onPressed: _togglePathTracking,
              ),
              const SizedBox(height: 8),
              _MapControlButton(
                tooltip: 'Centralizar na minha localização',
                icon: _followUser ? Icons.gps_fixed : Icons.my_location,
                iconColor: _followUser
                    ? const Color(0xFF1565C0)
                    : Colors.black87,
                onPressed: _recenterOnUser,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Marker _buildPinMarker(EstablishmentPin pin) {
    return Marker(
      point: pin.latLng,
      width: 42,
      height: 42,
      alignment: Alignment.topCenter,
      child: GestureDetector(
        onTap: () => _showPinDetails(pin),
        child: Tooltip(
          message: '${pin.environmentName} (${pin.type.label})',
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(
                Icons.location_on,
                size: 42,
                color: Colors.black.withValues(alpha: 0.35),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Icon(
                  Icons.location_on,
                  size: 38,
                  color: pin.type.pinColor,
                ),
              ),
              Positioned(
                top: 9,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              if (pin.hasNotes)
                Positioned(
                  top: 2,
                  right: 3,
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
      ),
    );
  }

  Widget _buildCurrentLocationMarker() {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF1976D2).withValues(alpha: 0.22),
      ),
      alignment: Alignment.center,
      child: Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: const Color(0xFF1976D2),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: const [
            BoxShadow(
              color: Colors.black26,
              blurRadius: 4,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegendDot(Color color, int count) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black26, width: 0.8),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          '$count',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: Colors.black87,
          ),
        ),
      ],
    );
  }

  Widget _buildLocationWarningBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3E0),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFFCC80)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline,
            size: 18,
            color: Color(0xFFE65100),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _locationMessage,
              style: const TextStyle(fontSize: 12, color: Color(0xFFBF360C)),
            ),
          ),
          TextButton(
            onPressed: () {
              if (_locationStatus == LocationAccessStatus.serviceDisabled) {
                _locationService.openLocationSettings();
              } else if (_locationStatus ==
                  LocationAccessStatus.permissionDeniedForever) {
                _locationService.openAppSettings();
              } else {
                _startLocationTracking();
              }
            },
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('Ativar'),
          ),
        ],
      ),
    );
  }

  Widget _buildCoordinatesAndAddRow() {
    final activeType = _selectedEnvironment?.type ?? _selectedType;
    final buttonBg = _isMonitoringEnabled
        ? (activeType?.pinColor ?? const Color(0xFF2E7D32))
        : Colors.grey.shade500;
    final buttonFg = _isMonitoringEnabled
        ? (activeType?.foregroundColor ?? Colors.white)
        : Colors.white;
    final hasQuestionnaire = _selectedEnvironment?.hasQuestionnaire ?? false;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            key: const Key('latitude_field'),
            controller: _latController,
            enabled: _isMonitoringEnabled,
            keyboardType: const TextInputType.numberWithOptions(
              signed: true,
              decimal: true,
            ),
            style: const TextStyle(fontSize: 13.5),
            decoration: const InputDecoration(
              labelText: 'Latitude',
              hintText: '-10.184000',
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 14,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            key: const Key('longitude_field'),
            controller: _lngController,
            enabled: _isMonitoringEnabled,
            keyboardType: const TextInputType.numberWithOptions(
              signed: true,
              decimal: true,
            ),
            style: const TextStyle(fontSize: 13.5),
            decoration: const InputDecoration(
              labelText: 'Longitude',
              hintText: '-48.333600',
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 14,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          height: 48,
          child: FilledButton.icon(
            key: const Key('add_pin_button'),
            onPressed: _isSavingPin ? null : _addPin,
            style: FilledButton.styleFrom(
              backgroundColor: buttonBg,
              foregroundColor: buttonFg,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: _isSavingPin
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: buttonFg,
                    ),
                  )
                : Icon(
                    !_isMonitoringEnabled
                        ? Icons.lock_outline
                        : (hasQuestionnaire
                              ? Icons.assignment_add
                              : Icons.add_location_alt),
                    size: 20,
                  ),
            label: Text(
              _isMonitoringEnabled ? 'Pin' : 'Off',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSavedPinsSection(ThemeData theme) {
    final totalMeters = _calculateTotalTrailMeters();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Registros (${_pins.length})',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.route, size: 15, color: Color(0xFF1565C0)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Trajeto: ${_formatDistance(totalMeters)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: const Color(0xFF1565C0),
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_isLoadingData)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_pins.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: theme.dividerColor.withValues(alpha: 0.4),
              ),
            ),
            child: Text(
              'Nenhum registro salvo ainda. Selecione um ambiente (ou filtre pelo tipo) e toque em "Pin".',
              style: theme.textTheme.bodySmall?.copyWith(
                color: Colors.grey.shade700,
              ),
              textAlign: TextAlign.center,
            ),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _pins.length,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final pin = _pins[index];
              final locality = pin.address.localityLabel;
              final subtitleParts = <String>[
                pin.type.label,
                if (locality.isNotEmpty) locality,
                if (locality.isEmpty)
                  '${pin.latitude.toStringAsFixed(5)}, ${pin.longitude.toStringAsFixed(5)}',
              ];

              return Material(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _showPinDetails(pin),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: pin.type.badgeBackground,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.location_on,
                            color: pin.type.pinColor,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      pin.environmentName,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13.5,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (pin.hasQuestionnaire ||
                                      pin.questionnaireAnswers.isNotEmpty) ...[
                                    const SizedBox(width: 6),
                                    Icon(
                                      Icons.assignment_turned_in_outlined,
                                      size: 14,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ],
                                  if (pin.hasNotes) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFF8E1),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: const Color(0xFFFFCA28),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.sticky_note_2,
                                            size: 11,
                                            color: Color(0xFFF57F17),
                                          ),
                                          const SizedBox(width: 2),
                                          Text(
                                            '${pin.noteCount}',
                                            style: const TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFFE65100),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitleParts.join(' • '),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.grey.shade700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: Key('pin_note_button_${pin.id ?? index}'),
                          icon: Icon(
                            pin.hasNotes
                                ? Icons.sticky_note_2
                                : Icons.sticky_note_2_outlined,
                            size: 19,
                          ),
                          tooltip: pin.hasNotes
                              ? 'Notas do estabelecimento (${pin.noteCount})'
                              : 'Adicionar nota ao estabelecimento',
                          color: pin.hasNotes
                              ? const Color(0xFFF57F17)
                              : Colors.grey.shade600,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _openPinNotes(pin),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 19),
                          tooltip: 'Remover pin',
                          color: Colors.grey.shade600,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _deletePin(pin),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _MapControlButton extends StatelessWidget {
  const _MapControlButton({
    required this.tooltip,
    required this.icon,
    required this.iconColor,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 3,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, size: 20, color: iconColor),
          ),
        ),
      ),
    );
  }
}
