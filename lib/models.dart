import 'dart:convert';
import 'dart:math' as math;

import 'dig_mode.dart';

enum AnswerSource {
  onDevice('端末AI'),
  remote('クラウドAI'),
  // 保存済みの質問・企画メモの生成元を読み戻すために保持する。
  chatGpt('ChatGPT'),
  local('用意した質問');

  const AnswerSource(this.label);
  final String label;

  static AnswerSource? fromJson(Object? value) {
    for (final source in values) {
      if (source.name == value) return source;
    }
    return null;
  }
}

/// 成長段階: 種(登録直後) → 芽(深掘り中) → 実(決まったことがあるメモ)
enum GrowthStage { seed, sprout, fruit }

extension GrowthStageX on GrowthStage {
  String get emoji => switch (this) {
    GrowthStage.seed => '🌱',
    GrowthStage.sprout => '🌿',
    GrowthStage.fruit => '🌳',
  };
  String get label => switch (this) {
    GrowthStage.seed => '種',
    GrowthStage.sprout => '芽',
    GrowthStage.fruit => '実',
  };
}

/// 選択肢末尾の「（推奨）」マーカー（v0.6.7）。
/// AI が最もおすすめの選択肢1つに付ける。表示では目印として残し、
/// 回答として保存するときは [stripRecommendedMark] で外す。
const String kRecommendedMark = '（推奨）';

bool isRecommendedChoice(String choice) =>
    choice.trimRight().endsWith(kRecommendedMark);

String stripRecommendedMark(String choice) {
  final trimmed = choice.trimRight();
  if (!trimmed.endsWith(kRecommendedMark)) return choice;
  return trimmed
      .substring(0, trimmed.length - kRecommendedMark.length)
      .trimRight();
}

/// 「本人の言葉」＋改行＋質問 の形を、引用と質問に分ける。引用がなければ空文字。
(String, String) splitQuotedQuestion(String text) {
  if (!text.startsWith('「')) return ('', text);
  final end = text.indexOf('」\n');
  if (end < 0) return ('', text);
  return (text.substring(0, end + 1), text.substring(end + 2));
}

/// AI（またはフォールバック）が出す質問1つ。
class DigQuestion {
  final String id;
  final String text;
  final List<String> choices; // 最大3つ。3つ目は「広げる」選択肢
  final AnswerSource? source;
  final String? axis;

  /// 逆張り質問かどうか（v0.2 項目3）。旧データには無いので既定 false。
  final bool isContrarian;
  const DigQuestion({
    required this.id,
    required this.text,
    required this.choices,
    this.isContrarian = false,
    this.source,
    this.axis,
  });

  DigQuestion copyWith({bool? isContrarian, AnswerSource? source}) =>
      DigQuestion(
        id: id,
        text: text,
        choices: choices,
        isContrarian: isContrarian ?? this.isContrarian,
        source: source ?? this.source,
        axis: axis,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'choices': choices,
    'isContrarian': isContrarian,
    if (source != null) 'source': source!.name,
    if (axis != null) 'axis': axis,
  };
  factory DigQuestion.fromJson(Map<String, dynamic> j) => DigQuestion(
    id: j['id'] as String,
    text: j['text'] as String,
    choices: (j['choices'] as List).map((e) => e.toString()).toList(),
    isContrarian: j['isContrarian'] as bool? ?? false,
    source: AnswerSource.fromJson(j['source']),
    axis: j['axis'] is String ? j['axis'] as String : null,
  );
}

/// 質問への回答1件。
class QaEntry {
  final String questionId;
  final String question;
  final String answer;
  final AnswerSource? source;
  final String? axis;
  final bool undecided;

  /// 回答時に提示されていた選択肢（v0.2 項目7）。
  /// 「1問もどる」で質問を復元するために記録する。旧データでは null で、
  /// その場合は「もどる」対象にできない。
  final List<String>? choices;

  /// 逆張り質問への回答かどうか（v0.2 項目3）。旧データでは false。
  final bool contrarian;
  const QaEntry({
    required this.questionId,
    required this.question,
    required this.answer,
    this.choices,
    this.contrarian = false,
    this.source,
    this.axis,
    this.undecided = false,
  });

  /// 引用（「本人の言葉」の1行）を除いた質問文。
  String get askedText => splitQuotedQuestion(question).$2;

  String get substantiveAnswer =>
      undecided || isDigAnswerFiller(answer) ? '' : answer.trim();

  Map<String, dynamic> toJson() => {
    'questionId': questionId,
    'question': question,
    'answer': answer,
    'choices': choices,
    'contrarian': contrarian,
    if (source != null) 'source': source!.name,
    if (axis != null) 'axis': axis,
    if (undecided) 'undecided': true,
  };
  factory QaEntry.fromJson(Map<String, dynamic> j) => QaEntry(
    questionId: j['questionId'] as String,
    question: j['question'] as String,
    answer: j['answer'] as String,
    choices: (j['choices'] as List?)?.map((e) => e.toString()).toList(),
    contrarian: j['contrarian'] as bool? ?? false,
    source: AnswerSource.fromJson(j['source']),
    axis: j['axis'] is String ? j['axis'] as String : null,
    undecided: j['undecided'] == true,
  );

  /// 壊れた回答1件だけを飛ばす。質問や本文が読めないときは null。
  static QaEntry? tryDecode(Object? raw) {
    if (raw is! Map) return null;
    try {
      return QaEntry.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }
}

/// 入力原文と、版の作成に使った回答の範囲。
class MemoInput {
  final String title;
  final String note;
  final String sessionId;
  final int answerCount;

  const MemoInput({
    required this.title,
    required this.note,
    required this.sessionId,
    required this.answerCount,
  });

  List<QaEntry> answersFor(Idea idea) {
    for (final session in idea.sessions) {
      if (session.id == sessionId) {
        return session.answers.take(answerCount).toList(growable: false);
      }
    }
    return const [];
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'note': note,
    'sessionId': sessionId,
    'answerCount': answerCount,
  };

  static MemoInput? fromJson(Object? value) {
    if (value
        case {
          'title': final String title,
          'note': final String note,
          'sessionId': final String sessionId,
          'answerCount': final int answerCount,
        }
        when sessionId.isNotEmpty && answerCount >= 0) {
      return MemoInput(
        title: title,
        note: note,
        sessionId: sessionId,
        answerCount: answerCount,
      );
    }
    return null;
  }
}

/// 企画メモ（型: What / 誰に / なぜ / どうやって / 次の一歩）。
/// アイデアごとに版として積む（上書きしない）。
class PlanMemo {
  final String what;
  final String who;
  final String why;
  final String how;
  final String nextStep;
  final DateTime createdAt;

  /// 保存データに日時が無く、読み込み時の時刻で埋めたもの。保存はしない。
  final bool createdAtUnknown;
  final int version;
  final AnswerSource? source;
  final MemoInput? input;

  /// 確認画面を通るメモでは空文字も可。null は従来の形式。
  final String? openQuestions;

  /// 企画の芯を表すキャッチコピー（v0.7.0）。確認用下書きでAIが一緒に
  /// 作る。旧メモには無いので既定は空文字（表示側でコンセプト等に倒す）。
  final String catchCopy;

  /// 主な機能と使い方（使うときの体験の流れと中心機能）。旧データは空文字。
  final String features;

  /// こだわりとやらないこと（守りたい体験の約束ごと・最初の版では入れない機能）。旧データは空文字。
  final String scope;

  /// アイデアの価値（それがあると何が変わり、なぜ大切か）。旧データは空文字。
  final String value;

  /// 目指す体験（使う前から使ったあとまでに、気持ちがどう変わるか）。旧データは空文字。
  final String experience;

  /// 本人の回答にもとづかず、AIや定型が補った欄のキー（[suggestableFields]）。
  /// 本人が直した欄は外れる。旧データは区別が残っていないので null。
  final Set<String>? suggested;

  /// 本人の回答をもとにしているが、AIの言い回しが混ざった欄のキー。
  /// 本人の言葉そのままの欄と、本人が直した欄は含めない。
  final Set<String> reworded;

  static const suggestableFields = {
    'catch',
    'what',
    'who',
    'why',
    'how',
    'features',
    'scope',
    'value',
    'experience',
    'nextStep',
  };

  bool isSuggested(String field) => suggested?.contains(field) ?? false;

  /// 本人の言葉そのままではない欄をまとめる見出し。そのままの欄は null。
  String? originTag(String field) => isSuggested(field)
      ? suggestionLabel
      : reworded.contains(field)
      ? rewordedLabel
      : null;

  static const rewordedLabel = 'AIが整えた文';

  /// 画面に並べる順。本人の言葉を先に、AIの文をあとに置く。
  List<String?> get originOrder => [null, rewordedLabel, suggestionLabel];

  /// AIがまとめた旧メモで、どこを補ったかの記録がないもの。
  bool get suggestionsUnknown =>
      suggested == null && source != null && source != AnswerSource.local;

  /// 補った欄に添える目印。
  String get suggestionLabel =>
      source == null || source == AnswerSource.local ? '提案' : 'AIの提案';

  String fieldText(String field) => switch (field) {
    'catch' => catchCopy,
    'what' => what,
    'who' => who,
    'why' => why,
    'how' => how,
    'features' => features,
    'scope' => scope,
    'value' => value,
    'experience' => experience,
    'nextStep' => nextStep,
    _ => '',
  };

  /// 企画の体力測定（v0.2 項目4）: 作りやすさ／ワクワク度（各1〜3）。
  /// 旧メモには無いので nullable。null のときは表示自体を出さない。
  final int? ease;
  final int? spark;

  /// 本人がタップで付けたワクワク度（1〜3）。任意で、未入力は null。
  /// 旧 spark は自動算出で本人の評価ではないため、別の項目にしている。
  final int? excitement;
  const PlanMemo({
    required this.what,
    required this.who,
    required this.why,
    required this.how,
    required this.nextStep,
    required this.createdAt,
    required this.version,
    this.createdAtUnknown = false,
    this.ease,
    this.spark,
    this.excitement,
    this.source,
    this.input,
    this.openQuestions,
    this.catchCopy = '',
    this.features = '',
    this.scope = '',
    this.value = '',
    this.experience = '',
    this.suggested,
    this.reworded = const {},
  });

  PlanMemo copyWith({
    AnswerSource? source,
    MemoInput? input,
    String? what,
    String? who,
    String? why,
    String? how,
    String? nextStep,
    String? openQuestions,
    String? catchCopy,
    String? features,
    String? scope,
    String? value,
    String? experience,
    Set<String>? suggested,
    Set<String>? reworded,
    DateTime? createdAt,
    int? version,
    int? ease,
    int? spark,
    int? excitement,
    bool clearExcitement = false,
  }) => PlanMemo(
    what: what ?? this.what,
    who: who ?? this.who,
    why: why ?? this.why,
    how: how ?? this.how,
    nextStep: nextStep ?? this.nextStep,
    createdAt: createdAt ?? this.createdAt,
    createdAtUnknown: createdAt == null && createdAtUnknown,
    version: version ?? this.version,
    ease: ease ?? this.ease,
    spark: spark ?? this.spark,
    excitement: clearExcitement ? null : (excitement ?? this.excitement),
    source: source ?? this.source,
    input: input ?? this.input,
    openQuestions: openQuestions ?? this.openQuestions,
    catchCopy: catchCopy ?? this.catchCopy,
    features: features ?? this.features,
    scope: scope ?? this.scope,
    value: value ?? this.value,
    experience: experience ?? this.experience,
    suggested: suggested ?? this.suggested,
    reworded: reworded ?? this.reworded,
  );

  /// 題名を写しただけの欄は、決めたこととして数えない。
  bool get _whatDecided =>
      what.trim().isNotEmpty && what.trim() != input?.title.trim();

  /// 中身の入った欄の名前（アイデアの価値／目指す体験／何を作る／誰に／なぜ／どうやって／主な機能と使い方／こだわりとやらないこと／次の一歩の順）。
  /// 「まだ掘れていない」などの穴埋め文、既定の次の一歩、提案のままの欄は数えない。
  List<String> get filledFieldLabels => [
    if (_isFilled('value')) 'アイデアの価値',
    if (_isFilled('experience')) '目指す体験',
    if (_isFilled('what') && _whatDecided) '何を作る',
    if (_isFilled('who')) '誰に',
    if (_isFilled('why')) 'なぜ',
    if (_isFilled('how')) 'どうやって',
    if (_isFilled('features')) '主な機能と使い方',
    if (_isFilled('scope')) 'こだわりとやらないこと',
    if (_isFilled('nextStep')) '次の一歩',
  ];

  bool _isFilled(String field) {
    final text = fieldText(field).trim();
    return !isSuggested(field) &&
        text.isNotEmpty &&
        text != '（まだ掘れていない）' &&
        text != '続きを深掘りする';
  }

  bool get hasConfirmedDetails => [
    if (_whatDecided) what,
    who,
    why,
    how,
    features,
    scope,
    value,
    experience,
  ].any((field) => field.trim().isNotEmpty);

  bool get hasReviewContent =>
      hasConfirmedDetails ||
      nextStep.trim().isNotEmpty ||
      (openQuestions?.trim().isNotEmpty ?? false);

  bool canConfirm(Idea idea) =>
      hasReviewContent ||
      (input?.note.trim().isNotEmpty ?? false) ||
      (input
              ?.answersFor(idea)
              .any((entry) => entry.substantiveAnswer.isNotEmpty) ??
          false);

  Map<String, dynamic> toJson() => {
    'what': what,
    'who': who,
    'why': why,
    'how': how,
    'nextStep': nextStep,
    'createdAt': createdAt.toIso8601String(),
    'version': version,
    'ease': ease,
    'spark': spark,
    if (excitement != null) 'excitement': excitement,
    if (source != null) 'source': source!.name,
    if (input != null) 'input': input!.toJson(),
    if (openQuestions != null) 'openQuestions': openQuestions,
    if (catchCopy.isNotEmpty) 'catchCopy': catchCopy,
    if (features.isNotEmpty) 'features': features,
    if (scope.isNotEmpty) 'scope': scope,
    if (value.isNotEmpty) 'value': value,
    if (experience.isNotEmpty) 'experience': experience,
    if (suggested != null) 'suggested': suggested!.toList(),
    if (reworded.isNotEmpty) 'reworded': reworded.toList(),
  };
  factory PlanMemo.fromJson(Map<String, dynamic> j) => PlanMemo(
    what: j['what'] as String? ?? '',
    who: j['who'] as String? ?? '',
    why: j['why'] as String? ?? '',
    how: j['how'] as String? ?? '',
    nextStep: j['nextStep'] as String? ?? '',
    createdAt:
        DateTime.tryParse(j['createdAt'] as String? ?? '') ?? DateTime.now(),
    createdAtUnknown:
        DateTime.tryParse(j['createdAt'] as String? ?? '') == null,
    version: (j['version'] as num?)?.toInt() ?? 1,
    ease: fitnessValueOrNull(j['ease']),
    spark: fitnessValueOrNull(j['spark']),
    excitement: fitnessValueOrNull(j['excitement']),
    source: AnswerSource.fromJson(j['source']),
    input: MemoInput.fromJson(j['input']),
    openQuestions: j['openQuestions'] is String
        ? j['openQuestions'] as String
        : null,
    catchCopy: j['catchCopy'] as String? ?? '',
    features: j['features'] as String? ?? '',
    scope: j['scope'] as String? ?? '',
    value: j['value'] as String? ?? '',
    experience: j['experience'] as String? ?? '',
    suggested: _fieldKeys(j['suggested']),
    reworded: _fieldKeys(j['reworded']) ?? const {},
  );

  static Set<String>? _fieldKeys(Object? raw) => raw is List
      ? {
          for (final key in raw.whereType<String>())
            if (suggestableFields.contains(key)) key,
        }
      : null;

  /// 壊れた企画メモ1件だけを飛ばす。
  static PlanMemo? tryDecode(Object? raw) {
    if (raw is! Map) return null;
    try {
      return PlanMemo.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }
}

class MemoDraft {
  final String revision;
  final PlanMemo memo;

  const MemoDraft({required this.revision, required this.memo});

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'memo': memo.toJson(),
  };

  static MemoDraft? fromJson(Object? value) {
    if (value
        case {
          'revision': final String revision,
          'memo': final Map<String, dynamic> json,
        }
        when revision.isNotEmpty) {
      try {
        final memo = PlanMemo.fromJson(json);
        if (memo.input != null && memo.openQuestions != null) {
          return MemoDraft(revision: revision, memo: memo);
        }
      } on TypeError {
        // 下書きの破損で、回答や保存済みの版まで失わない。
      }
    }
    return null;
  }
}

/// 旧版の体力測定（ease/spark）の値を 1〜3 に収める。今は表示も新規保存もしないが、保存データは壊さず読み書きする。範囲外・欠落・型違いは null（表示なし）。
int? fitnessValueOrNull(Object? v) {
  if (v is! num || !v.isFinite || v < 1 || v > 3) return null;
  return v == v.toInt() ? v.toInt() : null;
}

/// 値があるのに型が合わない項目の数。無い項目と null は旧データとして数えない。
/// 既定値で読むと上書き保存で消えるため、呼び出し側で原文を退避する。
int _typeErrors(Object? raw, Map<String, bool Function(Object)> checks) {
  if (raw is! Map) return 0;
  var errors = 0;
  checks.forEach((key, isValid) {
    final value = raw[key];
    if (value != null && !isValid(value)) errors++;
  });
  return errors;
}

bool _isString(Object value) => value is String;
bool _isBool(Object value) => value is bool;
bool _isNum(Object value) => value is num;
bool _isDate(Object value) =>
    value is String && DateTime.tryParse(value) != null;

int _answerTypeErrors(Object? raw) => _typeErrors(raw, {
  'source': _isString,
  'axis': _isString,
  'undecided': _isBool,
});

bool _isStringList(Object? value) =>
    value is List && value.every((e) => e is String);

int _memoTypeErrors(Object? raw) => _typeErrors(raw, {
  'createdAt': _isDate,
  'ease': _isNum,
  'spark': _isNum,
  'excitement': _isNum,
  'source': _isString,
  'openQuestions': _isString,
  'catchCopy': _isString,
  'features': _isString,
  'scope': _isString,
  'value': _isString,
  'experience': _isString,
  'suggested': _isStringList,
  'reworded': _isStringList,
  'input': (value) => MemoInput.fromJson(value) != null,
});

/// 深掘りセッション。途中保存・再開できるよう状態を全部持つ。
class DigSession {
  final String id;
  final DateTime startedAt;
  final List<QaEntry> answers;
  DigQuestion? pendingQuestion; // 次に答える質問（再開時に復元）
  bool finished;
  final bool guidedOpening;
  final Set<int> replacedPositions;
  MemoDraft? reviewDraft;
  bool reviewOpen;

  /// 視点掘りの視点（v0.2 項目2）。旧データは none 扱い。
  DigViewpoint viewpoint;

  /// 逆張り質問を既に出したか（v0.2 項目3）。1セッション1回まで。
  bool contrarianAsked;
  DigSession({
    required this.id,
    required this.startedAt,
    List<QaEntry>? answers,
    this.pendingQuestion,
    this.finished = false,
    this.viewpoint = DigViewpoint.none,
    this.contrarianAsked = false,
    this.guidedOpening = false,
    Set<int>? replacedPositions,
    this.reviewDraft,
    this.reviewOpen = false,
  }) : answers = answers ?? [],
       replacedPositions = replacedPositions ?? <int>{};

  /// 回答と食い違う状態を外す。残すと保存も確認もできず、画面から戻れなくなる。
  void dropStaleState() {
    final draft = reviewDraft;
    if (draft != null && (finished || !draftFits(draft))) reviewDraft = null;
    if (reviewDraft == null) reviewOpen = false;
    final pending = pendingQuestion;
    if (pending != null && hasAnswered(pending)) pendingQuestion = null;
  }

  bool draftFits(MemoDraft draft) =>
      draft.memo.input?.sessionId == id &&
      draft.memo.input?.answerCount == answers.length;

  bool hasAnswered(DigQuestion question) => answers.any(
    (answer) =>
        answer.questionId == question.id && answer.question == question.text,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'startedAt': startedAt.toIso8601String(),
    'answers': answers.map((e) => e.toJson()).toList(),
    'pendingQuestion': pendingQuestion?.toJson(),
    'finished': finished,
    'viewpoint': viewpoint.storageValue,
    'contrarianAsked': contrarianAsked,
    if (guidedOpening) 'guidedOpening': true,
    if (replacedPositions.isNotEmpty)
      'replacedPositions': replacedPositions.toList(),
    if (reviewDraft != null) 'reviewDraft': reviewDraft!.toJson(),
    if (reviewDraft != null && reviewOpen) 'reviewOpen': true,
  };
  factory DigSession.fromJson(Map<String, dynamic> j) => DigSession(
    id: j['id'] as String,
    startedAt:
        DateTime.tryParse(j['startedAt'] as String? ?? '') ?? DateTime.now(),
    answers: (j['answers'] as List? ?? [])
        .map((e) => QaEntry.fromJson(e as Map<String, dynamic>))
        .toList(),
    pendingQuestion: j['pendingQuestion'] == null
        ? null
        : DigQuestion.fromJson(j['pendingQuestion'] as Map<String, dynamic>),
    finished: j['finished'] as bool? ?? false,
    viewpoint: DigViewpointX.fromStorage(j['viewpoint'] as String?),
    contrarianAsked: j['contrarianAsked'] as bool? ?? false,
    guidedOpening: j['guidedOpening'] == true,
    replacedPositions: switch (j['replacedPositions']) {
      final List<dynamic> positions => positions.whereType<int>().toSet(),
      _ => null,
    },
    reviewDraft: MemoDraft.fromJson(j['reviewDraft']),
    reviewOpen: j['reviewOpen'] == true,
  )..dropStaleState();

  /// 壊れた回答だけを飛ばし、読める回答と下書きは残す。
  /// セッション自体のIDが読めないときだけ session は null。
  static ({DigSession? session, int skipped}) decodeLenient(Object? raw) {
    if (raw is! Map) return (session: null, skipped: 1);
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'];
    if (id is! String || id.isEmpty) return (session: null, skipped: 1);
    var skipped = 0;
    final answers = <QaEntry>[];
    final rawAnswers = json['answers'];
    if (rawAnswers is List) {
      for (final item in rawAnswers) {
        final answer = QaEntry.tryDecode(item);
        if (answer == null) {
          skipped++;
        } else {
          answers.add(answer);
          skipped += _answerTypeErrors(item);
        }
      }
    } else if (rawAnswers != null) {
      skipped++;
    }
    DigQuestion? pending;
    if (json['pendingQuestion'] != null) {
      try {
        final rawPending = json['pendingQuestion'];
        if (rawPending is Map) {
          pending = DigQuestion.fromJson(Map<String, dynamic>.from(rawPending));
          skipped += _typeErrors(rawPending, {
            'source': _isString,
            'axis': _isString,
          });
        } else {
          skipped++;
        }
      } catch (_) {
        skipped++;
      }
    }
    final reviewDraft = MemoDraft.fromJson(json['reviewDraft']);
    if (json['reviewDraft'] case final Map<dynamic, dynamic> rawDraft
        when reviewDraft != null) {
      skipped += _memoTypeErrors(rawDraft['memo']);
    } else if (json['reviewDraft'] != null) {
      skipped++;
    }
    skipped += _typeErrors(json, {
      'startedAt': _isDate,
      'finished': _isBool,
      'viewpoint': _isString,
      'contrarianAsked': _isBool,
      'guidedOpening': _isBool,
      'reviewOpen': _isBool,
      'replacedPositions': (value) =>
          value is List && value.every((item) => item is int),
    });
    return (
      session: DigSession(
        id: id,
        startedAt:
            DateTime.tryParse(
              json['startedAt'] is String ? json['startedAt'] as String : '',
            ) ??
            DateTime.now(),
        answers: answers,
        pendingQuestion: pending,
        finished: json['finished'] == true,
        viewpoint: DigViewpointX.fromStorage(
          json['viewpoint'] is String ? json['viewpoint'] as String : null,
        ),
        contrarianAsked: json['contrarianAsked'] == true,
        guidedOpening: json['guidedOpening'] == true,
        replacedPositions: switch (json['replacedPositions']) {
          final List<dynamic> positions => positions.whereType<int>().toSet(),
          _ => null,
        },
        reviewDraft: reviewDraft,
        reviewOpen: json['reviewOpen'] == true,
      )..dropStaleState(),
      skipped: skipped,
    );
  }
}

/// アイデアのコンセプトと、それに紐づくコアピラー3つ（v0.6.0）。
/// ホリホリで企画メモができたあとに定義し、以降の深掘りでは
/// プロンプトと画面の両方で参照して、まとめがぶれないようにする。
/// 旧データには無いので nullable（未定義なら従来どおり動く）。
class ConceptSet {
  final String concept;
  final List<String> pillars; // 常に3つ（検証は parseConcept / 保存時）
  final DateTime updatedAt;
  final AnswerSource? source;
  const ConceptSet({
    required this.concept,
    required this.pillars,
    required this.updatedAt,
    this.source,
  });

  ConceptSet copyWith({
    String? concept,
    List<String>? pillars,
    DateTime? updatedAt,
    AnswerSource? source,
  }) => ConceptSet(
    concept: concept ?? this.concept,
    pillars: pillars ?? this.pillars,
    updatedAt: updatedAt ?? this.updatedAt,
    source: source ?? this.source,
  );

  Map<String, dynamic> toJson() => {
    'concept': concept,
    'pillars': pillars,
    'updatedAt': updatedAt.toIso8601String(),
    if (source != null) 'source': source!.name,
  };
  factory ConceptSet.fromJson(Map<String, dynamic> j) => ConceptSet(
    concept: j['concept'] as String? ?? '',
    pillars: (j['pillars'] as List? ?? []).map((e) => e.toString()).toList(),
    updatedAt:
        DateTime.tryParse(j['updatedAt'] as String? ?? '') ?? DateTime.now(),
    source: AnswerSource.fromJson(j['source']),
  );
}

/// アイデア1件。
class Idea {
  final String id;
  String title;
  String note;
  final DateTime createdAt;
  final List<DigSession> sessions;
  final List<PlanMemo> memos;
  bool archived;

  /// v0.6.0: コンセプト＋コアピラー。未定義は null。
  ConceptSet? conceptSet;
  Idea({
    required this.id,
    required this.title,
    this.note = '',
    required this.createdAt,
    List<DigSession>? sessions,
    List<PlanMemo>? memos,
    this.archived = false,
    this.conceptSet,
  }) : sessions = sessions ?? [],
       memos = memos ?? [];

  /// 本人が最後に答えた、思いついたきっかけ。まだなければ空文字。
  String get originWords => _latestAnswer('origin');

  /// 本人が最後に答えた、自分で作りたい理由。まだなければ空文字。
  String get motiveWords => _latestAnswer('motive');

  String _latestAnswer(String questionId) {
    for (final session in sessions.reversed) {
      for (final answer in session.answers.reversed) {
        if (answer.questionId == questionId &&
            answer.substantiveAnswer.isNotEmpty) {
          return answer.substantiveAnswer;
        }
      }
    }
    return '';
  }

  int get totalAnswers => sessions.fold(0, (sum, s) => sum + s.answers.length);

  /// 未完了で再開できるセッション（最後のもの）。
  DigSession? get resumableSession {
    for (final s in sessions.reversed) {
      if (!s.finished) return s;
    }
    return null;
  }

  GrowthStage get stage => stageFor(this);
  double get growthValue => growthValueFor(this);

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'note': note,
    'createdAt': createdAt.toIso8601String(),
    'sessions': sessions.map((e) => e.toJson()).toList(),
    'memos': memos.map((e) => e.toJson()).toList(),
    'archived': archived,
    if (conceptSet != null) 'conceptSet': conceptSet!.toJson(),
  };
  factory Idea.fromJson(Map<String, dynamic> j) => Idea(
    id: j['id'] as String,
    title: j['title'] as String? ?? '',
    note: j['note'] as String? ?? '',
    createdAt:
        DateTime.tryParse(j['createdAt'] as String? ?? '') ?? DateTime.now(),
    sessions: (j['sessions'] as List? ?? [])
        .map((e) => DigSession.fromJson(e as Map<String, dynamic>))
        .toList(),
    memos: (j['memos'] as List? ?? [])
        .map((e) => PlanMemo.fromJson(e as Map<String, dynamic>))
        .toList(),
    archived: j['archived'] as bool? ?? false,
    conceptSet: j['conceptSet'] is Map<String, dynamic>
        ? ConceptSet.fromJson(j['conceptSet'] as Map<String, dynamic>)
        : null,
  );

  /// 壊れた回答や企画メモだけを飛ばしてアイデアを読む。
  /// IDが無いときだけアイデア全体を捨てる。
  static ({Idea? idea, int skipped}) decodeLenient(Object? raw) {
    if (raw is! Map) return (idea: null, skipped: 1);
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'];
    if (id is! String || id.isEmpty) return (idea: null, skipped: 1);
    var skipped = 0;
    String text(Object? value) {
      if (value == null) return '';
      if (value is String) return value;
      skipped++;
      return '';
    }

    final sessions = <DigSession>[];
    final rawSessions = json['sessions'];
    if (rawSessions is List) {
      for (final item in rawSessions) {
        final decoded = DigSession.decodeLenient(item);
        if (decoded.session == null) {
          skipped++;
        } else {
          sessions.add(decoded.session!);
          skipped += decoded.skipped;
        }
      }
    } else if (rawSessions != null) {
      skipped++;
    }

    final memos = <PlanMemo>[];
    final rawMemos = json['memos'];
    if (rawMemos is List) {
      for (final item in rawMemos) {
        final memo = PlanMemo.tryDecode(item);
        if (memo == null) {
          skipped++;
        } else {
          memos.add(memo);
          skipped += _memoTypeErrors(item);
        }
      }
    } else if (rawMemos != null) {
      skipped++;
    }

    ConceptSet? concept;
    if (json['conceptSet'] != null) {
      try {
        final rawConcept = json['conceptSet'];
        if (rawConcept is Map) {
          concept = ConceptSet.fromJson(Map<String, dynamic>.from(rawConcept));
          skipped += _typeErrors(rawConcept, {
            'updatedAt': _isDate,
            'source': _isString,
          });
        } else {
          skipped++;
        }
      } catch (_) {
        skipped++;
      }
    }

    skipped += _typeErrors(json, {'createdAt': _isDate, 'archived': _isBool});

    return (
      idea: Idea(
        id: id,
        title: text(json['title']),
        note: text(json['note']),
        createdAt:
            DateTime.tryParse(
              json['createdAt'] is String ? json['createdAt'] as String : '',
            ) ??
            DateTime.now(),
        sessions: sessions,
        memos: memos,
        archived: json['archived'] == true,
        conceptSet: concept,
      ),
      skipped: skipped,
    );
  }
}

/// 退避データ全体の読み取り結果。
class IdeaListDecode {
  final List<Idea> ideas;
  final int skipped;

  /// JSONとしてアイデアの一覧だったか。壊れた文字列は false。
  final bool readable;

  const IdeaListDecode({
    required this.ideas,
    required this.skipped,
    required this.readable,
  });
}

IdeaListDecode decodeIdeaListJson(String raw) {
  try {
    final records = jsonDecode(raw);
    if (records is! List) {
      return const IdeaListDecode(ideas: [], skipped: 1, readable: false);
    }
    var skipped = 0;
    final ideas = <Idea>[];
    for (final record in records) {
      final decoded = Idea.decodeLenient(record);
      if (decoded.idea == null) {
        skipped++;
      } else {
        ideas.add(decoded.idea!);
        skipped += decoded.skipped;
      }
    }
    return IdeaListDecode(ideas: ideas, skipped: skipped, readable: true);
  } catch (_) {
    return const IdeaListDecode(ideas: [], skipped: 1, readable: false);
  }
}

/// 成長段階の判定（純ロジック）。
/// 空の企画メモだけでは「実」にしない。何を作るかなどが1つでも埋まってから。
GrowthStage stageFor(Idea idea) {
  if (idea.memos.any((memo) => memo.hasConfirmedDetails)) {
    return GrowthStage.fruit;
  }
  if (idea.totalAnswers > 0) return GrowthStage.sprout;
  return GrowthStage.seed;
}

/// 一覧の並べ替えに使う、最後に手を入れた時刻。
DateTime ideaLastActivity(Idea idea) {
  var latest = idea.createdAt;
  for (final session in idea.sessions) {
    if (session.startedAt.isAfter(latest)) latest = session.startedAt;
  }
  for (final memo in idea.memos) {
    if (memo.createdAt.isAfter(latest)) latest = memo.createdAt;
  }
  final concept = idea.conceptSet;
  if (concept != null && concept.updatedAt.isAfter(latest)) {
    latest = concept.updatedAt;
  }
  return latest;
}

/// 読み上げ用の成長ラベル（K6）。画面と同じく、数字では伝えない。
String growthSemanticsLabel(GrowthStage stage) => '成長段階は${stage.label}';

/// 成長バー用の値 0.0–1.0（純ロジック）。％表示はしない前提の内部値。
///
/// 実際の進み具合より大きく見せない。
/// - 回答は中身のあるものだけを数え、5件で半分（0.5）まで。
///   「まだ分からない」だけでは伸ばさない。
/// - 企画メモは5欄のうち書けた割合がそのまま値になり、全部書けたときだけ満ちる。
/// - 2つのうち大きい方を使うので、メモを作っても前より縮まない。
double growthValueFor(Idea idea) {
  const seed = 0.08; // 種でも少しだけ見える
  final filled = idea.memos
      .where((memo) => memo.hasConfirmedDetails)
      .map((memo) => memo.filledFieldLabels.length)
      .fold(0, math.max);
  final answered = idea.sessions
      .expand((s) => s.answers)
      .where((a) => a.substantiveAnswer.isNotEmpty)
      .length;
  final fromAnswers = seed + (0.5 - seed) * (math.min(answered, 5) / 5);
  // 保存の回数ではなく、企画メモの欄がどれだけ書けたかで満ちる。
  // 版を重ねても欄が増えなければ伸びず、編集で欄が減っても過去の最大を保つ。
  final fromMemo = filled.clamp(0, 5) / 5;
  return math.max(fromAnswers, fromMemo);
}
