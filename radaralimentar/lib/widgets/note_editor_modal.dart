import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models/address_info.dart';
import '../models/establishment_pin.dart';
import '../models/field_note.dart';

Future<FieldNote?> showNoteEditorModal({
  required BuildContext context,
  FieldNote? existingNote,
  NoteScope? initialScope,
  EstablishmentPin? initialPin,
  AddressInfo initialAddress = AddressInfo.empty,
  LatLng? currentCoordinates,
  List<EstablishmentPin> availablePins = const [],
  List<String> knownBlocks = const [],
  List<String> knownStreets = const [],
  bool lockScope = false,
}) {
  return showModalBottomSheet<FieldNote>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (modalContext) {
      return _NoteEditorModalContent(
        existingNote: existingNote,
        initialScope: initialScope,
        initialPin: initialPin,
        initialAddress: initialAddress,
        currentCoordinates: currentCoordinates,
        availablePins: availablePins,
        knownBlocks: knownBlocks,
        knownStreets: knownStreets,
        lockScope: lockScope,
      );
    },
  );
}

class _NoteEditorModalContent extends StatefulWidget {
  const _NoteEditorModalContent({
    this.existingNote,
    this.initialScope,
    this.initialPin,
    required this.initialAddress,
    this.currentCoordinates,
    required this.availablePins,
    required this.knownBlocks,
    required this.knownStreets,
    required this.lockScope,
  });

  final FieldNote? existingNote;
  final NoteScope? initialScope;
  final EstablishmentPin? initialPin;
  final AddressInfo initialAddress;
  final LatLng? currentCoordinates;
  final List<EstablishmentPin> availablePins;
  final List<String> knownBlocks;
  final List<String> knownStreets;
  final bool lockScope;

  @override
  State<_NoteEditorModalContent> createState() =>
      _NoteEditorModalContentState();
}

class _NoteEditorModalContentState extends State<_NoteEditorModalContent> {
  late NoteScope _scope;
  EstablishmentPin? _selectedPin;

  late final TextEditingController _titleController;
  late final TextEditingController _contentController;
  late final TextEditingController _blockController;
  late final TextEditingController _streetController;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingNote;

    if (existing != null) {
      _scope = existing.scope;
    } else if (widget.initialScope != null) {
      _scope = widget.initialScope!;
    } else if (widget.initialPin != null) {
      _scope = NoteScope.establishment;
    } else {
      _scope = NoteScope.block;
    }

    if (widget.initialPin != null) {
      _selectedPin = widget.initialPin;
    } else if (existing?.pinId != null) {
      for (final p in widget.availablePins) {
        if (p.id == existing!.pinId) {
          _selectedPin = p;
          break;
        }
      }
    } else if (widget.availablePins.isNotEmpty) {
      _selectedPin = widget.availablePins.first;
    }

    final baseAddress = existing?.address ??
        widget.initialPin?.address ??
        widget.initialAddress;

    _titleController = TextEditingController(text: existing?.title ?? '');
    _contentController = TextEditingController(text: existing?.content ?? '');
    _blockController = TextEditingController(text: baseAddress.block);
    _streetController = TextEditingController(text: baseAddress.street);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    _blockController.dispose();
    _streetController.dispose();
    super.dispose();
  }

  List<EstablishmentPin> get _pinOptions {
    final list = <EstablishmentPin>[...widget.availablePins];
    if (_selectedPin != null &&
        !list.any((item) => item.id != null && item.id == _selectedPin!.id)) {
      list.insert(0, _selectedPin!);
    }
    return list;
  }

  void _save() {
    final content = _contentController.text.trim();
    if (content.isEmpty) {
      setState(() => _validationError = 'Escreva o conteúdo da nota.');
      return;
    }

    final now = DateTime.now();
    final existing = widget.existingNote;
    final title = _titleController.text.trim();

    if (_scope == NoteScope.establishment) {
      final pin = _selectedPin;
      if (pin == null && existing?.pinId == null) {
        setState(
          () => _validationError =
              'Selecione um estabelecimento salvo (ou mude para Rua/Quadra).',
        );
        return;
      }

      final resolvedAddress =
          pin?.address ?? existing?.address ?? widget.initialAddress;
      final note = FieldNote(
        id: existing?.id,
        scope: NoteScope.establishment,
        pinId: pin?.id ?? existing?.pinId,
        establishmentName:
            pin?.environmentName ?? existing?.establishmentName ?? '',
        address: resolvedAddress,
        title: title,
        content: content,
        latitude: pin?.latitude ??
            existing?.latitude ??
            widget.currentCoordinates?.latitude,
        longitude: pin?.longitude ??
            existing?.longitude ??
            widget.currentCoordinates?.longitude,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      );
      Navigator.of(context).pop(note);
      return;
    }

    if (_scope == NoteScope.street) {
      final street = _streetController.text.trim();
      final block = _blockController.text.trim();
      if (street.isEmpty) {
        setState(() => _validationError = 'Informe o nome da rua ou alameda.');
        return;
      }
      final base = existing?.address ?? widget.initialAddress;
      final address = base.copyWith(street: street, block: block);
      final note = FieldNote(
        id: existing?.id,
        scope: NoteScope.street,
        pinId: null,
        establishmentName: '',
        address: address,
        title: title,
        content: content,
        latitude: existing?.latitude ?? widget.currentCoordinates?.latitude,
        longitude: existing?.longitude ?? widget.currentCoordinates?.longitude,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      );
      Navigator.of(context).pop(note);
      return;
    }

    // NoteScope.block
    final block = _blockController.text.trim();
    if (block.isEmpty) {
      setState(() => _validationError = 'Informe o nome da quadra.');
      return;
    }
    final base = existing?.address ?? widget.initialAddress;
    final address = base.copyWith(block: block, street: '');
    final note = FieldNote(
      id: existing?.id,
      scope: NoteScope.block,
      pinId: null,
      establishmentName: '',
      address: address,
      title: title,
      content: content,
      latitude: existing?.latitude ?? widget.currentCoordinates?.latitude,
      longitude: existing?.longitude ?? widget.currentCoordinates?.longitude,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    Navigator.of(context).pop(note);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.88;
    final isEditing = widget.existingNote != null;
    final pinOptions = _pinOptions;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: SingleChildScrollView(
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
                      color: _scope.badgeBackground,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.sticky_note_2_outlined,
                      color: _scope.color,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isEditing ? 'Editar Nota' : 'Nova Nota de Campo',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Salve observações por estabelecimento, rua ou quadra',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Seletor de escopo
              if (!widget.lockScope) ...[
                SegmentedButton<NoteScope>(
                  key: const Key('note_scope_selector'),
                  segments: const [
                    ButtonSegment<NoteScope>(
                      value: NoteScope.establishment,
                      icon: Icon(Icons.storefront_outlined, size: 16),
                      label: Text('Estab.'),
                    ),
                    ButtonSegment<NoteScope>(
                      value: NoteScope.street,
                      icon: Icon(Icons.signpost_outlined, size: 16),
                      label: Text('Rua'),
                    ),
                    ButtonSegment<NoteScope>(
                      value: NoteScope.block,
                      icon: Icon(Icons.grid_view_outlined, size: 16),
                      label: Text('Quadra'),
                    ),
                  ],
                  selected: {_scope},
                  onSelectionChanged: (selection) {
                    setState(() {
                      _scope = selection.first;
                      _validationError = null;
                    });
                  },
                ),
                const SizedBox(height: 14),
              ],

              // Campos específicos do alvo da nota
              if (_scope == NoteScope.establishment) ...[
                if (pinOptions.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF3E0),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFFCC80)),
                    ),
                    child: const Text(
                      'Nenhum estabelecimento registrado ainda. Salve um pin primeiro ou escolha "Rua" ou "Quadra".',
                      style: TextStyle(fontSize: 12.5, color: Color(0xFFBF360C)),
                    ),
                  )
                else if (widget.lockScope && _selectedPin != null)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _selectedPin!.type.badgeBackground,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _selectedPin!.type.pinColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.location_on,
                          color: _selectedPin!.type.pinColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _selectedPin!.environmentName,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                              if (_selectedPin!.address.localityLabel.isNotEmpty)
                                Text(
                                  _selectedPin!.address.localityLabel,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  DropdownButtonFormField<int>(
                    key: const Key('note_pin_dropdown'),
                    initialValue: _selectedPin?.id,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Estabelecimento',
                      prefixIcon: Icon(Icons.storefront_outlined, size: 20),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: pinOptions
                        .where((pin) => pin.id != null)
                        .map(
                          (pin) => DropdownMenuItem<int>(
                            value: pin.id,
                            child: Row(
                              children: [
                                Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: pin.type.pinColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    pin.address.localityLabel.isNotEmpty
                                        ? '${pin.environmentName} (${pin.address.localityLabel})'
                                        : pin.environmentName,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (selectedId) {
                      setState(() {
                        _selectedPin = pinOptions.firstWhere(
                          (pin) => pin.id == selectedId,
                          orElse: () => pinOptions.first,
                        );
                        _validationError = null;
                      });
                    },
                  ),
              ] else if (_scope == NoteScope.street) ...[
                TextField(
                  key: const Key('note_street_field'),
                  controller: _streetController,
                  onChanged: (_) {
                    if (_validationError != null) {
                      setState(() => _validationError = null);
                    }
                  },
                  decoration: const InputDecoration(
                    labelText: 'Rua / Alameda *',
                    hintText: 'Ex: Alameda 9',
                    prefixIcon: Icon(Icons.signpost_outlined, size: 20),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (widget.knownStreets.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final street in widget.knownStreets.take(8)) ...[
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ActionChip(
                              label: Text(
                                street,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                setState(() {
                                  _streetController.text = street;
                                  _validationError = null;
                                });
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const Key('note_street_block_field'),
                  controller: _blockController,
                  decoration: const InputDecoration(
                    labelText: 'Quadra (contexto opcional)',
                    hintText: 'Ex: Quadra 403 Norte',
                    prefixIcon: Icon(Icons.grid_view_outlined, size: 20),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ] else ...[
                TextField(
                  key: const Key('note_block_field'),
                  controller: _blockController,
                  onChanged: (_) {
                    if (_validationError != null) {
                      setState(() => _validationError = null);
                    }
                  },
                  decoration: const InputDecoration(
                    labelText: 'Quadra *',
                    hintText: 'Ex: Quadra 403 Norte',
                    prefixIcon: Icon(Icons.grid_view_outlined, size: 20),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (widget.knownBlocks.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final block in widget.knownBlocks.take(8)) ...[
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ActionChip(
                              label: Text(
                                block,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                setState(() {
                                  _blockController.text = block;
                                  _validationError = null;
                                });
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],

              const SizedBox(height: 12),
              TextField(
                key: const Key('note_title_field'),
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Título da nota (opcional)',
                  hintText: 'Ex: Movimento escolar, acesso, preços...',
                  prefixIcon: Icon(Icons.title, size: 20),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('note_content_field'),
                controller: _contentController,
                minLines: 4,
                maxLines: 8,
                onChanged: (_) {
                  if (_validationError != null) {
                    setState(() => _validationError = null);
                  }
                },
                decoration: const InputDecoration(
                  labelText: 'Anotação de pesquisa *',
                  hintText:
                      'Descreva observações de campo, contexto territorial, horário, fluxo de pessoas, oferta alimentar...',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),

              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEBEE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFEF9A9A)),
                  ),
                  child: Text(
                    _validationError!,
                    style: const TextStyle(
                      color: Color(0xFFB71C1C),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      key: const Key('note_save_button'),
                      onPressed: _save,
                      style: FilledButton.styleFrom(
                        backgroundColor: _scope.color,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: Text(
                        isEditing ? 'Atualizar nota' : 'Salvar nota',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}
