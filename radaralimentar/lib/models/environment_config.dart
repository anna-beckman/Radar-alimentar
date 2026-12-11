import 'address_info.dart';
import 'establishment_pin.dart';

/// Item compilado do JSON de relação de ambientes:
/// `[Nome Ambiente : tipo - (bool) questionario]`
class EnvironmentConfig {
  const EnvironmentConfig({
    required this.name,
    required this.type,
    required this.hasQuestionnaire,
  });

  final String name;
  final EstablishmentType type;
  final bool hasQuestionnaire;

  factory EnvironmentConfig.fromJson(Map<String, dynamic> json) {
    final name =
        ((json['nome'] ?? json['ambiente'] ?? json['nome_ambiente'] ?? '')
                as String)
            .trim();
    final typeRaw = (json['tipo'] ?? json['type'] ?? 'misto').toString();
    final hasQuestionnaireRaw =
        json['questionario'] ?? json['hasQuestionnaire'] ?? false;

    return EnvironmentConfig(
      name: name,
      type: EstablishmentType.fromDbValue(typeRaw),
      hasQuestionnaire: hasQuestionnaireRaw == true ||
          hasQuestionnaireRaw == 1 ||
          hasQuestionnaireRaw.toString().toLowerCase() == 'true',
    );
  }

  Map<String, Object?> toJson() {
    return {
      'nome': name,
      'tipo': type.dbValue,
      'questionario': hasQuestionnaire,
    };
  }
}

enum QuestionType {
  simNao(dbValue: 'sim_nao', label: 'Sim / Não'),
  multiplaEscolha(dbValue: 'multipla_escolha', label: 'Múltipla escolha'),
  texto(dbValue: 'texto', label: 'Texto');

  const QuestionType({
    required this.dbValue,
    required this.label,
  });

  final String dbValue;
  final String label;

  static QuestionType fromString(String value) {
    final normalized = AddressInfo.normalizeForSearch(
      value,
    ).replaceAll(' ', '_').replaceAll('-', '_').replaceAll('/', '_');

    switch (normalized) {
      case 'sim_nao':
      case 'simnao':
      case 'boolean':
      case 'bool':
        return QuestionType.simNao;
      case 'multipla_escolha':
      case 'multiplaescolha':
      case 'escolha':
      case 'choice':
      case 'multiple_choice':
        return QuestionType.multiplaEscolha;
      case 'texto':
      case 'text':
      case 'aberta':
      default:
        return QuestionType.texto;
    }
  }
}

class QuestionnaireQuestion {
  const QuestionnaireQuestion({
    required this.id,
    required this.prompt,
    required this.type,
    this.options = const [],
    this.placeholder = '',
    this.required = false,
  });

  final String id;
  final String prompt;
  final QuestionType type;
  final List<String> options;
  final String placeholder;
  final bool required;

  List<String> get effectiveOptions {
    if (options.isNotEmpty) return options;
    if (type == QuestionType.simNao) {
      return const ['Sim', 'Não'];
    }
    return const [];
  }

  factory QuestionnaireQuestion.fromJson(
    Map<String, dynamic> json, {
    int fallbackIndex = 0,
  }) {
    final type = QuestionType.fromString(
      (json['tipo'] ?? json['type'] ?? 'texto').toString(),
    );
    final rawOptions = (json['opcoes'] ?? json['respostas'] ?? json['options']);
    final parsedOptions = rawOptions is List
        ? rawOptions.map((item) => item.toString().trim()).where((s) => s.isNotEmpty).toList()
        : <String>[];

    final effectiveOptions = parsedOptions.isNotEmpty
        ? parsedOptions
        : (type == QuestionType.simNao ? const ['Sim', 'Não'] : const <String>[]);

    final prompt =
        ((json['pergunta'] ?? json['titulo'] ?? json['question'] ?? '')
                as String)
            .trim();
    final id = ((json['id'] as String?)?.trim().isNotEmpty ?? false)
        ? (json['id'] as String).trim()
        : 'q_${fallbackIndex + 1}';

    return QuestionnaireQuestion(
      id: id,
      prompt: prompt,
      type: type,
      options: effectiveOptions,
      placeholder: ((json['placeholder'] ?? '') as String).trim(),
      required: json['obrigatoria'] == true || json['required'] == true,
    );
  }
}

class QuestionnaireConfig {
  const QuestionnaireConfig({
    required this.environmentName,
    required this.type,
    required this.questions,
  });

  final String environmentName;
  final EstablishmentType type;
  final List<QuestionnaireQuestion> questions;

  factory QuestionnaireConfig.fromJson(Map<String, dynamic> json) {
    final envName =
        ((json['ambiente'] ?? json['nome_ambiente'] ?? json['nome'] ?? '')
                as String)
            .trim();
    final typeRaw = (json['tipo'] ?? json['type'] ?? 'misto').toString();
    final rawQuestions =
        (json['perguntas'] ?? json['questions'] ?? const <dynamic>[])
            as List<dynamic>;

    final questions = <QuestionnaireQuestion>[];
    for (var i = 0; i < rawQuestions.length; i++) {
      final item = rawQuestions[i];
      if (item is Map<String, dynamic>) {
        questions.add(
          QuestionnaireQuestion.fromJson(item, fallbackIndex: i),
        );
      }
    }

    return QuestionnaireConfig(
      environmentName: envName,
      type: EstablishmentType.fromDbValue(typeRaw),
      questions: questions,
    );
  }
}

class QuestionnaireAnswer {
  const QuestionnaireAnswer({
    required this.questionOrder,
    required this.questionId,
    required this.questionText,
    required this.questionType,
    required this.answerText,
  });

  final int questionOrder;
  final String questionId;
  final String questionText;
  final QuestionType questionType;
  final String answerText;

  Map<String, Object?> toJson() {
    return {
      'ordem': questionOrder,
      'pergunta_id': questionId,
      'pergunta': questionText,
      'tipo_pergunta': questionType.dbValue,
      'resposta': answerText,
    };
  }

  Map<String, Object?> toDbMap({
    required int submissionId,
    required int pinId,
  }) {
    return {
      'submission_id': submissionId,
      'pin_id': pinId,
      'question_order': questionOrder,
      'question_id': questionId,
      'question_text': questionText,
      'question_type': questionType.dbValue,
      'answer_text': answerText,
    };
  }

  factory QuestionnaireAnswer.fromDbMap(Map<String, Object?> map) {
    return QuestionnaireAnswer(
      questionOrder: (map['question_order'] as num).toInt(),
      questionId: (map['question_id'] as String?) ?? '',
      questionText: (map['question_text'] as String?) ?? '',
      questionType: QuestionType.fromString(
        (map['question_type'] as String?) ?? 'texto',
      ),
      answerText: (map['answer_text'] as String?) ?? '',
    );
  }

  factory QuestionnaireAnswer.fromJson(Map<String, dynamic> json) {
    return QuestionnaireAnswer(
      questionOrder: ((json['ordem'] ?? json['question_order'] ?? 0) as num)
          .toInt(),
      questionId:
          ((json['pergunta_id'] ?? json['question_id'] ?? '') as String),
      questionText:
          ((json['pergunta'] ?? json['question_text'] ?? '') as String),
      questionType: QuestionType.fromString(
        (json['tipo_pergunta'] ?? json['question_type'] ?? 'texto').toString(),
      ),
      answerText: ((json['resposta'] ?? json['answer_text'] ?? '') as String),
    );
  }
}

/// Registro estruturado de um questionário salvo no SQLite na ordem:
/// Nome do Ambiente -> Tipo -> Coordenadas -> Endereço -> Respostas do Questionário.
class QuestionnaireSubmission {
  const QuestionnaireSubmission({
    this.id,
    required this.pinId,
    required this.environmentName,
    required this.type,
    required this.latitude,
    required this.longitude,
    required this.address,
    required this.answers,
    required this.createdAt,
  });

  final int? id;
  final int pinId;
  final String environmentName;
  final EstablishmentType type;
  final double latitude;
  final double longitude;
  final AddressInfo address;
  final List<QuestionnaireAnswer> answers;
  final DateTime createdAt;

  Map<String, Object?> toJson() {
    return {
      if (id != null) 'id': id,
      'pin_id': pinId,
      'ambiente': environmentName,
      'tipo': type.label,
      'tipo_codigo': type.dbValue,
      'coordenadas': {
        'latitude': latitude,
        'longitude': longitude,
      },
      'endereco': address.toJson(),
      'respostas': answers.map((a) => a.toJson()).toList(),
      'registrado_em': createdAt.toIso8601String(),
    };
  }
}
