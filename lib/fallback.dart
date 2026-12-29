import 'dig_mode.dart';
import 'first_dig.dart';
import 'models.dart';
import 'prompts.dart';
import 'review_draft_grounding.dart';

/// APIキー未設定／オフラインでも深掘りが成立するための
/// 組み込み定型質問セット（5問＝1セッション分）。
/// 質問IDはメモ型の各欄に対応する。
class FallbackQuestions {
  /// 初回に必ず聞く固定質問（1問目＝思いついたきっかけ、2問目＝どんな体験にしたいか）。
  /// 質問文は固定し、選択肢だけを AI がメモと回答に即して作る。
  /// AI が使えないときはここの定型選択肢を使う（根拠がないので推奨は付けない）。
  static const DigQuestion originQuestion = DigQuestion(
    id: 'origin',
    axis: 'why',
    text: 'このアイデアを思いついたきっかけは？',
    choices: ['自分が実際に困ったことがあった', '今のやり方を不便に感じた', 'こんな仕組みがあったら嬉しいと思った'],
  );
  static const DigQuestion experienceQuestion = DigQuestion(
    id: 'why',
    axis: 'why',
    text: 'どんな体験にしたい？',
    choices: ['困ったときにすぐ助かる', '無理なく楽しく続けられる', '自分の変化や成長がわかる'],
  );

  /// 3問目。きっかけの奥にある、自分で作りたい理由を聞く。
  static const DigQuestion motiveQuestion = DigQuestion(
    id: 'motive',
    axis: 'why',
    text: 'どうして自分で作りたいと思った？',
    choices: ['もう同じ思いをしたくない', '同じことで困っている人を助けたい', 'あったら毎日が楽しくなる'],
  );
  static const DigQuestion targetQuestion = DigQuestion(
    id: 'who',
    axis: 'who',
    text: '誰に使ってほしい？',
    choices: ['自分と同じことで困っている人', 'その分野をこれから始める人', '忙しくて時間がない人'],
  );

  /// 「別の質問」で固定質問を出し直すときの予備の選択肢。
  static const List<String> originAltChoices = [
    '身近な人が困っているのを見た',
    '今あるアプリでは物足りなかった',
    'ふとした場面で試してみたいと思った',
  ];
  static const List<String> experienceAltChoices = [
    '面倒な手間が消えて楽になる',
    '新しい発見や気づきがある',
    '誰かと一緒に楽しめる',
  ];
  static const List<String> motiveAltChoices = [
    '今あるものでは満足できない',
    '身近な人に喜んでほしい',
    '自分の手で形にしてみたい',
  ];
  static const List<String> targetAltChoices = [
    '趣味をもっと楽しみたい人',
    '仕事や作業をスムーズにしたい人',
    '家族や身近な人',
  ];

  /// 初回セッションの何問目かを [context] から決め、固定質問を返す。
  /// 1問目＝思いついたきっかけ、2問目＝どんな体験にしたいか、3問目＝自分で作りたい理由。
  /// 除外指定（別の質問）が同じ固定質問なら、選択肢だけを予備セットへ差し替える。
  static DigQuestion fixedOpening(FirstDigContext context) {
    final base = context.firstAnswer == null
        ? originQuestion
        : context.secondAnswer == null
        ? experienceQuestion
        : motiveQuestion;
    if (context.excludedQuestion?.id != base.id) return base;
    final alt = switch (base.id) {
      'origin' => originAltChoices,
      'motive' => motiveAltChoices,
      _ => experienceAltChoices,
    };
    if (alt.toSet().containsAll(context.excludedQuestion!.choices)) {
      return base;
    }
    return DigQuestion(
      id: base.id,
      text: base.text,
      choices: alt,
      axis: base.axis,
    );
  }

  /// きっかけへの答えを質問の前に引用する。まだ答えがなければそのまま返す。
  static DigQuestion withOriginQuote(DigQuestion q, FirstDigContext context) {
    final quote = quoteOf(context.substantiveAnswer);
    if (quote.isEmpty) return q;
    return DigQuestion(
      id: q.id,
      text: '「$quote」\n${q.text}',
      choices: q.choices,
      axis: q.axis,
      isContrarian: q.isContrarian,
      source: q.source,
    );
  }

  /// 本人の言葉を1〜2行に収める。長いときは、気持ちが出やすい最後の一文を使う。
  static String quoteOf(String answer) {
    const max = 45;
    String clean(String s) => s
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('「', '『')
        .replaceAll('」', '』')
        .replaceFirst(RegExp(r'[。．]+$'), '')
        .trim();
    final whole = clean(answer);
    if (whole.runes.length <= max) return whole;
    final last = clean(
      whole
          .split(RegExp(r'(?<=[。！？!?])'))
          .lastWhere((s) => s.trim().isNotEmpty, orElse: () => whole),
    );
    if (last.runes.length <= max) return last;
    return '${String.fromCharCodes(last.runes.take(max - 1))}…';
  }

  static const List<DigQuestion> questions = [
    originQuestion,
    experienceQuestion,
    motiveQuestion,
    targetQuestion,
    DigQuestion(
      id: 'what',
      text: 'アプリの形はどれが近い？',
      choices: ['サッと記録する', '毎日開く相棒', '作る・編集する道具'],
    ),
    DigQuestion(
      id: 'how',
      text: 'どうやって助ける？',
      choices: ['自動でやってくれる', '知らせて支える', '見える化で気づかせる'],
    ),
    DigQuestion(
      id: 'next',
      text: '最初の一歩はどれ？',
      choices: ['まず自分が毎日使う', '知り合いに試してもらう', '似たアプリを調べる'],
    ),
  ];

  /// 初回の3問は固定質問（きっかけ→どんな体験にしたいか→自分で作りたい理由）に統一する。
  /// 旧来の観点分類（OpeningFocus 等）は、過去セッションの保存データの
  /// 解釈のために first_dig.dart 側に残してある。
  static DigQuestion firstDig(
    FirstDigContext context,
    DigStyle style,
    DigViewpoint viewpoint,
  ) {
    return withOriginQuote(styled(fixedOpening(context), style), context);
  }

  /// 回答済み件数の次に出す質問。全部答えたら null。
  static DigQuestion? nextAfter(int answeredCount) {
    if (answeredCount < 0 || answeredCount >= questions.length) return null;
    return questions[answeredCount];
  }

  /// 逆張り質問の固定文（v0.2 項目3）。定型では2周目以降の4問目に出す（R-01）。
  static const DigQuestion contrarianQuestion = DigQuestion(
    id: 'contrarian',
    text: 'このアイデアが失敗するとしたら、何が原因だと思う？',
    choices: ['需要がない', '作りきれない', '続けられない'],
    isContrarian: true,
  );

  /// 視点別の定型質問セット（R-03）。定型モードでも視点選択を次の質問へ反映する。
  static const Map<DigViewpoint, List<DigQuestion>> viewpointQuestions = {
    DigViewpoint.money: [
      DigQuestion(
        id: 'money_1',
        text: 'このアプリにお金を払うとしたら、誰が一番払いそう？',
        choices: ['使う本人', 'お店や会社', 'まずは無料で広げたい'],
      ),
      DigQuestion(
        id: 'money_2',
        text: '続けるための仕組みはどれが近そう？',
        choices: ['買い切りでシンプルに', '月額でコツコツ', '基本無料＋追加機能'],
      ),
      DigQuestion(
        id: 'money_3',
        text: '無料のままでも価値を届けるなら、どこを工夫したい？',
        choices: ['広告を控えめに入れる', '自分の実績にする', 'まず検証だけ割り切る'],
      ),
    ],
    DigViewpoint.tech: [
      DigQuestion(
        id: 'tech_1',
        text: '作るときに一番むずかしそうな部分はどこ？',
        choices: ['データ保存や同期', 'AIや外部API連携', '使い心地・画面の設計'],
      ),
      DigQuestion(
        id: 'tech_2',
        text: '最初の試作はどのくらいの範囲に絞れそう？',
        choices: ['画面1〜2枚の最小版', '今ある技術だけで1週間', 'まず紙やメモで試す'],
      ),
      DigQuestion(
        id: 'tech_3',
        text: '既存の仕組みで楽できそうなところは？',
        choices: ['端末内保存だけで済ませる', '既存APIやライブラリを使う', '手作業を少し残して始める'],
      ),
    ],
    DigViewpoint.user: [
      DigQuestion(
        id: 'user_1',
        text: '使う人は、1日のどのタイミングで開きたくなりそう？',
        choices: ['朝や移動中のすきま時間', '困ったその瞬間すぐ', '夜にゆっくり振り返るとき'],
      ),
      DigQuestion(
        id: 'user_2',
        text: '初めて開いた人が「これいいな」と思う瞬間は？',
        choices: ['3秒で入力が終わったとき', '自分の状態が見えたとき', '迷わず次の一歩が分かったとき'],
      ),
      DigQuestion(
        id: 'user_3',
        text: '使う人が途中でやめてしまいそうな理由は？',
        choices: ['入力が面倒になる', '開くきっかけを忘れる', '変化や手応えが見えない'],
      ),
    ],
  };

  /// 2周目以降の定型深掘り質問（基本5問の繰り返しを防ぐ）。
  static const List<DigQuestion> deepeningQuestions = [
    DigQuestion(
      id: 'deep_1',
      text: '一番最初に使ってもらう場面を1つだけ選ぶなら？',
      choices: ['朝の準備中', '仕事や作業の合間', '寝る前の5分'],
    ),
    DigQuestion(
      id: 'deep_2',
      text: '似たアプリや今のやり方と比べて、ここだけは違う点は？',
      choices: ['とにかく速く終わる', '自分の好みに寄り添う', '余計な機能がない'],
    ),
    DigQuestion(
      id: 'deep_3',
      text: '最初のバージョンで、あえて入れない機能は？',
      choices: ['ログインや同期', '細かい設定やカスタマイズ', 'SNS共有や通知'],
    ),
    DigQuestion(
      id: 'deep_4',
      text: '使い続けてもらうための小さな工夫は？',
      choices: ['前回の続きがすぐ見える', '少し進むだけで変化が出る', '毎日でなくても責めない'],
    ),
    DigQuestion(
      id: 'deep_5',
      text: '1週間後に試作品ができたら、誰に最初に見せたい？',
      choices: ['まず自分だけで使い込む', '身近な友人・家族', 'SNSやコミュニティで公開'],
    ),
  ];

  /// 上司モード用の前置き（v0.2 項目1）。質問の骨格と選択肢は共通で、
  /// boss のときだけ各質問の前置きを詰める調子に差し替える。
  static const Map<String, String> _bossPrefixes = {
    'origin': '原点を確かめよう。',
    'who': '対象をはっきりさせよう。',
    'why': '体験の芯を決めよう。',
    'motive': '理由をもう一段掘ろう。',
    'what': '形を決めよう。',
    'how': '実現方法を詰めよう。',
    'next': '次の一手を決めよう。',
    'contrarian': '甘い前提を疑おう。',
  };

  /// スタイルに合わせて質問を返す。friend はそのまま、boss は前置きを付ける。
  static DigQuestion styled(DigQuestion q, DigStyle style) {
    if (style == DigStyle.friend) return q;
    final prefix = _bossPrefixes[q.id] ?? '詰めよう。';
    return DigQuestion(
      id: q.id,
      text: '$prefix${q.text}',
      choices: q.choices,
      axis: q.axis,
      isContrarian: q.isContrarian,
    );
  }

  // ---- 定型経路の個別化（アイデアごとに質問・選択肢へ中身を反映する） ----

  static const List<String> _defaultFormChoices = [
    'サッと記録する',
    '毎日開く相棒',
    '作る・編集する道具',
  ];

  // 先に当たった系統を使う（順序は固定）。末尾は「アプリ」へ自然に続く形にする。
  static final List<(RegExp, List<String>)> _formThemes = [
    (
      RegExp(r'作る|作った|編集|デザイン|写真|音楽|絵|描|文章|動画|創作|イラスト'),
      ['作って編集できる', '作品を並べて眺められる', '誰かと一緒に作れる'],
    ),
    (
      RegExp(r'探|おすすめ|レシピ|旅|お店|選ぶ|選び|比べ|候補'),
      ['候補を絞り込める', 'おすすめを教えてくれる', '比べて選べる'],
    ),
    (
      RegExp(r'習慣|続け|毎日|運動|筋トレ|ダイエット|睡眠|勉強|学習|練習'),
      ['毎日ひらいて続けられる', '進み具合が見える', '少しずつ練習できる'],
    ),
    (
      RegExp(r'記録|メモ|日記|ログ|管理|家計|在庫|買い物'),
      ['サッと記録して見返せる', '整理して管理できる', '集めたものを眺められる'],
    ),
  ];

  /// 本人の言葉（タイトル・元メモ・自由入力の回答）だけから題材を読む。
  /// 選択肢チップの文面は定型なので、題材の判定には使わない。
  static List<String> formChoicesFor({
    required String title,
    String note = '',
    List<QaEntry> history = const [],
  }) {
    final source = [
      title,
      note,
      for (final a in history)
        if (a.substantiveAnswer.isNotEmpty &&
            !(a.choices?.contains(a.answer) ?? false))
          a.answer,
    ].join('\n');
    for (final (pattern, choices) in _formThemes) {
      if (pattern.hasMatch(source)) return choices;
    }
    return _defaultFormChoices;
  }

  /// 最初の一歩の選択肢。アイデアの題名を入れ、急かす語は使わない。
  static List<String> nextChoicesFor(String title) {
    final t = _clip(title, 12, ellipsis: true) ?? 'このアイデア';
    return ['「$t」を、まず自分で使ってみる', '「$t」のことを知り合いに話してみる', '「$t」に近いアプリを調べてみる'];
  }

  /// 引用に使える短い文字列にする。切ると意味が変わりそうなら null（引用しない）。
  static String? _clip(String raw, int max, {bool ellipsis = false}) {
    var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    text = text.replaceAll('「', '『').replaceAll('」', '』');
    if (!ellipsis) {
      final stop = text.indexOf(RegExp(r'[、。！？!?]'));
      if (stop > 0) text = text.substring(0, stop);
    }
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) return null;
    final runes = text.runes.toList();
    if (runes.length <= max) return text;
    if (!ellipsis) return null;
    return '${String.fromCharCodes(runes.take(max))}…';
  }

  /// 質問の前に置く1行。題名があれば題名だけを短く引用する。
  /// 題名が使えないときだけ、直前の回答を1つ引用する。
  static String contextLine(String title, List<QaEntry> history) {
    final t = _clip(title, 16, ellipsis: true);
    if (t != null) return '「$t」について';
    String? last;
    for (var i = history.length - 1; i >= 0; i--) {
      if (history[i].substantiveAnswer.isEmpty) continue;
      last = _clip(history[i].substantiveAnswer, 20);
      break;
    }
    if (last == null) return '';
    return '「$last」を思い浮かべながら';
  }

  /// 定型経路で出す質問を、アイデアの中身に合わせて個別化する。
  /// 質問本文とIDは保ち、本文の前に引用の1行を足す。
  static DigQuestion personalized(
    DigQuestion q, {
    required String title,
    String note = '',
    required List<QaEntry> history,
    required DigStyle style,
  }) {
    var base = q;
    if (q.id == 'what') {
      base = DigQuestion(
        id: q.id,
        text: q.text,
        choices: formChoicesFor(title: title, note: note, history: history),
        axis: q.axis,
      );
    } else if (q.id == 'next') {
      base = DigQuestion(
        id: q.id,
        text: q.text,
        choices: nextChoicesFor(title),
        axis: q.axis,
      );
    }
    final styledQ = styled(base, style);
    final lead = contextLine(title, history);
    if (lead.isEmpty) return styledQ;
    return DigQuestion(
      id: styledQ.id,
      text: '$lead\n${styledQ.text}',
      choices: styledQ.choices,
      axis: styledQ.axis,
      isContrarian: styledQ.isContrarian,
    );
  }
}

/// 回答群から企画メモの型をローカルで整形する（AIなし版）。
class LocalMemoBuilder {
  static PlanMemo build({
    required String title,
    String note = '',
    required List<QaEntry> answers,
    required int version,
    DateTime? now,
    bool reviewDraft = false,
  }) {
    final slots = <String, String>{};
    final selectionIds = <String, List<String>>{};
    void addSelection(String field, String id) {
      final list = selectionIds.putIfAbsent(field, () => <String>[]);
      if (!list.contains(id)) list.add(id);
    }

    for (final question in FallbackQuestions.questions) {
      for (var index = answers.length - 1; index >= 0; index--) {
        final entry = answers[index];
        if (!_matchesTemplate(entry, question) ||
            entry.undecided ||
            entry.answer.trim().isEmpty) {
          continue;
        }
        if (reviewDraft) {
          if (entry.substantiveAnswer.isEmpty) continue;
          final field = switch (question.id) {
            'next' => 'nextStep',
            'origin' || 'motive' => 'why',
            _ => question.id,
          };
          addSelection(field, 'a${index + 1}');
        } else {
          slots[question.id] = entry.answer;
        }
        break;
      }
    }
    if (reviewDraft) {
      // きっかけ・目指す体験・作りたい理由の3問以外は最新1件に絞る。
      final whyTemplateIds = List<String>.of(selectionIds['why'] ?? const []);
      for (var index = answers.length - 1; index >= 0; index--) {
        final entry = answers[index];
        if (entry.substantiveAnswer.isEmpty) continue;
        final field = switch (entry.axis) {
          'audience' || 'who' => 'who',
          'scene' || 'what' => 'what',
          'obstacle' || 'origin' || 'why' => 'why',
          'approach' || 'how' => 'how',
          _ => null,
        };
        if (field == null) continue;
        final id = 'a${index + 1}';
        if (field == 'why') {
          if (whyTemplateIds.isEmpty) {
            final list = selectionIds.putIfAbsent('why', () => <String>[]);
            if (list.length < 2 && !list.contains(id)) list.insert(0, id);
          } else if (!whyTemplateIds.contains(id) &&
              const {'origin', 'why', 'motive'}.contains(entry.questionId)) {
            addSelection('why', id);
          }
        } else if (!selectionIds.containsKey(field)) {
          addSelection(field, id);
        }
      }
      final selection = <String, String>{
        for (final entry in selectionIds.entries)
          entry.key:
              (List<String>.of(entry.value)..sort(
                    (a, b) =>
                        int.parse(a.substring(1))
                            .compareTo(int.parse(b.substring(1))),
                  ))
                  .join(','),
      };
      final grounded = ReviewDraftGrounding.fromAnswers(
        answers,
        budget: Prompts.standardBudget,
        note: note,
      ).build(version: version, now: now, selection: selection);
      return _separateExperience(
        _complete(grounded, title),
        title: title,
        note: note,
        answers: answers,
      );
    }

    String slot(String id) => slots[id] ?? '';

    final form = slot('what');
    final what = form.isEmpty
        ? title
        : (title.contains('アプリ') || form.contains('アプリ'))
        ? '「$title」— $form'
        : '「$title」— $formアプリ';

    final origin = slot('origin');
    final experience = slot('why');
    final why = switch ((origin.isNotEmpty, experience.isNotEmpty)) {
      (true, true) when origin != experience =>
        RegExp(r'[。！？!?]$').hasMatch(origin)
            ? '$origin$experience'
            : '$origin。$experience',
      (true, _) => origin,
      (false, true) => experience,
      (false, false) => '（まだ掘れていない）',
    };

    return PlanMemo(
      what: what,
      who: slot('who').isEmpty ? '（まだ掘れていない）' : slot('who'),
      why: why,
      how: slot('how').isEmpty ? '（まだ掘れていない）' : slot('how'),
      nextStep: slot('next').isEmpty ? '続きを深掘りする' : slot('next'),
      createdAt: now ?? DateTime.now(),
      version: version,
    );
  }

  /// 「どんな体験にしたい？」の答えを、「なぜ」とは別の欄に置く。
  static PlanMemo _separateExperience(
    PlanMemo memo, {
    required String title,
    required String note,
    required List<QaEntry> answers,
  }) {
    final index = answers.lastIndexWhere(
      (entry) =>
          _matchesTemplate(entry, FallbackQuestions.experienceQuestion) &&
          entry.substantiveAnswer.isNotEmpty,
    );
    if (index < 0) return memo;
    final experience = answers[index].substantiveAnswer;
    // 迷いのある答えは「未確認のこと」に入っているので、移さない。
    if (!memo.why.contains(experience)) return memo;
    final rest = build(
      title: title,
      note: note,
      answers: [...answers]..removeAt(index),
      version: memo.version,
      now: memo.createdAt,
      reviewDraft: true,
    );
    return memo.copyWith(why: rest.why, experience: experience);
  }

  static const suggestedStep = '次に「これがあれば」と思った瞬間を、その場で1行だけ書き留めてみる';

  /// 題名と最初の一歩を添え、読めば動き出せるメモにする。
  static PlanMemo _complete(PlanMemo memo, String title) {
    final needsStep = memo.nextStep.isEmpty;
    return memo.copyWith(
      what: memo.what.isEmpty ? title.trim() : memo.what,
      nextStep: needsStep ? suggestedStep : memo.nextStep,
      suggested: {if (needsStep) 'nextStep'},
    );
  }

  /// 前の版で決めた欄のうち、今回答えなかったものを引き継ぐ。
  /// 続きを掘ったら前より空になった、とならないようにする。
  static PlanMemo carryOver(PlanMemo memo, PlanMemo previous, String title) {
    final suggested = {...?memo.suggested};
    final reworded = {...memo.reworded};
    String keep(String field, {bool unset = false}) {
      final current = memo.fieldText(field);
      final before = previous.fieldText(field);
      if ((current.trim().isNotEmpty && !unset) ||
          before.trim().isEmpty ||
          before == '（まだ掘れていない）' ||
          before == '続きを深掘りする') {
        return current;
      }
      suggested.remove(field);
      if (previous.isSuggested(field) || previous.suggestionsUnknown) {
        suggested.add(field);
      }
      if (previous.reworded.contains(field)) reworded.add(field);
      return before;
    }

    return memo.copyWith(
      catchCopy: keep('catch'),
      what: keep('what', unset: memo.what == title.trim()),
      who: keep('who'),
      why: keep('why'),
      how: keep('how'),
      features: keep('features'),
      scope: keep('scope'),
      value: keep('value'),
      experience: keep('experience'),
      nextStep: keep('nextStep', unset: memo.isSuggested('nextStep')),
      suggested: suggested,
      reworded: reworded,
    );
  }

  // 生成された質問の ID は任意。旧データでは定型の本文と一致する場合だけ使う。
  static bool _matchesTemplate(QaEntry entry, DigQuestion question) {
    if (entry.questionId != question.id || entry.contrarian) return false;
    if (entry.source != null && entry.source != AnswerSource.local) {
      return false;
    }
    final plain = question.text;
    final boss = FallbackQuestions.styled(question, DigStyle.boss).text;
    if (entry.question == plain || entry.question == boss) return true;
    // 引用の1行を前に足した個別化質問（本文は定型のまま）。
    return entry.question.contains('\n') &&
        (entry.question.endsWith('\n$plain') ||
            entry.question.endsWith('\n$boss'));
  }
}
