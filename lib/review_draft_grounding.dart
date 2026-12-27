import 'first_dig.dart';
import 'models.dart';

typedef _AnswerEvidence = ({
  String id,
  String text,
  String? field,
  String question,
});

/// 本人の完全な回答だけを選択肢として渡し、AIの指定を原文に置き換える。
class ReviewDraftGrounding {
  final List<_AnswerEvidence> _evidence;
  final String _nextStep;

  /// 本人が次の一歩として答えた原文。AIの応答にかかわらず残す。
  final String _explicitStep;

  ReviewDraftGrounding._(this._evidence, this._nextStep, this._explicitStep);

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
      r'^(?:きっかけ|困りごと|解決する課題|目的|理由|why)(?:は|[:：])\s*[^\s。！？!?]',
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

  /// アプリが聞いた「きっかけ・体験・作りたい理由・使う人」。
  /// 「続かない」「〜したい」「〜けど」も答えそのものなので、迷いの語だけを見る。
  static const _personalQuestions = {'origin', 'why', 'motive', 'who'};
  static final _undecidedPersonal = RegExp(
    r'[？?]|(?:まだ|よく)(?:わか|分か)ら|未定|未確認|たぶん|おそらく|かもしれ|かも(?:$|[。！!])|検討中',
  );

  static bool _isPersonal(QaEntry answer) =>
      _personalQuestions.contains(answer.questionId) &&
      const {'why', 'who'}.contains(answer.axis);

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

  static String? _axisField(String? axis) => switch (axis) {
    'audience' || 'who' => 'who',
    'scene' || 'what' => 'what',
    'obstacle' || 'origin' || 'why' => 'why',
    'approach' || 'how' => 'how',
    _ => null,
  };

  static String? _decisionField(QaEntry answer, String text, String note) {
    final axisField = _axisField(answer.axis);
    if (axisField != null) return axisField;
    if (note.isNotEmpty && note != text) return null;
    final id = answer.questionId;
    if (_decidedFields.contains(id) && _isKnownLocalChoice(answer, text)) {
      return id;
    }
    for (final field in _namedField.entries) {
      if (field.value.hasMatch(text)) return field.key;
    }
    return null;
  }

  factory ReviewDraftGrounding.fromAnswers(
    List<QaEntry> answers, {
    required int budget,
    String note = '',
  }) {
    final selected = <_AnswerEvidence>[];
    final originalNote = note.trim();
    var remaining = budget * 2 ~/ 3;
    var explicitStep = '';
    var guidedTrial = '';
    for (var index = answers.length - 1; index >= 0; index--) {
      final answer = answers[index];
      final text = answer.substantiveAnswer;
      if (text.isEmpty) continue;
      // 通常のAI質問のIDは生成任せ。軸があるアプリ発行の質問だけを使う。
      final focus = answer.axis == null
          ? null
          : FollowUpFocus.fromQuestionId(answer.questionId);
      if (text.length > 500 ||
          _controlCharacter.hasMatch(text) ||
          text.contains('```')) {
        continue;
      }
      final couldChangeMeaning = _isPersonal(answer)
          ? _undecidedPersonal.hasMatch(text)
          : _uncertain.hasMatch(text) ||
                _negated.hasMatch(text) ||
                _example.hasMatch(text);
      final isTrialAnswer =
          focus != null ||
          answer.questionId.startsWith('guided_2_') ||
          answer.axis == 'test';
      final isExplicitStep =
          !couldChangeMeaning &&
          ((answer.questionId == 'next' && _isKnownLocalChoice(answer, text)) ||
              _explicitTrial.hasMatch(text));
      if (isExplicitStep && explicitStep.isEmpty) explicitStep = text;
      if (focus != null &&
          guidedTrial.isEmpty &&
          text.length <= 120 &&
          !_refusedTrial.hasMatch(text) &&
          !_example.hasMatch(text) &&
          (focus.choicesFor(answer.axis).contains(text) ||
              _hasPositiveIntent(focus, text))) {
        guidedTrial = '試す候補：${focus.trial}\n回答原文「$text」';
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
        question: answer.question,
      ));
      remaining -= estimatedLength;
    }
    return ReviewDraftGrounding._(
      selected.reversed.toList(),
      explicitStep.isEmpty ? guidedTrial : explicitStep,
      explicitStep,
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
    final used = <String>{};
    String resolve(String key) {
      final raw = selection[key];
      if (raw == null || raw.isEmpty) return '';
      final ids = raw
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final parts = <String>[];
      for (final id in ids) {
        for (final item in _evidence) {
          if (item.id == id && (item.field ?? 'openQuestions') == key) {
            used.add(item.id);
            if (!parts.contains(item.text)) parts.add(item.text);
          }
        }
      }
      if (parts.isEmpty) return '';
      final buf = StringBuffer(parts.first);
      for (var i = 1; i < parts.length; i++) {
        if (!RegExp(r'[。！？!?\n]$').hasMatch(buf.toString())) buf.write('。');
        buf.write(parts[i]);
      }
      return buf.toString();
    }

    final what = resolve('what');
    final who = resolve('who');
    final why = resolve('why');
    final how = resolve('how');
    // 未確認のことの指定がなければ、どの欄にも入らなかった本人の回答を
    // 質問と並べて残す。欄が決まらない回答を黙って落とさない。
    final open = selection.containsKey('openQuestions')
        ? resolve('openQuestions')
        : [
            for (final item in _evidence)
              if (!used.contains(item.id)) _withQuestion(item),
          ].join('\n');

    return PlanMemo(
      what: what,
      who: who,
      why: why,
      how: how,
      nextStep: _nextStep,
      openQuestions: open,
      createdAt: now ?? DateTime.now(),
      version: version,
    );
  }

  /// AIが書いた文を、一致する回答の原文へ置き換える。
  /// 一致しない文は未確認のことへ回し、決まった欄には入れない。
  PlanMemo replaceModelText(PlanMemo draft) {
    final placed = {'what': '', 'who': '', 'why': '', 'how': ''};
    final open = <String>[];
    final used = <String>{};

    _AnswerEvidence? match(String text) {
      for (final item in _evidence) {
        if (used.contains(item.id)) continue;
        if (_sameWording(item.text, text)) return item;
      }
      return null;
    }

    void take(String modelText) {
      final trimmed = modelText.trim();
      if (trimmed.isEmpty) return;
      // 次の一歩に残す原文の写しは、ほかの欄へ重ねない。
      if (_isPartOfExplicitStep(trimmed)) return;
      final item = match(trimmed);
      if (item == null) {
        open.add(trimmed);
        return;
      }
      used.add(item.id);
      final field = item.field;
      if (field != null &&
          placed.containsKey(field) &&
          placed[field]!.isEmpty) {
        placed[field] = item.text;
      } else {
        open.add(item.text);
      }
    }

    take(draft.what);
    take(draft.who);
    take(draft.why);
    take(draft.how);
    take(draft.openQuestions ?? '');

    var next = _explicitStep;
    final modelNext = draft.nextStep.trim();
    if (next.isNotEmpty) {
      take(modelNext);
    } else if (modelNext.isNotEmpty) {
      if (_nextStep.isNotEmpty && _sameWording(_nextStep, modelNext)) {
        next = _nextStep;
      } else {
        final item = match(modelNext);
        if (item == null) {
          open.add(modelNext);
        } else {
          used.add(item.id);
          final field = item.field;
          if (field != null &&
              placed.containsKey(field) &&
              placed[field]!.isEmpty) {
            placed[field] = item.text;
          } else {
            open.add(item.text);
          }
        }
      }
    }

    return PlanMemo(
      what: placed['what']!,
      who: placed['who']!,
      why: placed['why']!,
      how: placed['how']!,
      nextStep: next,
      openQuestions: open.join('\n'),
      createdAt: draft.createdAt,
      version: draft.version,
      source: draft.source,
      input: draft.input,
    );
  }

  /// 回答を、どの質問への答えかが分かる1行にする。
  static String _withQuestion(_AnswerEvidence item) {
    final lines = item.question
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) return item.text;
    return '${lines.last} → ${item.text}';
  }

  bool _isPartOfExplicitStep(String text) =>
      _explicitStep == text ||
      (text.runes.length >= 4 && _explicitStep.contains(text));

  static bool _sameWording(String original, String model) {
    final left = original.trim();
    final right = model.trim();
    if (left.isEmpty || right.isEmpty) return false;
    if (left == right) return true;
    if (right.runes.length >= 4 && left.contains(right)) return true;
    if (left.runes.length >= 4 && right.contains(left)) return true;
    return false;
  }
}
