import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models/address_info.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../models/track_point.dart';
import '../services/database_service.dart';
import '../widgets/note_editor_modal.dart';

class NotesScreen extends StatefulWidget {
  const NotesScreen({
    super.key,
    required this.databaseService,
    this.initialAddress = AddressInfo.empty,
    this.currentCoordinates,
    this.initialScopeFilter,
    this.isMonitoringEnabled = true,
  });

  final DatabaseService databaseService;
  final AddressInfo initialAddress;
  final LatLng? currentCoordinates;
  final NoteScope? initialScopeFilter;
  final bool isMonitoringEnabled;

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final TextEditingController _searchController = TextEditingController();

  bool _isLoading = true;
  NoteScope? _scopeFilter;
  String _searchQuery = '';

  List<FieldNote> _notes = [];
  List<EstablishmentPin> _pins = [];
  List<TrackPoint> _trackPoints = [];

  @override
  void initState() {
    super.initState();
    _scopeFilter = widget.initialScopeFilter;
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
        widget.databaseService.getNotes(),
        widget.databaseService.getPins(),
        widget.databaseService.getTrackPoints(),
      ]);
      if (!mounted) return;
      setState(() {
        _notes = results[0] as List<FieldNote>;
        _pins = results[1] as List<EstablishmentPin>;
        _trackPoints = results[2] as List<TrackPoint>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao carregar bloco de notas: $e')),
      );
    }
  }

  List<String> get _knownBlocks {
    final set = <String>{};
    if (widget.initialAddress.block.trim().isNotEmpty) {
      set.add(widget.initialAddress.block.trim());
    }
    for (final pin in _pins) {
      if (pin.address.block.trim().isNotEmpty) set.add(pin.address.block.trim());
    }
    for (final pt in _trackPoints) {
      if (pt.address.block.trim().isNotEmpty) set.add(pt.address.block.trim());
    }
    for (final n in _notes) {
      if (n.address.block.trim().isNotEmpty) set.add(n.address.block.trim());
    }
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<String> get _knownStreets {
    final set = <String>{};
    if (widget.initialAddress.street.trim().isNotEmpty) {
      set.add(widget.initialAddress.street.trim());
    }
    for (final pin in _pins) {
      if (pin.address.street.trim().isNotEmpty) {
        set.add(pin.address.street.trim());
      }
    }
    for (final pt in _trackPoints) {
      if (pt.address.street.trim().isNotEmpty) {
        set.add(pt.address.street.trim());
      }
    }
    for (final n in _notes) {
      if (n.address.street.trim().isNotEmpty) set.add(n.address.street.trim());
    }
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<FieldNote> get _filteredNotes {
    return _notes.where((note) {
      if (_scopeFilter != null && note.scope != _scopeFilter) return false;
      if (_searchQuery.trim().isNotEmpty && !note.matchesQuery(_searchQuery)) {
        return false;
      }
      return true;
    }).toList();
  }

  bool _requireMonitoringEnabled(String action) {
    if (widget.isMonitoringEnabled) return true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Monitoramento desligado. Ligue o interruptor na tela inicial para $action.',
          ),
          backgroundColor: const Color(0xFFB71C1C),
          behavior: SnackBarBehavior.floating,
        ),
      );
    return false;
  }

  Future<void> _openEditor({FieldNote? existing}) async {
    if (!_requireMonitoringEnabled(
      existing != null ? 'editar notas' : 'adicionar notas',
    )) {
      return;
    }
    final result = await showNoteEditorModal(
      context: context,
      existingNote: existing,
      initialScope: existing?.scope ?? _scopeFilter ?? NoteScope.block,
      initialAddress: widget.initialAddress,
      currentCoordinates: widget.currentCoordinates,
      availablePins: _pins,
      knownBlocks: _knownBlocks,
      knownStreets: _knownStreets,
    );
    if (result == null) return;

    if (existing?.id != null) {
      await widget.databaseService.updateNote(result);
    } else {
      await widget.databaseService.insertNote(result);
    }
    await _loadData();
  }

  Future<void> _deleteNote(FieldNote note) async {
    if (!_requireMonitoringEnabled('excluir notas')) return;
    if (note.id == null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Excluir nota?'),
        content: const Text('Esta anotação será removida permanentemente.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD32F2F),
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await widget.databaseService.deleteNote(note.id!);
    await _loadData();
  }

  String _formatDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}/${two(dt.month)}/${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  int _countByScope(NoteScope scope) =>
      _notes.where((n) => n.scope == scope).length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notes = _filteredNotes;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Bloco de Notas',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Atualizar',
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add_note_fab'),
        onPressed: () => _openEditor(),
        backgroundColor: widget.isMonitoringEnabled
            ? null
            : Colors.grey.shade400,
        foregroundColor: widget.isMonitoringEnabled ? null : Colors.white,
        icon: Icon(
          widget.isMonitoringEnabled
              ? Icons.note_add_outlined
              : Icons.lock_outline,
        ),
        label: Text(
          widget.isMonitoringEnabled ? 'Nova nota' : 'Monitoramento desligado',
        ),
      ),
      body: SafeArea(
        top: false,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                children: [
                  if (!widget.isMonitoringEnabled) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEBEE),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFEF9A9A)),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.sensors_off,
                            size: 18,
                            color: Color(0xFFB71C1C),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Monitoramento desligado. Ligue o interruptor na tela inicial para criar, editar ou excluir notas.',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFFB71C1C),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  TextField(
                    key: const Key('notes_search_field'),
                    controller: _searchController,
                    onChanged: (value) => setState(() => _searchQuery = value),
                    decoration: InputDecoration(
                      hintText:
                          'Buscar por texto, estabelecimento, rua ou quadra...',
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
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text('Todas (${_notes.length})'),
                          selected: _scopeFilter == null,
                          onSelected: (_) => setState(() => _scopeFilter = null),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 6),
                        for (final scope in NoteScope.values) ...[
                          ChoiceChip(
                            key: Key('notes_filter_${scope.dbValue}'),
                            avatar: Icon(
                              scope.icon,
                              size: 16,
                              color: scope.color,
                            ),
                            label: Text(
                              '${scope.label} (${_countByScope(scope)})',
                            ),
                            selected: _scopeFilter == scope,
                            onSelected: (selected) {
                              setState(() {
                                _scopeFilter = selected ? scope : null;
                              });
                            },
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (notes.isEmpty)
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
                            Icons.sticky_note_2_outlined,
                            size: 40,
                            color: Colors.grey.shade500,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _notes.isEmpty
                                ? 'Nenhuma nota registrada ainda.\nToque em "Nova nota" para anotar por estabelecimento, rua ou quadra.'
                                : 'Nenhuma nota corresponde ao filtro aplicado.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    for (var i = 0; i < notes.length; i++) ...[
                      _buildNoteCard(theme, notes[i]),
                      if (i < notes.length - 1) const SizedBox(height: 10),
                    ],
                ],
              ),
            ),
      ),
    );
  }

  Widget _buildNoteCard(ThemeData theme, FieldNote note) {
    final locationCtx = note.contextLocationLabel;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: note.scope.color.withValues(alpha: 0.35)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _openEditor(existing: note),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: note.scope.badgeBackground,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          note.scope.icon,
                          size: 14,
                          color: note.scope.color,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          note.scope.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: note.scope.color,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          note.targetLabel,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (locationCtx.isNotEmpty)
                          Text(
                            locationCtx,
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
                    tooltip: 'Editar',
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _openEditor(existing: note),
                  ),
                  IconButton(
                    tooltip: 'Excluir',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    color: Colors.red.shade700,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _deleteNote(note),
                  ),
                ],
              ),
              if (note.title.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  note.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                note.content,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.35),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.schedule,
                    size: 13,
                    color: Colors.grey.shade600,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _formatDateTime(note.updatedAt),
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey.shade600,
                    ),
                  ),
                  if (note.latitude != null && note.longitude != null) ...[
                    const Spacer(),
                    Text(
                      '${note.latitude!.toStringAsFixed(5)}, ${note.longitude!.toStringAsFixed(5)}',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: Colors.grey.shade500,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
