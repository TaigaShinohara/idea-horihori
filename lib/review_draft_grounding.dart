import 'first_dig.dart';
import 'models.dart';

typedef _AnswerEvidence = ({
  String id,
  String text,
  String? field,
  bool isDeferral,
});
typedef _UnresolvedTopic = ({String? field, String topic});

/// 本人の完全な回答だけを選択肢として渡し、AIの指定を原文に置き換える。
class ReviewDraftGrounding {
  final List<_AnswerEvidence> _evidence;
  final List<_UnresolvedTopic> _unresolvedTopics;
  final String _nextStep;

  ReviewDraftGrounding._(
    this._evidence,
    this._unresolvedTopics,
    this._nextStep,
  );

  static const _decidedFields = ['what', 'who', 'why', 'how'];
  static final _namedField = {
    'what': RegExp(
      r'^(?:作るもの|アプリの形|what)(?:は|[:：])\s*[^\s。！？!?]',
      caseSensitive: false,
    ),
    'who': RegExp(
      r'^(?:対象者?|想定利用者|利用者|who)(?:は|[:：])\s*[^\s。！？!?]',
      caseSensitive: false,
    ),
    'why': RegExp(
      r'^(?:困りごと|解決する課題|目的|理由|why)(?:は|[:：])\s*[^\s。！？!?]',
      caseSensitive: false,
    ),
    'how': RegExp(
      r'^(?:実現方法|実装方法|手段|やり方|how)(?:は|[:：])\s*[^\s。！？!?]',
      caseSensitive: false,
    ),
  };

  static final _uncertain = RegExp(
    r'[？?]|わからな(?:い|かった)|分からな(?:い|かった)|知らな(?:い|かった)|分からず|知らず|未定|未確認|'
    r'たぶん|おそらく|かもしれ|かも(?:$|[。！!])|だろう|検討中|できれば|可能なら|'
    r'と思(?:う|います)|しようかな|試してみたい|かどうか|(?:か|を)確かめたい|'
    r'ほしい|欲しい|(?:知り|見|使い|比べ|探し)たい|良さそう|よさそう|任せる|なんとなく|'
    r'まだ|もし|ただし|けれど|けど|ものの|しかし|反面|一方|とはいえ|(?:だ|た|る)が[、，]|'
    r"\b(?:maybe|might|possibly|unsure|however|but|if)\b",
    caseSensitive: false,
  );
  static final _negated = RegExp(
    r'わけではなく|ではなく|じゃなく|ない(?:$|[。！？!?,、\s])|なかった|ません|られず|不要|禁止|'
    r"\b(?:not|never|without|cannot|can't|don't|won't)\b",
    caseSensitive: false,
  );
  static final _explicitTrial = RegExp(
    r'(?:^|[。！!])\s*(?:まず|次に|最初に|次の一歩は|手始めに).{1,160}'
    r'(?:試す|確認する|確かめる|調べる|比べる|観察する|見てみる)(?:[。！!]|$)',
  );
  static final _positiveIntent = RegExp(
    r'知りたい|ほしい|欲しい|見たい|見てみたい|見比べたい|比べたい|'
    r'試したい|試してみたい|確かめたい|確認したい|調べたい',
  );
  static final _refusedTrial = RegExp(
    r'でき(?:な[いく]|ません)|試せな[いく]|調べられな[いく]|使えな[いく]|'
    r'したくな[いく]|やりたくな[いく]|ほしくな[いく]|欲しくな[いく]|'
    r'望まな[いく]|(?:見|見比べ|比べ|確かめ|試し|調べ)たくな[いく]|試すつもり(?:は|が)な[いく]|'
    r'そうしたい(?:という)?(?:わけ|の)?(?:では|じゃ)な[いく]|'
    r'(?:確認|調査|比較|試行|検証)(?:は|が)?(?:無理|不可能)|'
    r"\b(?:cannot|can't|don't want|won't|unable)\b",
    caseSensitive: false,
  );
  static final _negatedIntentSuffix = RegExp(
    r'^\s*(?:という)?(?:わけ|の)?(?:では|じゃ)な[いく]',
  );
  static final _trialTopics = {
    FollowUpFocus.findInformation: RegExp(r'情報|知りたい|所在|探したい|見つけ|記載|どこ|入手'),
    FollowUpFocus.rememberInTime: RegExp(r'知らせ|通知|思い出|合図|覚えて|期限前'),
    FollowUpFocus.reviewOrder: RegExp(r'順|並べ|時系列'),
    FollowUpFocus.tellApart: RegExp(r'見分け|見比べ|区別|判別|比較'),
    FollowUpFocus.noticeChange: RegExp(r'印|合図|気[づ付]|気がつ|目に入|アイコン'),
    FollowUpFocus.resumeWork: RegExp(r'作業|続き|次にやる|次の一手|中断|再開|直前'),
  };
  static final _refusedLookup = RegExp(r'調べず|調べな[いく]|探さな[いく]');
  static final _example = RegExp(
    r'たとえば|例えば|一例|例として|例[:：]|仮に|\bfor example\b',
    caseSensitive: false,
  );
  static final _controlCharacter = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]');

  static final _caveat = RegExp(
    r'[？?]|未定|未確認|たぶん|おそらく|かもしれ|かも(?:$|[。！!])|だろう|検討中|'
    r'できれば|可能なら|と思(?:う|います)|しようかな|かどうか|'
    r'良さそう|よさそう|任せる|なんとなく|もし|ただし|けれど|けど|ものの|'
    r'しかし|反面|一方|とはいえ|(?:だ|た|る)が[、，]|'
    r'わけではなく|ではなく|じゃなく|'
    r"\b(?:maybe|might|possibly|unsure|however|but|if)\b",
    caseSensitive: false,
  );
  static final _deferral = RegExp(
    r'^(?:まだ(?:分から|わから|決め|未定)|(?:あと|後)で決め|決め(?:ていな|られな|かね)|'
    r'未定|検討中|保留|特に(?:ない|なし)|思いつかな|分からない|わからない)',
    caseSensitive: false,
  );
  static final _vague = RegExp(
    r'^(?:何か|なんか)?(?:いい感じ|適当|お任せ|おまかせ|よしなに|とりあえず|いろいろ|色々|雑に|ざっくり|それっぽく|うまく)(?:で|に|かな)?[。！!]*$',
  );
  static final _questionFieldPatterns = <(String, RegExp)>[
    ('who', RegExp(r'誰(?:の|が|に|を|向け)|どんな人|対象(?:者)?|利用者|ユーザー|使う人')),
    (
      'why',
      RegExp(r'困(?:って|った|り|る)|課題|悩み|理由|なぜ|どんな(?:場面|とき|時)|いつ使う|使う場面|タイミング|どの段階'),
    ),
    ('how', RegExp(r'どうやって|実現方法|実装方法|手段|やり方|保存方法|仕組み|工夫|どう助け')),
    ('what', RegExp(r'アプリの形|作るもの|作りたいもの|どんなアプリ|何を作る|機能|違う点')),
  ];
  static final _constraintPairs = <(RegExp, RegExp)>[
    (
      RegExp(
        r'端末外.{0,12}(?:送らな|出さな|送信しな|保存しな|アップロードしな|禁止|不要)|'
        r'クラウド.{0,12}(?:使わな|送らな|保存しな|置かな|不要|禁止|なし)|'
        r'外部.{0,12}(?:送信しな|送らな|連携しな|保存しな|出さな|不要|禁止)|'
        r'(?:サーバ|サーバー|ネット|オンライン).{0,12}(?:送らな|使わな|保存しな|不要|禁止|なし)|'
        r'端末内(?:だけ|のみ|完結|で完結|に限定)|ローカル(?:だけ|のみ|完結)|オフライン(?:だけ|のみ|完結|専用)|'
        r'\b(?:local[- ]only|offline[- ]only|no cloud|never (?:send|upload))\b',
        caseSensitive: false,
      ),
      RegExp(
        r'クラウド|サーバ|サーバー|外部(?:送信|保存|連携|API|サービス)|アップロード|オンライン(?:同期|保存)|ネット(?:送信|保存)|'
        r'\b(?:cloud|upload|server|remote)\b',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(
        r'(?:ログイン|アカウント|会員登録|サインイン|認証).{0,12}(?:不要|なし|しない|作らない|禁止|求めない)|'
        r'\bno (?:login|account|sign[- ]?in)\b',
        caseSensitive: false,
      ),
      RegExp(
        r'ログイン|アカウント(?:作成|登録|連携)|会員登録|サインイン|'
        r'\b(?:login|account|sign[- ]?in)\b',
        caseSensitive: false,
      ),
    ),
    (
      RegExp(
        r'(?:通知|プッシュ|アラーム|強制中断).{0,12}(?:しない|出さない|不要|禁止|なし)|'
        r'\bno notifications?\b',
        caseSensitive: false,
      ),
      RegExp(r'通知|プッシュ|アラーム|強制中断', caseSensitive: false),
    ),
    (
      RegExp(
        r'(?:SNS|共有|公開|他人に(?:見せ|共有)).{0,12}(?:しない|不要|禁止|なし)|自分(?:だけ|のみ|専用)',
        caseSensitive: false,
      ),
      RegExp(r'SNS|共有|公開|シェア|コミュニティ', caseSensitive: false),
    ),
    (
      RegExp(
        r'(?:課金|有料|月額|サブスク).{0,12}(?:しない|不要|禁止|なし)|完全無料',
        caseSensitive: false,
      ),
      RegExp(r'課金|有料|月額|サブスク|買い切り', caseSensitive: false),
    ),
    (
      RegExp(r'広告.{0,12}(?:なし|不要|入れない|出さない|禁止)', caseSensitive: false),
      RegExp(r'広告', caseSensitive: false),
    ),
    (
      RegExp(r'(?:AI|外部API).{0,12}(?:使わない|不要|禁止|なし)', caseSensitive: false),
      RegExp(r'AI|外部API', caseSensitive: false),
    ),
  ];

  static bool _contradictsNote(String note, String text) {
    if (note.isEmpty || note == text) return false;
    for (final (constraint, violation) in _constraintPairs) {
      if (constraint.hasMatch(note) && violation.hasMatch(text)) {
        return true;
      }
    }
    return false;
  }

  static String _cleanQuestionTopic(QaEntry answer) {
    final lines = answer.question
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    return lines.isEmpty ? answer.answer.trim() : lines.last;
  }

  static String? _knownQuestionField(QaEntry answer) {
    if (answer.contrarian) return null;
    return switch (answer.questionId) {
      'who' || 'guided_1_audience' => 'who',
      'money_1' => answer.answer.trim() == 'まずは無料で広げたい' ? null : 'who',
      'why' ||
      'guided_1_obstacle' ||
      'guided_1_scene' ||
      'user_1' ||
      'user_3' ||
      'deep_1' => 'why',
      'what' || 'deep_2' || 'user_2' => 'what',
      'how' || 'money_2' || 'money_3' || 'tech_3' || 'deep_4' => 'how',
      'next' || 'guided_1_test' || 'tech_2' || 'deep_5' => 'nextStep',
      _ => null,
    };
  }

  static String? _questionTextField(QaEntry answer) {
    if (answer.contrarian) return null;
    final topic = _cleanQuestionTopic(answer);
    for (final (field, pattern) in _questionFieldPatterns) {
      if (pattern.hasMatch(topic)) return field;
    }
    return null;
  }

  static bool _isKnownLocalChoice(QaEntry answer, String text) =>
      answer.source == AnswerSource.local &&
      (answer.choices?.contains(text) ?? false);

  static bool _hasPositiveIntent(FollowUpFocus focus, String text) {
    final topic = _trialTopics[focus];
    if (topic == null ||
        (focus == FollowUpFocus.findInformation &&
            _refusedLookup.hasMatch(text))) {
      return false;
    }
    return text
        .split(RegExp(r'[。！？!?、，\n]'))
        .any(
          (clause) =>
              topic.hasMatch(clause) &&
              _positiveIntent
                  .allMatches(clause)
                  .any(
                    (match) => !_negatedIntentSuffix.hasMatch(
                      clause.substring(match.end),
                    ),
                  ),
        );
  }

  static String? _decisionField(QaEntry answer, String text, String note) {
    if (_contradictsNote(note, text) ||
        answer.contrarian ||
        _vague.hasMatch(text) ||
        _deferral.hasMatch(text)) {
      return null;
    }
    for (final field in _namedField.entries) {
      if (field.value.hasMatch(text)) return field.key;
    }
    final known = _knownQuestionField(answer);
    if (known != null && _decidedFields.contains(known)) {
      return known;
    }
    final inferred = _questionTextField(answer);
    if (inferred != null && _decidedFields.contains(inferred)) {
      return inferred;
    }
    return null;
  }

  factory ReviewDraftGrounding.fromAnswers(
    List<QaEntry> answers, {
    required int budget,
    String note = '',
  }) {
    final selected = <_AnswerEvidence>[];
    final unresolvedTopics = <_UnresolvedTopic>[];
    final originalNote = note.trim();
    var remaining = budget * 2 ~/ 3;
    var explicitStep = '';
    var guidedTrial = '';
    for (var index = answers.length - 1; index >= 0; index--) {
      final answer = answers[index];
      final text = answer.substantiveAnswer;
      final isDeferral = text.isNotEmpty && _deferral.hasMatch(text);
      if (text.isEmpty || isDeferral) {
        final topic = _cleanQuestionTopic(answer);
        if (topic.isNotEmpty &&
            topic.length <= 500 &&
            !_controlCharacter.hasMatch(topic) &&
            !topic.contains('```')) {
          unresolvedTopics.add((
            field: _knownQuestionField(answer) ?? _questionTextField(answer),
            topic: topic,
          ));
        }
        if (text.isEmpty) continue;
      }
      // 通常のAI質問のIDは生成任せ。軸があるアプリ発行の質問だけを使う。
      final focus = answer.axis == null
          ? null
          : FollowUpFocus.fromQuestionId(answer.questionId);
      if (text.length > 500 ||
          _controlCharacter.hasMatch(text) ||
          text.contains('```')) {
        continue;
      }
      final candidateField = _knownQuestionField(answer) ?? _questionTextField(answer);
      final isProblemField = candidateField == 'why';
      final couldChangeMeaning = isProblemField
          ? (isDeferral || _caveat.hasMatch(text) || _example.hasMatch(text))
          : (isDeferral ||
                _uncertain.hasMatch(text) ||
                _negated.hasMatch(text) ||
                _example.hasMatch(text));
      final isTrialAnswer =
          focus != null ||
          answer.questionId.startsWith('guided_2_') ||
          answer.axis == 'test';
      final contradicts = _contradictsNote(originalNote, text);
      final isExplicitStep =
          !couldChangeMeaning &&
          !contradicts &&
          !_vague.hasMatch(text) &&
          !answer.contrarian &&
          (answer.questionId == 'next' ||
              answer.questionId == 'deep_5' ||
              _explicitTrial.hasMatch(text));
      if (isExplicitStep && explicitStep.isEmpty) explicitStep = text;
      if (focus != null &&
          guidedTrial.isEmpty &&
          text.length <= 120 &&
          !contradicts &&
          !_refusedTrial.hasMatch(text) &&
          !_example.hasMatch(text) &&
          (focus.choicesFor(answer.axis).contains(text) ||
              _hasPositiveIntent(focus, text))) {
        guidedTrial = '試す候補：${focus.trial}\n回答原文「$text」';
      } else if ((answer.questionId == 'guided_1_test' ||
              answer.questionId == 'tech_2') &&
          guidedTrial.isEmpty &&
          text.length <= 120 &&
          !contradicts &&
          !isDeferral &&
          !_vague.hasMatch(text) &&
          !_refusedTrial.hasMatch(text) &&
          !_example.hasMatch(text) &&
          (OpeningFocus.test.choices.contains(text) ||
              _isKnownLocalChoice(answer, text) ||
              (!_caveat.hasMatch(text) && !_negated.hasMatch(text)))) {
        guidedTrial = text;
      }
      final estimatedLength = text.runes.length + 50;
      if (estimatedLength > remaining || isExplicitStep) continue;
      final field = isTrialAnswer || couldChangeMeaning
          ? null
          : _decisionField(answer, text, originalNote);
      selected.add((
        id: 'a${index + 1}',
        text: text,
        field: field,
        isDeferral: isDeferral,
      ));
      remaining -= estimatedLength;
    }
    return ReviewDraftGrounding._(
      selected.reversed.toList(),
      unresolvedTopics.reversed.toList(),
      explicitStep.isEmpty ? guidedTrial : explicitStep,
    );
  }

  String get promptEvidence => _evidence.isEmpty
      ? '（この予算で選べる回答原文はありません）'
      : [
          for (final item in _evidence)
            '${item.id} [${item.field ?? "openQuestions"}]: ${item.text}',
        ].join('\n');

  PlanMemo build({
    required int version,
    DateTime? now,
    Map<String, String> selection = const {},
  }) {
    String resolve(String key) {
      final id = selection[key];
      for (final item in _evidence) {
        if (item.id == id && (item.field ?? 'openQuestions') == key) {
          return item.text;
        }
      }
      return '';
    }

    return PlanMemo(
      what: resolve('what'),
      who: resolve('who'),
      why: resolve('why'),
      how: resolve('how'),
      nextStep: _nextStep,
      openQuestions: resolve('openQuestions'),
      createdAt: now ?? DateTime.now(),
      version: version,
    );
  }

  PlanMemo buildLocal({required int version, DateTime? now}) {
    final decided = <String, String>{};
    for (final item in _evidence) {
      if (item.field != null) {
        decided[item.field!] = item.text;
      }
    }
    final openItems = <String>[];
    void addOpen(String text) {
      final trimmed = text.trim();
      if (trimmed.isEmpty || openItems.contains(trimmed)) return;
      openItems.add(trimmed);
    }

    for (final item in _evidence) {
      if (item.field != null || item.isDeferral) continue;
      if (_nextStep.isNotEmpty &&
          (_nextStep == item.text || _nextStep.contains('回答原文「${item.text}」'))) {
        continue;
      }
      addOpen(item.text);
    }
    for (final unresolved in _unresolvedTopics) {
      final field = unresolved.field;
      final resolved = field == 'nextStep'
          ? _nextStep.isNotEmpty
          : field != null && (decided[field]?.isNotEmpty ?? false);
      if (!resolved) {
        addOpen(unresolved.topic);
      }
    }

    return PlanMemo(
      what: decided['what'] ?? '',
      who: decided['who'] ?? '',
      why: decided['why'] ?? '',
      how: decided['how'] ?? '',
      nextStep: _nextStep,
      openQuestions: openItems.join('\n'),
      createdAt: now ?? DateTime.now(),
      version: version,
    );
  }
}
