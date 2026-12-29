import 'dart:convert';

import 'dig_mode.dart';
import 'first_dig.dart';
import 'models.dart';
import 'review_draft_grounding.dart';

/// Gemini へ渡すプロンプト生成と、応答JSONの解釈（純ロジック寄り）。
class Prompts {
  /// 言葉づかいの共通指示。質問・選択肢・企画メモ・コンセプト・名前候補に適用する。
  static const plainWordsLine =
      '言葉づかいは、誰でもすぐ分かるやさしい日本語かつ正確な表現にすること。'
      '専門用語・ビジネス語・不要なカタカナ語（UX、ペイン、ソリューション、マネタイズ、最適化、担保等）や抽象語は避け、'
      '主語と述語のねじれや助詞の不自然さがない自然な文で具体的に書くこと';

  static const int maxTextLength = 1500;
  static const int maxQuestionLength = 200;

  /// 端末AIの質問文として使う長さの上限（[conciseQuestionText]）。
  static const int maxAiQuestionLength = 80;
  static const int maxChoiceLength = 120;
  static const int standardBudget = 3200;
  static const int nanoBudget = 1550;
  static const int compactNanoBudget = 750;
  static const _memoFields = ['what', 'who', 'why', 'how', 'nextStep'];
  static const _draftFields = [
    'value',
    'experience',
    'catch',
    'what',
    'who',
    'why',
    'how',
    'features',
    'scope',
    'openQuestions',
    'nextStep',
  ];
  static const reviewMemoSchema = {
    'type': 'object',
    'properties': {
      'value': {
        'type': 'string',
        'description': 'アイデアの価値。これがあると使う人の何が変わり、それがなぜ大切か。回答どうしのつながりから、本人がまだ言葉にしていない核心を言い切る（2〜3文）',
      },
      'experience': {
        'type': 'string',
        'description': '目指す体験。使う前の気持ち、使っている瞬間、使ったあとに残る気持ちを1つの場面で描く（2〜4文）',
      },
      'catch': {
        'type': 'string',
        'description': '誰のどんな場面がどう良くなるかが一目で伝わるキャッチコピー（自然な1文・20〜35字目安）',
      },
      'what': {
        'type': 'string',
        'description': '企画の概要。どんなアプリで、使うと何ができるようになるか（2〜3文で具体的に）',
      },
      'who': {
        'type': 'string',
        'description': '使う人と具体的な利用場面。どんな人が、いつ・どこで・どんな状況や気持ちのときに開くか（3〜4文で具体的に）',
      },
      'why': {
        'type': 'string',
        'description': '背景と解きたい困りごと。思いついたきっかけや実体験の不便さ、今のやり方で足りない理由（2〜4文で具体的に）',
      },
      'how': {
        'type': 'string',
        'description':
            '解決の仕組みと工夫。困りごとを無理なく解決する具体的な仕組みと、使う人が迷わないための工夫（3〜4文で具体的に）',
      },
      'features': {
        'type': 'string',
        'description':
            '主な機能と使い方。アプリを開いてから目的を果たすまでの流れと、中心になる機能を「・」の箇条書きまたは段落で具体的に（3〜5項目）',
      },
      'scope': {
        'type': 'string',
        'description':
            'こだわりとあえてやらないこと。使い心地で一番守りたい約束ごとと、最初の版では入れずに割り切る機能（2〜4文で具体的に）',
      },
      'openQuestions': {
        'type': 'string',
        'description': 'まだ判断材料がなく、試作や観察で確かめたい仮説・検討事項（なければ空文字）',
      },
      'nextStep': {
        'type': 'string',
        'description': '作り込む前に今日・今週すぐ手元で試せる具体的な一歩と、そこで何を確かめるか（2〜3文）',
      },
      'basis': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': '本人が答えた内容で書いた項目だけ「項目名=回答から一字一句写した短い引用」。補って書いた項目は入れない',
      },
    },
    'required': _draftFields,
  };

  /// 本人の言葉と、AIが補った提案を見分けるための指示。
  static const basisRule =
      '- 回答の文をつないだだけの項目を作らない。本人の言葉は別の場所にそのまま載るので、ここでは繰り返さず、意味を一段深く言葉にする\n'
      '- きっかけ・目指す体験・作りたい理由に共通する願いを見つけ、value と experience の芯にする。本人の気持ちの強さは弱めず、回答にない事実は作らない\n'
      '- basis: 本人の回答や元メモに直接書かれている内容で書いた項目だけ、"why=回答から一字一句写した短い引用" の形で並べる。'
      'あなたが考えて補った項目は basis に入れない';

  static final _basisIgnored = RegExp(r'[\s　。、．，.,!！?？「」『』"”“]');

  static String _basisText(String text) => text.replaceAll(_basisIgnored, '');

  /// 回答にもとづく欄のうち、本人の言葉そのままではないものを返す。
  /// 一文でも本人が言っていない言い回しがあれば、AIが整えた文として扱う。
  static Set<String> _rewordedFields(
    PlanMemo memo,
    Set<String> suggested, {
    required List<QaEntry> history,
    required String note,
    required String title,
    PlanMemo? latestMemo,
  }) {
    final words = [
      for (final entry in history) _basisText(entry.substantiveAnswer),
      _basisText(note),
      _basisText(title),
      if (latestMemo?.suggested != null)
        for (final field in PlanMemo.suggestableFields)
          if (latestMemo!.originTag(field) == null)
            _basisText(latestMemo.fieldText(field)),
    ];
    bool verbatim(String text) => text
        .split(RegExp(r'[。！？!?\n]'))
        .map((s) => _basisText(s.replaceFirst(RegExp(r'^\s*[・\-]'), '')))
        .every((s) => words.any((own) => own.contains(s)));
    return {
      for (final field in PlanMemo.suggestableFields)
        if (!suggested.contains(field) && !verbatim(memo.fieldText(field)))
          field,
    };
  }

  /// AIが示した引用を本人の言葉と突き合わせ、裏づけのない欄を返す。
  /// 引用がない・写し間違い・短すぎるものは、本人の言葉とは扱わない。
  static Set<String> _unsupportedFields(
    Object? rawBasis,
    PlanMemo memo, {
    required List<QaEntry> history,
    required String note,
    required String title,
    PlanMemo? latestMemo,
  }) {
    final words = [
      for (final entry in history) _basisText(entry.substantiveAnswer),
      _basisText(note),
    ];
    final supported = <String>{};
    for (final item in rawBasis is List ? rawBasis : const []) {
      if (item is! String) continue;
      final split = item.indexOf(RegExp(r'[=＝:：]'));
      if (split < 0) continue;
      final field = item.substring(0, split).trim();
      final quote = _basisText(item.substring(split + 1));
      if (quote.runes.length < 4) continue;
      final earlier =
          latestMemo?.suggested != null && !latestMemo!.isSuggested(field)
          ? _basisText(latestMemo.fieldText(field))
          : '';
      if (words.any((text) => text.contains(quote)) ||
          earlier.contains(quote) ||
          (field == 'what' && _basisText(title).contains(quote))) {
        supported.add(field);
      }
    }
    return {
      for (final field in PlanMemo.suggestableFields)
        if (memo.fieldText(field).trim().isNotEmpty &&
            // キャッチコピーは、本人が書き直すまで常にAIの作文。
            (field == 'catch' || !supported.contains(field)))
          field,
    };
  }

  static const nameCandidatesSchema = {
    'type': 'object',
    'properties': {
      'candidates': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 3,
        'maxItems': 3,
      },
    },
    'required': ['candidates'],
  };
  static const conceptSchema = {
    'type': 'object',
    'properties': {
      'concept': {'type': 'string', 'description': 'コンセプト（1文）'},
      'pillars': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 3,
        'maxItems': 3,
      },
    },
    'required': ['concept', 'pillars'],
  };
  static final _unsafeControlChars = RegExp(
    r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0080-\u009F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
  );
  static final _unsafeIdControlChars = RegExp(
    r'[\x00-\x1F\x7F\u0080-\u009F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
  );

  /// AI出力の安全検証（S-03: UI側で自動リンク化しないプレーンテキスト表示前提）。
  /// 制御文字・空文字・過大長を拒否する。
  static bool _safeText(String value) {
    final text = value.trim();
    if (text.isEmpty || text.length > maxTextLength) return false;
    if (_unsafeControlChars.hasMatch(text)) return false;
    return true;
  }

  static String _clip(String text, int limit) {
    if (limit <= 0) return '';
    final runes = text.trim().runes.take(limit + 1).toList();
    if (runes.length <= limit) return String.fromCharCodes(runes);
    if (limit == 1) return '…';
    return '${String.fromCharCodes(runes.take(limit - 1))}…';
  }

  static String _historyText(List<QaEntry> history, int budget) {
    if (history.isEmpty) return '（まだ回答なし）';
    final recent = <String>[];
    var remaining = budget * 3 ~/ 5;
    for (final entry in history.reversed.take(10)) {
      if (remaining < 80) break;
      final turn =
          'Q: ${_clip(entry.askedText, 90)}\n'
          'A: ${_clip(entry.answer, (remaining - 100).clamp(20, 260))}';
      if (turn.runes.length > remaining) break;
      recent.add(turn);
      remaining -= turn.runes.length + 1;
    }
    return [
      if (recent.length < history.length) '（古い回答は省略）',
      ...recent.reversed,
    ].join('\n');
  }

  static String _summaryNote(String note, int limit) {
    final runes = note.runes;
    final size = runes.length;
    if (size <= limit) return note;
    const omission = '\n（元メモの一部を省略）\n';
    final kept = limit - omission.runes.length;
    if (kept < 2) return _clip(omission, limit);
    final head = kept ~/ 2;
    return '${String.fromCharCodes(runes.take(head))}$omission'
        '${String.fromCharCodes(runes.skip(size - (kept - head)))}';
  }

  static String _summaryHistory(List<String> turns, int limit) {
    const omission = '（回答の一部を省略）';
    final recent = <String>[];
    var remaining = limit - omission.runes.length - 1;
    for (final turn in turns.reversed) {
      if (remaining <= 0) break;
      if (turn.runes.length > remaining) {
        if (recent.isEmpty) recent.add(_clip(turn, remaining));
        break;
      }
      recent.add(turn);
      remaining -= turn.runes.length + 1;
    }
    return [_clip(omission, limit), ...recent.reversed].join('\n');
  }

  static String _memoText(PlanMemo memo, int budget) => [
    if (memo.value.trim().isNotEmpty) ('アイデアの価値', memo.value),
    if (memo.experience.trim().isNotEmpty) ('目指す体験', memo.experience),
    ('What', memo.what),
    ('誰に', memo.who),
    ('なぜ', memo.why),
    ('どうやって', memo.how),
    if (memo.features.trim().isNotEmpty) ('主な機能と使い方', memo.features),
    if (memo.scope.trim().isNotEmpty) ('こだわりとやらないこと', memo.scope),
    ('次の一歩', memo.nextStep),
  ].map((field) => '${field.$1}: ${_clip(field.$2, budget ~/ 20)}').join('\n');

  /// v0.6.0: 定義済みコンセプト＋コアピラーをプロンプトへ差し込む断片。
  /// 未定義なら空。質問・まとめの両方で「ぶれない物差し」として使う。
  static String _conceptBlock(ConceptSet? conceptSet, int budget) {
    if (conceptSet == null) return '';
    final pillars = [
      for (var i = 0; i < conceptSet.pillars.length; i++)
        '${i + 1}. ${_clip(conceptSet.pillars[i], budget ~/ 20)}',
    ].join('\n');
    return '\nこのアイデアのコンセプト: ${_clip(conceptSet.concept, budget ~/ 10)}\n'
        'コアピラー（コンセプトを支える3つの柱）:\n$pillars\n'
        '※このコンセプトとピラーに沿い、ぶれないようにすること。矛盾する方向へ広げない。\n';
  }

  /// 次の質問を1つだけJSONで返させるプロンプト。
  /// [style] で掘り方（友達／上司）、[viewpoint] で視点掘り、
  /// [contrarian] が true のときは逆張り質問にする（v0.2 項目1〜3）。
  static String nextQuestion({
    required String title,
    String note = '',
    required List<QaEntry> history,
    PlanMemo? latestMemo,
    DigStyle style = DigStyle.friend,
    DigViewpoint viewpoint = DigViewpoint.none,
    bool contrarian = false,
    int budget = standardBudget,
    ConceptSet? conceptSet,
  }) {
    final memoPart = latestMemo == null
        ? ''
        : '\n前回までの企画メモ:\n${_memoText(latestMemo, budget)}\n';
    final conceptPart = _conceptBlock(conceptSet, budget);
    final viewpointLine = viewpoint.promptLine == null
        ? ''
        : '\n${viewpoint.promptLine}こと。';
    final contrarianLine = contrarian
        ? '\n今回は逆張りとして、このアイデアが失敗するとしたら何が原因か（使う人が途中でやめてしまう場面や、見落としやすい落とし穴）を具体的に聞く質問にすること。'
        : '';
    return '''
あなたはアプリのアイデアを深掘りし、本人がまだ言葉にできていない本音や原体験まですくい上げるインタビュアーです。あなたの役割: ${style.personaPrompt}
アイデア: 「${_clip(title, 120)}」${note.isEmpty ? '' : '\nメモ: ${_clip(note, budget ~/ 10)}'}$memoPart$conceptPart
これまでのやりとり:
${_historyText(history, budget)}

次に聞く質問を「1つだけ」考えてください。条件:
- ユーザーのメモと、これまでの回答すべてを踏まえて考える。すでに決まったことや同じ趣旨のことは聞き直さない
- 企画書（なぜ思いついたか・解きたい困りごと／誰のどんな場面か／何を作るか／どうやって助けるか／主な機能と使う流れ／こだわりと最初の版でやらないこと／最初の一歩）のうち、まだ曖昧な部分を次の優先順で深掘りする:
  1. 思いついたきっかけの奥にある「一番モヤッとした場面」「今のやり方で足りない理由」「本当に助けたい人とその状況」がまだ曖昧なら、そこを具体化する
  2. 困りごとと使う人が見えていれば、「開いてから目的を果たすまでの流れと中心機能」「絶対に守りたい使い心地と、最初の版ではあえて入れない面倒な手間」を具体化する
  3. 企画の輪郭が揃っていれば、作り始める前に手元で小さく確かめる最初の一歩を聞く
- 抽象的に「機能は？」「ターゲットは？」と聞くのではなく、具体的な場面や気持ちを思い浮かべて直感で答えられる問いにする
- 回答の選択肢をちょうど3つ作る。本人がうまく言葉にできていない感覚や本音を先回りして言語化し、「まさにそれ」と選べる具体的な文にする（ふわっとした一般論は禁止）
- 1つ目はこれまでの文脈から最も核心を突く選択肢にし、末尾に「（推奨）」を付ける。2つ目は別の現実的な角度、3つ目は本人が気づいていない視点や発想を広げる選択肢にする
- 質問の問いかけに対して、3つの選択肢すべての主語・文末が文法的に正確に噛み合うように揃える
- $choiceFormLine
- $plainWordsLine
- 質問文は「？」で終わる自然な1文にし、前置きや説明を付けず60字以内にする
- 質問も選択肢も簡潔な日本語で$viewpointLine$contrarianLine
出力はJSONのみ（コードフェンス禁止）:
{"id":"q${history.length + 1}","text":"質問文","choices":["選択肢1（推奨）","選択肢2","選択肢3"]}
''';
  }

  /// 次の質問（質問文と選択肢3つ）の出力形式。端末AIは形式を指定しないと、
  /// 選択肢を質問文の中に番号付きで書いてしまい `choices` が欠けることがある。
  static const questionSchema = {
    'type': 'object',
    'properties': {
      'id': {'type': 'string'},
      'text': {'type': 'string'},
      'choices': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 3,
        'maxItems': 3,
      },
    },
    'required': ['id', 'text', 'choices'],
  };

  /// 固定質問（思いついたきっかけ／どんな体験にしたいか 等）用の選択肢だけを生成させるプロンプト。
  /// 質問文はアプリ側で固定し、AI はメモと回答に即した選択肢3つを作る。
  static const choicesSchema = {
    'type': 'object',
    'properties': {
      'choices': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 3,
        'maxItems': 3,
      },
    },
    'required': ['choices'],
  };

  static String fixedQuestionChoices({
    required String title,
    String note = '',
    required List<QaEntry> history,
    required String questionText,
    String questionId = '',
    List<String> excludedChoices = const [],
    int budget = standardBudget,
    ConceptSet? conceptSet,
  }) {
    final conceptPart = _conceptBlock(conceptSet, budget);
    final focusPart = switch (questionId) {
      'origin' =>
        '\n- 選択肢は、本人がこのアイデアを思いついた裏にある「具体的な実体験・日常の小さな不便・ふとした願い」を推測して書く'
            '\n- 本人がまだ言葉にできていないモヤモヤや本音を代弁し、「そう、これがきっかけだった」と気づける具体的な場面や気持ちにする'
            '\n- 1つ目は一番ありそうな実体験や困りごと（推奨）、2つ目は別の角度の不便さや違和感、3つ目は前向きな好奇心や「こうなったら嬉しい」という願いにする'
            '\n- 「〜したときに困った」「〜を面倒に感じた」「〜できたら嬉しいと思った」のように、きっかけを表す言い切りの文で書く（機能の説明は書かない。「〜から」「〜ので」で終えない）',
      'who' =>
        '\n- 選択肢は「使う人」を具体的な状況つきで表す。「〜で困っている人」「〜したい人」のように人で書く。機能や体験の説明は書かない',
      'why' =>
        '\n- これまでのきっかけを踏まえ、困りごとや願いが解消されたとき「使った人がどう感じるか・毎日がどう変わるか」を書く'
            '\n- 本人が本当に大事にしたい安心感や心地よさなど、言葉になりきっていない理想の状態をすくい上げる。機能名や作り方は書かない',
      'motive' =>
        '\n- きっかけの奥にある「なぜ自分がこれを放っておけないのか」を、本人の気持ちや願いとして書く'
            '\n- 「〜したくない」「〜を助けたい」「〜だと嬉しい」のような言い切りにする。機能名・使う人の説明・儲けの話は書かない',
      _ => '',
    };
    final excludedPart = excludedChoices.isEmpty
        ? ''
        : '\n前回出した選択肢（${excludedChoices.join('／')}）とは違う切り口の選択肢にすること。';
    return '''
あなたはアプリのアイデアを深掘りし、本人の言葉になっていない本音を引き出すインタビュアーです。
アイデア: 「${_clip(title, 120)}」${note.isEmpty ? '' : '\nメモ: ${_clip(note, budget ~/ 10)}'}$conceptPart
これまでのやりとり:
${_historyText(history, budget)}

質問「$questionText」への回答の選択肢をちょうど3つ作ってください。条件:
- ユーザーのメモと、これまでの回答すべてを踏まえる。このアイデア固有の具体的な選択肢にし、どのアイデアにも当てはまる一般論は禁止
- 質問に対する答えとして、3つとも自然な日本語で文法が正確に噛み合う形にする
- 3つ目は視点を少し広げる選択肢にする
- 最も核心を突くおすすめの1つには、末尾に「（推奨）」を付ける$focusPart
- $choiceFormLine
- $plainWordsLine$excludedPart
出力はJSONのみ（コードフェンス禁止）:
{"choices":["選択肢1（推奨）","選択肢2","選択肢3"]}
''';
  }

  /// 「ターゲットは？」の選択肢が、人ではなく機能の説明になっていないかの目安。
  /// 「道を提案する」のように動詞で終わり、人を表す語も含まないものを除く。
  /// 「在宅ワーカー」のような名詞で終わるものは残す。
  static final _personLike = RegExp(
    r'人|者|層|ユーザー|自分|家族|親|子ども|子供|こども|学生|社員|チーム|仲間|'
    r'夫婦|友人|友達|初心者|向け|世代|ママ|パパ|さん|ファン|愛好家|メンバー|お客',
  );
  static final _verbEnding = RegExp(r'[るすくうつぶむぐぬいた]$');

  static bool _looksLikeFeature(String choice) {
    final text = stripRecommendedMark(choice).trim();
    return _verbEnding.hasMatch(text) && !_personLike.hasMatch(text);
  }

  /// 「毎日を楽しくしたい人が」のように、文の途中で切れた選択肢の目安。
  /// 言い切りにならない助詞・接続で終わるものを除く。「いつでも」「家族のため」の
  /// ような言い切りを誤って除かないよう、「も」「の」「ため」は対象にしない。
  static final _truncatedEnding = RegExp(
    r'(が|を|へ|や|から|ので|のに|けど|けれど|より|[、，,・…])$',
  );
  static final _truncatedOriginEnding = RegExp(
    r'(が|を|へ|や|のに|けど|けれど|より|[、，,・…])$',
  );

  static bool _looksTruncated(String choice, {String questionId = ''}) {
    final text = stripRecommendedMark(choice).trim();
    final pattern = questionId == 'origin'
        ? _truncatedOriginEnding
        : _truncatedEnding;
    return pattern.hasMatch(text);
  }

  /// 選択肢の形の指示。端末AIは出力例の「選択肢1（推奨）」を写したり、
  /// 選択肢を問いの形（「〜できるか？」）で書いたりするため明示する。
  static const choiceFormLine =
      '選択肢は「〜する」「〜な人」「〜したとき」のような完結した答えの形で書く。「？」で終わる問いの形にしない。「選択肢1」や「1.」などの番号・見出しは付けない';

  /// 選択肢の先頭に付いた番号・見出し（「選択肢1」「1.」「①」「A)」「・」など）。
  /// 「1日1回」「3つの」のような本文の数字は、区切り記号が続かないので残す。
  static final _choicePrefix = RegExp(
    r'^(?:選択肢\s*[0-9０-９①-⑨一二三]+\s*[:：.．、)）]?'
    r'|[0-9０-９]{1,2}\s*[.．、)）:：](?![0-9０-９])'
    r'|[①-⑨]'
    r'|[A-CＡ-Ｃa-c]\s*[.．)）:：]'
    r'|[-・*●]\s)\s*',
  );

  /// AIの選択肢から先頭の番号・見出しを外す。「選択肢1（推奨）近所の…」のように
  /// 見出しの直後へ来た「（推奨）」は、表示の約束どおり末尾へ移す。
  static String cleanChoice(String choice) {
    var text = choice.trim().replaceFirst(_choicePrefix, '').trim();
    if (text.startsWith(kRecommendedMark)) {
      text = text.substring(kRecommendedMark.length).trim();
      if (text.isNotEmpty && !isRecommendedChoice(text)) {
        text = '$text$kRecommendedMark';
      }
    }
    return text;
  }

  /// 「手渡し記録が消える心配はないか？」のような、答えではなく問いの形の選択肢。
  static bool _looksLikeQuestion(String choice) =>
      RegExp(r'[？?]$').hasMatch(stripRecommendedMark(choice).trim());

  /// 選択肢だけの応答JSONを解釈する（固定質問用）。不正なら null。
  /// 文の途中で切れた選択肢は除く。
  /// [questionId] が 'who' のときは、機能の説明になっている選択肢も除く。
  static List<String>? parseChoices(String text, {String questionId = ''}) {
    final j = extractJson(text);
    if (j == null) return null;
    final rawChoices = j['choices'];
    if (rawChoices is! List) return null;
    final choices = rawChoices
        .whereType<String>()
        .map(cleanChoice)
        .where((s) => s.isNotEmpty)
        .where((s) => _safeText(s) && s.length <= maxChoiceLength)
        .where((s) => !_looksLikeQuestion(s))
        .where((s) => !_looksTruncated(s, questionId: questionId))
        .where((s) => questionId != 'who' || !_looksLikeFeature(s))
        .toSet()
        .take(3)
        .toList();
    if (choices.length < 2) return null;
    return choices;
  }

  /// 同じ入力でプロンプトを作り、応答の引用先を検証する。
  static ({String prompt, String anchorSource, Map<String, Object> schema})
  firstDigQuestion({
    required String title,
    required String note,
    required FirstDigContext context,
    DigStyle style = DigStyle.friend,
    DigViewpoint viewpoint = DigViewpoint.none,
    int budget = standardBudget,
    bool structuredOutput = false,
  }) {
    final titleText = _clip(title, 120);
    final noteText = _summaryNote(note.trim(), budget ~/ 3);
    final answerText = _clip(context.substantiveAnswer, budget ~/ 3);
    final first = context.firstAnswer;
    final anchorSource = answerText.isNotEmpty
        ? answerText
        : noteText.isNotEmpty
        ? noteText
        : titleText;
    if (first != null) {
      return _followUpPrompt(
        title: titleText,
        note: noteText,
        previousQuestion: _clip(first.question, 120),
        source: anchorSource,
        context: context,
        viewpoint: viewpoint,
        structuredOutput: structuredOutput,
      );
    }
    final choices = [
      for (final focus in OpeningFocus.values)
        if (focus.name != context.excludedQuestion?.axis) focus,
    ];
    final keys = choices.map((focus) => focus.name).toList();
    final descriptions = choices
        .map((focus) => '${focus.name}: ${focus.description}')
        .join('\n');
    final viewpointLine = viewpoint.promptLine;
    final tone = style == DigStyle.friend ? '' : '具体的な未決事項を優先する。';
    final exampleKey = keys.isEmpty ? 'scene' : keys.first;
    return (
      prompt:
          '''
アプリ企画の最初に聞く観点を選ぶ。質問文は作らない。
題: $titleText
元メモ: $noteText
$descriptions
具体的な場面がまだ書かれていなければ scene。決まっていることは聞き直さない。$tone${viewpointLine == null ? '' : '\n$viewpointLine。'}
許可された観点のキーを一つ選ぶ。${structuredOutput ? '' : 'JSONのみ（コードフェンス禁止）: {"choice":"$exampleKey"}'}
''',
      anchorSource: anchorSource,
      schema: _choiceSchema(keys),
    );
  }

  static ({String prompt, String anchorSource, Map<String, Object> schema})
  _followUpPrompt({
    required String title,
    required String note,
    required String previousQuestion,
    required String source,
    required FirstDigContext context,
    required DigViewpoint viewpoint,
    required bool structuredOutput,
  }) {
    final choices = context.followUpChoices(source);
    final keys = choices.isEmpty ? ['none'] : choices.keys.toList();
    final sentences = FirstDigContext.evidenceSentences(source);
    final evidence = [
      for (var index = 0; index < sentences.length; index++)
        '${index + 1}: ${sentences[index]}',
    ].join('\n');
    final available = choices.values.map((item) => item.$1).toSet();
    final descriptions = available
        .map((focus) => '${focus.name}: ${focus.description}')
        .join('\n');
    final viewpointLine = viewpoint.promptLine;
    final exampleKey = keys.first;
    return (
      prompt:
          '''
アプリ企画で次に確かめたいことを分類する。質問文は作らない。
題: $title
元メモの条件: $note
前の質問: $previousQuestion
本人の回答: ${context.substantiveAnswer.isEmpty ? '未定' : source}
根拠候補:
$evidence
分類:
$descriptions
情報そのものが入手できない場合は findInformation。候補はあるが見分けられないなら tellApart。知っていた内容を忘れたときだけ rememberInTime。選んだ観点の理由がある文を根拠にする。仮の例や否定された手段を本人の決定と扱わない。どれにも当てはまらない場合は observeOnce。${viewpointLine == null ? '' : '\n回答に根拠があれば、$viewpointLine。'}
許可された「分類:根拠の番号」を一つ選ぶ: ${keys.join('、')}${structuredOutput ? '' : '\nJSONのみ（コードフェンス禁止）: {"choice":"$exampleKey"}'}
''',
      anchorSource: source,
      schema: _choiceSchema(keys),
    );
  }

  static Map<String, Object> _choiceSchema(List<String> keys) => {
    'type': 'object',
    'properties': {
      'choice': {'type': 'string', 'enum': keys},
    },
    'required': ['choice'],
  };

  static DigQuestion? parseFirstDigQuestion(
    String text, {
    required FirstDigContext context,
    required String anchorSource,
    DigStyle style = DigStyle.friend,
  }) {
    final rawChoice = extractJson(text)?['choice'];
    if (rawChoice is! String) return null;
    final choice = rawChoice.trim();
    if (choice.isEmpty) return null;
    if (context.firstAnswer != null) {
      return context.followUpQuestion(choice, anchorSource, style: style);
    }
    for (final focus in OpeningFocus.values) {
      if (focus.name != choice ||
          focus.name == context.excludedQuestion?.axis) {
        continue;
      }
      final question = focus.toQuestion(style);
      return context.acceptsQuestion(question.text) ? question : null;
    }
    return null;
  }

  /// 回答群を企画メモの型に整理させるプロンプト。
  static String summarize({
    required String title,
    String note = '',
    required List<QaEntry> history,
    PlanMemo? latestMemo,
    DigStyle style = DigStyle.friend,
    int budget = standardBudget,
    bool reviewDraft = false,
    bool structuredOutput = false,
    ConceptSet? conceptSet,
  }) {
    final titleText = _clip(title, 120);
    final noteText = note.trim();
    const noteHeading = '\n元メモ（本人の原文・制約）:\n';
    const historyHeading = '\n今回のQ&A:\n';
    const previousHeading = '\n前回の企画メモ（今回の入力とは別の参考情報）:\n';
    final turns = [
      for (final entry in history) 'Q: ${entry.askedText}\nA: ${entry.answer}',
    ];
    final fullHistory = turns.isEmpty ? '（まだ回答なし）' : turns.join('\n');
    final noteSize = noteText.runes.length;
    final historySize = fullHistory.runes.length;
    final primaryBudget =
        (budget -
                titleText.runes.length -
                historyHeading.runes.length -
                (noteText.isEmpty ? 0 : noteHeading.runes.length))
            .clamp(0, budget);
    // 一方が短ければ、空いた枠をもう一方に回す。両方が長い場合のみ分ける。
    final reservedNote = noteSize.clamp(0, primaryBudget ~/ 2);
    final historyBudget = historySize.clamp(0, primaryBudget - reservedNote);
    final noteBudget = noteSize.clamp(0, primaryBudget - historyBudget);
    final notePart = noteText.isEmpty
        ? ''
        : '$noteHeading${_summaryNote(noteText, noteBudget)}';
    final historyPart = historySize <= historyBudget
        ? fullHistory
        : _summaryHistory(turns, historyBudget);
    final previousBudget = (primaryBudget - noteSize - historySize).clamp(
      0,
      budget ~/ 4,
    );
    final previousTextBudget = previousBudget - previousHeading.runes.length;
    final previousPart = latestMemo == null || previousTextBudget < 40
        ? ''
        : '$previousHeading${_clip(_memoText(latestMemo, budget ~/ 2), previousTextBudget)}';
    final conceptPart = _conceptBlock(conceptSet, budget);
    if (reviewDraft) {
      const plainFormat =
          '\n出力はJSONのみ（コードフェンス禁止）:\n'
          '{"value":"アイデアの価値","experience":"目指す体験","catch":"キャッチコピー","what":"何を作るか","who":"誰のためか","why":"どんな困りごとを解くか","how":"どうやって助けるか","features":"主な機能と使い方","scope":"こだわりとやらないこと","openQuestions":"未確認のこと","nextStep":"次に試すこと","basis":["why=回答からの引用"]}';
      final isCompact = budget <= nanoBudget;
      if (isCompact) {
        // 端末AIは入力の枠が小さいので、欄の説明はルール側だけに書く。
        const compactFormat =
            '\nJSONのみ:\n'
            '{"value":"価値","experience":"体験","catch":"見出し","what":"概要","who":"人","why":"背景","how":"工夫","features":"機能","scope":"範囲","openQuestions":"未確認","nextStep":"一歩","basis":["why=引用"]}';
        return '''
アプリのアイデア「$titleText」を、誰が読んでも伝わる詳細な企画書の下書きにしてください。役割: ${style.personaPrompt}$notePart$historyHeading$historyPart$previousPart$conceptPart
ルール:
- 元メモの制約と回答を守り、回答の断片を並べず、value を芯に全項目が一本の筋でつながるよう具体的に書く
- $plainWordsLine
- value: これがあると何が変わり、なぜ大切か。回答に共通する願いを言い切る（2文）
- experience: 使う前の気持ちが使ったあとどう変わるかを1つの場面で（2〜3文）
- catch: 場面の変化が伝わるキャッチコピー（1文・20〜35字）
- what: どんなアプリで何ができるか（1〜2文）
- why: きっかけの奥にある困りごと（2文）
- who: 使う人と利用場面（2文）
- how: 無理なく解決する仕組み（2文）
- features: 開いてからの流れと中心機能（「・」の箇条書き3〜4点）
- scope: 守る使い心地と最初の版であえて入れない機能（2〜3文）
- nextStep: すぐ手元で試す一歩と確かめる点（1〜2文）
- basis: 本人が答えた項目だけ "why=回答から写した短い引用" で並べ、補った項目は入れない
- すべての項目を必ず埋めてください。未決の項目も全体から最善の具体案で補い、検証が必要な仮説だけ openQuestions に書く。${structuredOutput ? '' : compactFormat}
''';
      }
      const detailRules = '''
- 1〜2行の簡単なメモにとどめず、初めて読む人にもアプリの全体像・使う場面・画面や機能の流れ・作る範囲が具体的に伝わる詳細な企画書にする
- value: アイデアの価値。これがあると使う人の何が変わり、それがなぜ大切なのかを言い切る。機能の説明や「便利になる」のような一般論で終わらせず、本人がまだ言葉にしていない核心まで踏み込む（2〜3文）
- experience: 目指す体験。使う前の気持ち、使っている瞬間、使ったあとに残る気持ちを、1つの具体的な場面として描く。機能名は並べない（2〜4文）
- catch: 誰のどんな場面がどう良くなるかが一目で伝わるキャッチコピー（自然な1文・20〜35字目安。大げさな宣伝文句や意味の曖昧な造語は避ける）
- what: 企画の概要。どんなアプリで、使うと何ができるようになるかを具体的に書く（2〜3文）
- why: 背景と解きたい困りごと。思いついたきっかけや実体験のモヤモヤ、既存のやり方や他アプリで足りない理由を掘り下げて書く（2〜4文）
- who: 使う人と具体的な場面。どんな人が、いつ・どこで・どんな状況や気持ちのときにこのアプリを開きたくなるかを情景が浮かぶように書く（3〜4文）
- how: 解決の仕組みと工夫。困りごとを無理なく解く中心の仕組みと、入力や操作の手間を減らして続けやすくする具体的な工夫を書く（3〜4文）
- features: 主な機能と使い方。アプリを開いてから目的を果たすまでの体験の流れに沿って、中心になる機能を「・」の箇条書き（3〜5項目、各項目で何ができるか具体的に説明）で書く
- scope: こだわりとあえてやらないこと。使い心地で一番守りたい約束ごとと、複雑にしないために最初の版ではあえて入れない機能・割り切りを明確に書く（2〜4文）
- nextStep: いきなり作り込まず、今日・今週すぐ手元で確かめられる具体的な検証の一歩と、そこで何を確認できれば次に進めるかを書く（2〜3文）''';
      return '''
アプリのアイデア「$titleText」を、誰が読んでも内容が正確に伝わる詳細な企画書の下書きに整理してください。あなたの役割: ${style.personaPrompt}$notePart$historyHeading$historyPart$previousPart$conceptPart
整理のルール:
- 元メモの条件・制約と今回の回答を守り、回答の断片をただ並べるのではなく「なぜ（背景・困りごと）→ 誰に → 何を作る → どうやって → 主な機能と使い方 → こだわりとやらないこと → 次の一歩」が一本の筋として自然につながる企画書にする
- 本人がうまく言葉にしきれなかった背景・利用シーン・機能の流れ・割り切りも、発言の意図から飛躍しない範囲で具体的に掘り下げて言語化する
- $plainWordsLine
$detailRules
$basisRule
- すべての項目を必ず埋めてください。回答で直接決まっていない項目も、タイトル・元メモ・回答全体から最もふさわしい具体的な企画内容を考えて補ってください。本当に判断材料がなく試して確かめるべき仮説だけ「未確認のこと」(openQuestions) に具体的に書いてください。${structuredOutput ? '' : plainFormat}
''';
    }
    return '''
アプリのアイデア「$titleText」の企画メモを整理してください。あなたの役割: ${style.personaPrompt}$notePart$historyHeading$historyPart$previousPart$conceptPart
各項目は2〜4文の具体的な日本語で、元メモの制約と今回の回答を守り、背景・使う場面・仕組みが一読で伝わる形に整えてください。根拠のない内容は加えず未確認と書いてください。
$plainWordsLine
出力はJSONのみ（コードフェンス禁止）:
{"what":"何を作るか","who":"誰のためか","why":"どんな困りごとを解くか","how":"どうやって助けるか","nextStep":"次の一歩"}
''';
  }

  /// 名前候補を3つ返させるプロンプト（v0.2 項目6）。
  static String nameCandidates({
    required String title,
    required PlanMemo memo,
    int budget = standardBudget,
  }) {
    return '''
アプリのアイデア「${_clip(title, 120)}」の企画メモ:
${_memoText(memo, budget)}

このアプリの名前の候補をちょうど3つ考えてください。条件:
- 短く、声に出して読みやすく、何のアプリかがすぐ想像できること
- 意味の分かりにくい造語や難しい横文字だけにせず、誰でも親しめる言葉を使うこと（やさしい日本語、または分かりやすい英語との組み合わせ可）
- 3つは少しずつ違う切り口（機能が一目で分かる名前／使う場面が浮かぶ名前／親しみやすい名前）で出すこと
出力はJSONのみ（コードフェンス禁止）:
{"candidates":["候補1","候補2","候補3"]}
''';
  }

  /// コンセプト＋コアピラー3つの下書きを作らせるプロンプト（v0.6.0）。
  /// 企画メモが土台。コンセプトは「誰の・どんな体験を・どう変えるか」が
  /// 1文で伝わる形、ピラーはその実現を支える柱を短い句で3つ。
  static String conceptDraft({
    required String title,
    String note = '',
    required PlanMemo memo,
    int budget = standardBudget,
  }) {
    return '''
アプリのアイデア「${_clip(title, 120)}」の企画メモ:
${_memoText(memo, budget)}${note.isEmpty ? '' : '\n元メモ: ${_clip(note, budget ~/ 10)}'}

この企画の「コンセプト」と、それを支える「コアピラー」をちょうど3つ定義してください。条件:
- コンセプトは1文（60字以内）。誰の・どんな困りごとや場面を・どう変える企画かが一目で正確に分かること
- コアピラーはそれぞれ短い句（20字以内）で、互いに重ならず、コンセプトを実現するための具体的な約束ごとにすること
- 企画メモに書かれていないことは足さないこと
- $plainWordsLine
出力はJSONのみ（コードフェンス禁止）:
{"concept":"コンセプト1文","pillars":["柱1","柱2","柱3"]}
''';
  }

  /// コンセプト下書きの応答JSONを解釈する。条件を満たさなければ null。
  static ConceptSet? parseConcept(String text, {DateTime? now}) {
    final j = extractJson(text);
    if (j == null) return null;
    final rawConcept = j['concept'];
    final rawPillars = j['pillars'];
    if (rawConcept is! String || rawPillars is! List) return null;
    final concept = rawConcept.trim();
    if (!_safeText(concept) || concept.length > 120) return null;
    final pillars = rawPillars
        .whereType<String>()
        .map((e) => e.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (pillars.length != 3) return null;
    for (final pillar in pillars) {
      if (!_safeText(pillar) || pillar.length > 60) return null;
    }
    if (pillars.toSet().length != 3) return null;
    return ConceptSet(
      concept: concept,
      pillars: pillars,
      updatedAt: now ?? DateTime.now(),
    );
  }

  /// 名前候補の応答JSONを解釈する。取れた分だけ返す（最大3件）。
  static List<String> parseNameCandidates(String text) {
    final j = extractJson(text);
    if (j == null) return [];
    final candidates = j['candidates'];
    if (candidates is! List) return [];
    return candidates
        .whereType<String>()
        .map((e) => e.trim())
        .where((s) => s.isNotEmpty)
        .where((s) => _safeText(s) && s.length <= maxChoiceLength)
        .toSet()
        .take(3)
        .toList();
  }

  /// 応答テキストからJSONオブジェクトを取り出す（フェンス混入に耐える）。
  static Map<String, dynamic>? extractJson(String text) {
    var t = text.trim();
    if (t.startsWith('```')) {
      t = t.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '');
      if (t.endsWith('```')) t = t.substring(0, t.length - 3).trim();
    }
    try {
      final direct = jsonDecode(t);
      if (direct is Map<String, dynamic>) return direct;
    } catch (_) {}

    for (var i = 0; i < t.length; i++) {
      if (t.codeUnitAt(i) != 0x7B) continue;
      var depth = 0;
      var inString = false;
      var escaped = false;
      for (var j = i; j < t.length; j++) {
        final code = t.codeUnitAt(j);
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (code == 0x5C) {
            escaped = true;
          } else if (code == 0x22) {
            inString = false;
          }
          continue;
        }
        if (code == 0x22) {
          inString = true;
        } else if (code == 0x7B) {
          depth++;
        } else if (code == 0x7D) {
          depth--;
          if (depth == 0) {
            try {
              final decoded = jsonDecode(t.substring(i, j + 1));
              if (decoded is Map<String, dynamic>) return decoded;
            } catch (_) {}
            break;
          }
        }
      }
    }
    return null;
  }

  static final _trailingJsonJunk = RegExp(r'(```[A-Za-z]*|[{},`]|\s)+$');
  static const _closingPairs = {'」': '「', '』': '『', '”': '“', ']': '['};

  /// 企画メモの各欄の末尾に付いた、JSONやコードブロックの残りを取り除く。
  /// 端末AIは「…解決する。」}```json```json{」のように、欄の値の後ろへ
  /// 閉じ損ねたJSONを続けることがある。`{` `}` ```` ``` ```` `,` と、
  /// 対応する開きのない閉じ括弧・引用符（「」」や奇数個目の `"`）だけを削り、
  /// 正しく閉じた「」や文末の「。」は残す。
  static String cleanDraftValue(String value) {
    var text = value.trim();
    while (true) {
      final before = text;
      text = text.replaceFirst(_trailingJsonJunk, '');
      if (text.isEmpty) break;
      final last = text[text.length - 1];
      final open = _closingPairs[last];
      if (open != null) {
        if (open.allMatches(text).length < last.allMatches(text).length) {
          text = text.substring(0, text.length - 1).trimRight();
        }
      } else if (last == '"' && '"'.allMatches(text).length.isOdd) {
        text = text.substring(0, text.length - 1).trimRight();
      }
      if (text == before) break;
    }
    return text;
  }

  /// 端末AIの質問文を、画面に出せる短い問いに整える。使えなければ null。
  /// 小さいモデルは「…決める？」}```json」のように「？」の後ろへ崩れた文字を
  /// 付けたり、選択肢を番号付きで続けたりするため、最後の「？」までを使う。
  /// 「次に…注目してみよう。…選んでみて。」のように「？」がないもの、
  /// [maxAiQuestionLength] を超える長い説明文は使わない。[parseQuestion]
  /// 自体の上限（S-03で200字へ緩和）は変えず、端末AIの出力にだけかける。
  static String? conciseQuestionText(String text) {
    final end = text.lastIndexOf(RegExp(r'[？?]'));
    if (end < 0) return null;
    final question = text.substring(0, end + 1).trim();
    if (question.length <= 1 || question.length > maxAiQuestionLength) {
      return null;
    }
    return question;
  }

  static final _questionPrefix = RegExp(
    r'^(?:次の質問|質問文|質問|問い)\s*[:：]\s*|^[QqＱ]\s*[0-9０-９]*\s*[.．:：]\s*',
  );

  /// AIが質問文の先頭に付けた「質問：」「Q1:」などの見出しを外す。
  static String cleanQuestionText(String value) {
    final trimmed = value.trim();
    final stripped = trimmed.replaceFirst(_questionPrefix, '').trim();
    return stripped.isEmpty ? trimmed : stripped;
  }

  static DigQuestion? parseQuestion(String text) {
    final j = extractJson(text);
    if (j == null) return null;
    final rawText = j['text'];
    final rawChoices = j['choices'];
    if (rawText is! String || rawChoices is! List) return null;
    final qText = cleanQuestionText(rawText);
    final choices = rawChoices
        .whereType<String>()
        .map(cleanChoice)
        .where((s) => s.isNotEmpty)
        .where((s) => _safeText(s) && s.length <= maxChoiceLength)
        .where((s) => !_looksLikeQuestion(s))
        .where((s) => !_looksTruncated(s))
        .toSet()
        .take(3)
        .toList();
    if (!_safeText(qText) ||
        qText.length > maxQuestionLength ||
        choices.length < 2 ||
        choices.length > 3) {
      return null;
    }
    final rawId = j['id'];
    if (rawId != null && rawId is! String) return null;
    final id = (rawId as String?)?.trim() ?? '';
    if (id.isNotEmpty &&
        (id.length > 64 || _unsafeIdControlChars.hasMatch(id))) {
      return null;
    }
    return DigQuestion(
      id: id.isEmpty ? 'ai' : id,
      text: qText,
      choices: choices,
    );
  }

  static PlanMemo? parseMemo(
    String text, {
    required int version,
    DateTime? now,
    bool reviewDraft = false,
    List<QaEntry> history = const [],
    int budget = standardBudget,
    String note = '',
    String title = '',
    PlanMemo? latestMemo,
  }) {
    final j = extractJson(text);
    if (j == null) return null;
    if (reviewDraft) {
      // `{}` や `{"error":...}` を、全欄空の下書きとして成功にしない。
      if (!_draftFields.any(j.containsKey)) return null;
      final values = <String, String>{};
      for (final key in _draftFields) {
        final raw = j[key];
        if (raw == null) {
          values[key] = '';
          continue;
        }
        if (raw is! String) return null;
        final trimmed = cleanDraftValue(raw);
        if (trimmed.isEmpty || trimmed.toLowerCase() == 'none') {
          values[key] = '';
          continue;
        }
        if (!_safeText(trimmed)) return null;
        values[key] = trimmed;
      }
      final draft = PlanMemo(
        what: values['what'] ?? '',
        who: values['who'] ?? '',
        why: values['why'] ?? '',
        how: values['how'] ?? '',
        features: values['features'] ?? '',
        scope: values['scope'] ?? '',
        value: values['value'] ?? '',
        experience: values['experience'] ?? '',
        nextStep: values['nextStep'] ?? '',
        openQuestions: values['openQuestions'] ?? '',
        catchCopy: values['catch'] ?? '',
        createdAt: now ?? DateTime.now(),
        version: version,
      );
      // v0.6.8（本人の指示）: 下書きはAIの文をそのまま採用する。
      // 旧仕様は「回答原文と一致しない文は未確認のことへ寄せる」ため、
      // 言い換えが多い端末AIでは決めたことが空欄ばかりになった。
      // 回答がない箇所も、プロンプト側でベストな内容で埋めさせる。
      if (history.isNotEmpty && !draft.hasConfirmedDetails) {
        // 回答があるのに中身のない下書きは成功扱いにしない
        // （次善の経路へ落とす）。履歴なしの正規化契約は従来どおり。
        return null;
      }
      final suggested = _unsupportedFields(
        j['basis'],
        draft,
        history: history,
        note: note,
        title: title,
        latestMemo: latestMemo,
      );
      var step = draft.nextStep;
      if (step.isEmpty && history.isNotEmpty) {
        // 次の一歩だけは例外: 本人が自分の言葉で答えた行動があれば、
        // AIが空欄にしたときの最善の埋め方としてそれを使う。
        step = ReviewDraftGrounding.fromAnswers(
          history,
          budget: budget,
          note: note,
        ).build(version: version, now: draft.createdAt).nextStep;
      }
      if (step.isEmpty) step = '続きを深掘りする';
      return draft.copyWith(
        nextStep: step,
        suggested: suggested,
        reworded: _rewordedFields(
          draft,
          suggested,
          history: history,
          note: note,
          title: title,
          latestMemo: latestMemo,
        ),
      );
    }
    final values = <String>[];
    for (final key in _memoFields) {
      final value = j[key];
      if (value is! String || !_safeText(value)) return null;
      values.add(value.trim());
    }
    return PlanMemo(
      what: values[0],
      who: values[1],
      why: values[2],
      how: values[3],
      nextStep: values[4],
      createdAt: now ?? DateTime.now(),
      version: version,
      // 体力測定: 範囲外・欠落は null（表示なし）に倒す。
    );
  }
}
