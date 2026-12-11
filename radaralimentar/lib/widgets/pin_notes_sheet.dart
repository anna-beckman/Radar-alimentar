import 'package:flutter/material.dart';

import '../models/establishment_pin.dart';
import '../models/field_note.dart';
import '../services/database_service.dart';
import 'note_editor_modal.dart';

/// Exibe e gerencia todas as notas vinculadas a um estabelecimento específico.
/// Retorna `true` se alguma nota foi criada, editada ou removida.
Future<bool> showPinNotesSheet({
  required BuildContext context,
  required DatabaseService databaseService,
  required EstablishmentPin pin,
  bool isMonitoringEnabled = true,
}) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) {
      return _PinNotesSheetContent(
        databaseService: databaseService,
        pin: pin,
        isMonitoringEnabled: isMonitoringEnabled,
      );
    },
  );
  return changed == true;
}

class _PinNotesSheetContent extends StatefulWidget {
  const _PinNotesSheetContent({
    required this.databaseService,
    required this.pin,
    required this.isMonitoringEnabled,
  });

  final DatabaseService databaseService;
  final EstablishmentPin pin;
  final bool isMonitoringEnabled;

  @override
  State<_PinNotesSheetContent> createState() => _PinNotesSheetContentState();
}

class _PinNotesSheetContentState extends State<_PinNotesSheetContent> {
  List<FieldNote> _notes = [];
  bool _isLoading = true;
  bool _hasChanges = false;

  @override
  void initState() {
    super.initState();
    _loadNotes();
  }

  Future<void> _loadNotes() async {
    if (widget.pin.id == null) {
      setState(() {
        _notes = widget.pin.notes;
        _isLoading = false;
      });
      return;
    }
    final notes = await widget.databaseService.getNotes(
      pinId: widget.pin.id,
      scope: NoteScope.establishment,
    );
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _isLoading = false;
    });
  }

  Future<void> _createOrEditNote({FieldNote? existing}) async {
    if (!widget.isMonitoringEnabled) return;
    final result = await showNoteEditorModal(
      context: context,
      existingNote: existing,
      initialScope: NoteScope.establishment,
      initialPin: widget.pin,
      initialAddress: widget.pin.address,
      availablePins: [widget.pin],
      lockScope: true,
    );
    if (result == null) return;

    if (existing?.id != null) {
      await widget.databaseService.updateNote(result);
    } else {
      await widget.databaseService.insertNote(result);
    }
    _hasChanges = true;
    await _loadNotes();
  }

  Future<void> _deleteNote(FieldNote note) async {
    if (!widget.isMonitoringEnabled) return;
    if (note.id == null) return;
    await widget.databaseService.deleteNote(note.id!);
    _hasChanges = true;
    await _loadNotes();
  }

  String _formatDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}/${two(dt.month)}/${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_hasChanges);
        }
      },
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF8E1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.sticky_note_2,
                      color: Color(0xFFF57F17),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Notas: ${widget.pin.environmentName}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (widget.pin.address.localityLabel.isNotEmpty)
                          Text(
                            widget.pin.address.localityLabel,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: Colors.grey.shade700,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Fechar',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(_hasChanges),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_notes.isEmpty)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: theme.dividerColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.note_add_outlined,
                        size: 32,
                        color: Colors.grey.shade500,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Nenhuma nota salva para este estabelecimento ainda.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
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
                          color: const Color(0xFFFFFDF5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(0xFFFFE082),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    note.title.isNotEmpty
                                        ? note.title
                                        : 'Nota #${index + 1}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                                if (widget.isMonitoringEnabled) ...[
                                  IconButton(
                                    tooltip: 'Editar nota',
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 18,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        _createOrEditNote(existing: note),
                                  ),
                                  IconButton(
                                    tooltip: 'Excluir nota',
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      size: 18,
                                    ),
                                    color: Colors.red.shade700,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => _deleteNote(note),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              note.content,
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Atualizada em ${_formatDateTime(note.updatedAt)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              if (!widget.isMonitoringEnabled) ...[
                const SizedBox(height: 10),
                Text(
                  'Monitoramento desligado. Ligue o interruptor na tela inicial para adicionar ou editar notas.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.red.shade800,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              FilledButton.icon(
                key: const Key('pin_sheet_add_note_button'),
                onPressed: widget.isMonitoringEnabled
                    ? () => _createOrEditNote()
                    : null,
                icon: Icon(
                  widget.isMonitoringEnabled
                      ? Icons.add_comment_outlined
                      : Icons.lock_outline,
                  size: 18,
                ),
                label: Text(
                  widget.isMonitoringEnabled
                      ? 'Nova nota para este estabelecimento'
                      : 'Ligue o monitoramento para adicionar notas',
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}
