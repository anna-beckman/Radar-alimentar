import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../models/address_info.dart';
import '../models/environment_config.dart';
import '../models/establishment_pin.dart';

class QuestionnaireModalResult {
  const QuestionnaireModalResult({
    required this.answers,
    required this.address,
  });

  final List<QuestionnaireAnswer> answers;
  final AddressInfo address;
}

Future<QuestionnaireModalResult?> showQuestionnaireModal({
  required BuildContext context,
  required QuestionnaireConfig questionnaire,
  required EstablishmentType type,
  required LatLng coordinates,
  required AddressInfo initialAddress,
}) {
  return showModalBottomSheet<QuestionnaireModalResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (modalContext) {
      return _QuestionnaireModalContent(
        questionnaire: questionnaire,
        type: type,
        coordinates: coordinates,
        initialAddress: initialAddress,
      );
    },
  );
}

class _QuestionnaireModalContent extends StatefulWidget {
  const _QuestionnaireModalContent({
    required this.questionnaire,
    required this.type,
    required this.coordinates,
    required this.initialAddress,
  });

  final QuestionnaireConfig questionnaire;
  final EstablishmentType type;
  final LatLng coordinates;
  final AddressInfo initialAddress;

  @override
  State<_QuestionnaireModalContent> createState() =>
      _QuestionnaireModalContentState();
}

class _QuestionnaireModalContentState
    extends State<_QuestionnaireModalContent> {
  final Map<String, String> _selectedChoiceAnswers = {};
  final Map<String, TextEditingController> _textControllers = {};

  late final TextEditingController _blockController;
  late final TextEditingController _streetController;
  bool _editingAddress = false;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _blockController = TextEditingController(text: widget.initialAddress.block);
    _streetController = TextEditingController(
      text: widget.initialAddress.street,
    );

    for (final question in widget.questionnaire.questions) {
      if (question.type == QuestionType.texto) {
        _textControllers[question.id] = TextEditingController();
      }
    }
  }

  @override
  void dispose() {
    _blockController.dispose();
    _streetController.dispose();
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  AddressInfo _buildUpdatedAddress() {
    final block = _blockController.text.trim();
    final street = _streetController.text.trim();
    if (block == widget.initialAddress.block &&
        street == widget.initialAddress.street) {
      return widget.initialAddress;
    }
    return widget.initialAddress.copyWith(
      block: block,
      street: street,
    );
  }

  void _submit() {
    final missingRequired = <String>[];
    final answers = <QuestionnaireAnswer>[];

    for (var i = 0; i < widget.questionnaire.questions.length; i++) {
      final q = widget.questionnaire.questions[i];
      final answerText = q.type == QuestionType.texto
          ? (_textControllers[q.id]?.text.trim() ?? '')
          : (_selectedChoiceAnswers[q.id]?.trim() ?? '');

      if (q.required && answerText.isEmpty) {
        missingRequired.add(q.prompt);
      }

      answers.add(
        QuestionnaireAnswer(
          questionOrder: i + 1,
          questionId: q.id,
          questionText: q.prompt,
          questionType: q.type,
          answerText: answerText,
        ),
      );
    }

    if (missingRequired.isNotEmpty) {
      setState(() {
        _validationError =
            'Responda ${missingRequired.length == 1 ? 'a pergunta obrigatória' : 'as perguntas obrigatórias'} marcada(s) com *.';
      });
      return;
    }

    Navigator.of(context).pop(
      QuestionnaireModalResult(
        answers: answers,
        address: _buildUpdatedAddress(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.88;
    final currentAddress = _buildUpdatedAddress();

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header minimalista
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: widget.type.pinColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.questionnaire.environmentName,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: widget.type.pinColor,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          widget.type.label,
                          style: TextStyle(
                            color: widget.type.foregroundColor,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Endereço + coordenadas resumidos com edição rápida
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      setState(() {
                        _editingAddress = !_editingAddress;
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: theme.dividerColor.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.place_outlined,
                            size: 16,
                            color: Colors.grey.shade700,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              currentAddress.localityLabel.isNotEmpty
                                  ? currentAddress.localityLabel
                                  : '${widget.coordinates.latitude.toStringAsFixed(5)}, ${widget.coordinates.longitude.toStringAsFixed(5)}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.grey.shade800,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            _editingAddress ? 'Fechar' : 'Editar',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_editingAddress) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('modal_block_field'),
                            controller: _blockController,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Quadra',
                              hintText: 'Ex: Quadra 403 Norte',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            key: const Key('modal_street_field'),
                            controller: _streetController,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Rua / Alameda',
                              hintText: 'Ex: Alameda 9',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            const Divider(height: 1),

            // Lista de perguntas do questionário
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_validationError != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFEBEE),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFFEF9A9A),
                          ),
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
                    for (
                      var i = 0;
                      i < widget.questionnaire.questions.length;
                      i++
                    ) ...[
                      _buildQuestionBlock(
                        theme: theme,
                        index: i,
                        question: widget.questionnaire.questions[i],
                      ),
                      if (i < widget.questionnaire.questions.length - 1)
                        const SizedBox(height: 18),
                    ],
                  ],
                ),
              ),
            ),

            const Divider(height: 1),

            // Rodapé com ações minimalistas
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('questionnaire_cancel_button'),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      key: const Key('questionnaire_save_button'),
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: widget.type.pinColor,
                        foregroundColor: widget.type.foregroundColor,
                      ),
                      icon: const Icon(Icons.check, size: 18),
                      label: const Text(
                        'Salvar',
                        style: TextStyle(fontWeight: FontWeight.w700),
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

  Widget _buildQuestionBlock({
    required ThemeData theme,
    required int index,
    required QuestionnaireQuestion question,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RichText(
          text: TextSpan(
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
            children: [
              TextSpan(text: '${index + 1}. ${question.prompt}'),
              if (question.required)
                const TextSpan(
                  text: ' *',
                  style: TextStyle(color: Color(0xFFD32F2F)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (question.type == QuestionType.simNao)
          _buildYesNoField(theme, question)
        else if (question.type == QuestionType.multiplaEscolha)
          _buildMultipleChoiceField(theme, question)
        else
          _buildTextField(question),
      ],
    );
  }

  Widget _buildYesNoField(ThemeData theme, QuestionnaireQuestion question) {
    final options = question.effectiveOptions;
    final selected = _selectedChoiceAnswers[question.id];

    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: _MinimalChoiceTile(
              key: Key('q_${question.id}_opt_$i'),
              label: options[i],
              selected: selected == options[i],
              accentColor: theme.colorScheme.primary,
              centered: true,
              onTap: () {
                setState(() {
                  _selectedChoiceAnswers[question.id] = options[i];
                  _validationError = null;
                });
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildMultipleChoiceField(
    ThemeData theme,
    QuestionnaireQuestion question,
  ) {
    final options = question.effectiveOptions;
    final selected = _selectedChoiceAnswers[question.id];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _MinimalChoiceTile(
            key: Key('q_${question.id}_opt_$i'),
            label: options[i],
            selected: selected == options[i],
            accentColor: theme.colorScheme.primary,
            onTap: () {
              setState(() {
                _selectedChoiceAnswers[question.id] = options[i];
                _validationError = null;
              });
            },
          ),
        ],
      ],
    );
  }

  Widget _buildTextField(QuestionnaireQuestion question) {
    return TextField(
      key: Key('q_${question.id}_text'),
      controller: _textControllers[question.id],
      minLines: 1,
      maxLines: 3,
      onChanged: (_) {
        if (_validationError != null) {
          setState(() => _validationError = null);
        }
      },
      decoration: InputDecoration(
        hintText: question.placeholder.isNotEmpty
            ? question.placeholder
            : 'Digite sua resposta...',
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
      ),
    );
  }
}

class _MinimalChoiceTile extends StatelessWidget {
  const _MinimalChoiceTile({
    super.key,
    required this.label,
    required this.selected,
    required this.accentColor,
    required this.onTap,
    this.centered = false,
  });

  final String label;
  final bool selected;
  final Color accentColor;
  final VoidCallback onTap;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Material(
      color: selected
          ? accentColor.withValues(alpha: 0.12)
          : theme.colorScheme.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? accentColor
                  : theme.dividerColor.withValues(alpha: 0.5),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: centered
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              Icon(
                selected ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 18,
                color: selected ? accentColor : Colors.grey.shade500,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected
                        ? accentColor
                        : theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
