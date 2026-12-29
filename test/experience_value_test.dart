import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/dev_brief.dart';
import 'package:horihori/fallback.dart';
import 'package:horihori/main.dart';
import 'package:horihori/models.dart';
import 'package:horihori/plan_document.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ui_golden_test.dart' show FakeSecretStore;

/// docs/EXPERIENCE_SCORE.md の条件を、初めて使う人の操作どおりに確かめる。
const _title = '読んだ本の感想をひとことで残すアプリ';
const _origin = '読み終わった直後は感動していたのに、1週間たつと何も言えなくなって悔しかった';
const _experience = 'あとで見返したとき、読んだ日の気持ちに戻れる';
const _motive = '感動した自分まで忘れたくない';

const _aiMemo = {
  'value': '読んで動いた自分を、なくさずに済む。',
  'experience': '数か月後に一言を開くと、忘れていた気持ちがふっと戻る。',
  'catch': '読んだ日の気持ちに、いつでも戻れる',
  'what': '読み終えた直後に、感想をひとことだけ残せるアプリ。',
  'who': '感想を書くとなると身構えてしまう人。',
  'why': '読後の感動が薄れてしまう残念さを解消したい。',
  'how': '入力欄は1つだけにする。',
  'features': '・ひとことを残す',
  'scope': '共有機能は入れない。',
  'openQuestions': '',
  'nextStep': '次に読む本で、紙に1行書いてみる。',
  'basis': ['value=$_motive', 'why=1週間たつと何も言えなくなって悔しかった', 'who=仕事で疲れている人'],
};

class _AiStore extends IdeaStore {
  _AiStore() : super(secrets: FakeSecretStore());

  @override
  ResilientBackend backend() => ResilientBackend(
    GeminiBackend(
      apiKey: 'test',
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final prompt = jsonEncode(body['contents']);
        final reply = prompt.contains('企画書の下書き')
            ? _aiMemo
            : {
                'choices': ['そのまま本棚に戻していた', '誰かに話したくなった', 'すぐ次の本を開いた'],
              };
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'text': jsonEncode(reply)},
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    ),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<IdeaStore> _open(WidgetTester tester, {required bool ai}) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final store = ai ? _AiStore() : IdeaStore(secrets: FakeSecretStore());
  await store.load();
  await tester.pumpWidget(HorihoriApp(store: store));
  await tester.pumpAndSettle();
  // A1: 2タップと1行で最初の質問に着く。
  await _tap(tester, find.text('アイデアを追加'));
  await tester.enterText(find.byType(TextField).first, _title);
  await tester.pump();
  await _tap(tester, find.text('深掘りする'));
  return store;
}

Future<void> _answer(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
  await _tap(tester, find.text('答える'));
}

void main() {
  for (final ai in [false, true]) {
    testWidgets('${ai ? 'AIあり' : 'AIなし'}: 1行から「なぜ」を掘り、本人の言葉が企画メモに残る', (
      tester,
    ) async {
      final store = await _open(tester, ai: ai);
      // B1: 機能ではなく、きっかけから聞く。
      expect(find.text('このアイデアを思いついたきっかけは？'), findsOneWidget);
      await _answer(tester, _origin);
      // B2: 本人の言葉を受けて聞く。
      expect(find.text('「$_origin」'), findsOneWidget);
      expect(find.text('どんな体験にしたい？'), findsOneWidget);
      await _answer(tester, _experience);
      // B3: まとめる前に、きっかけの奥をもう一段聞く。
      expect(find.text('「$_origin」'), findsOneWidget);
      expect(find.text('どうして自分で作りたいと思った？'), findsOneWidget);
      await _answer(tester, _motive);
      // E1: 節目で、話した「なぜ」を読み返せる。
      expect(find.textContaining(_origin), findsOneWidget);
      expect(find.textContaining(_motive), findsOneWidget);

      await _tap(tester, find.text('ここまでをまとめる'));
      expect(find.textContaining('空欄'), findsNothing);
      final proposal = ai ? 'AIの提案' : '提案';
      expect(find.text(proposal), findsOneWidget);
      await _tap(tester, find.text('企画メモを保存'));

      // C1: 折りたたみを開かず、保存した画面で読める。
      expect(find.textContaining(_origin).hitTestable(), findsWidgets);
      expect(find.textContaining(_motive).hitTestable(), findsWidgets);
      // C2: 欄ごとの印ではなく、1つの見出しで提案と分かる。
      expect(find.text(proposal), findsOneWidget);
      expect(
        find.text(PlanMemo.rewordedLabel),
        ai ? findsOneWidget : findsNothing,
      );

      final idea = store.visibleIdeas.single;
      final memo = idea.memos.single;
      expect(memo.what, isNotEmpty);
      expect(memo.why, isNotEmpty);
      expect(memo.nextStep, isNotEmpty);
      // 回答を「なぜ」に並べず、価値と目指す体験を別の欄で言葉にする。
      expect(find.text('目指す体験'), findsOneWidget);
      if (ai) {
        expect(find.text('アイデアの価値'), findsOneWidget);
        expect(memo.value, _aiMemo['value']);
      } else {
        expect(memo.value, isEmpty);
        expect(memo.experience, _experience);
        expect(memo.why, isNot(contains(_experience)));
      }
      if (ai) {
        // 引用が本人の回答と一致した「なぜ」だけが、提案から外れる。
        expect(memo.suggested, {
          'experience',
          'catch',
          'what',
          'who',
          'how',
          'features',
          'scope',
          'nextStep',
        });
      }

      // D3: 指示文は2タップでコピーできる。
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final brief = find.text('AIに渡す指示文');
      await tester.scrollUntilVisible(
        brief,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _tap(tester, brief);
      await _tap(tester, find.text('コピー'));
      expect(copied, contains(_motive));
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      // E2: 一覧にも「なぜ」が見える。
      expect(find.text('「$_origin」'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('AIの提案を直して保存すると、本人の言葉になる', (tester) async {
    final store = await _open(tester, ai: true);
    await _answer(tester, _origin);
    await _answer(tester, _experience);
    await _answer(tester, _motive);
    await _tap(tester, find.text('ここまでをまとめる'));
    for (final (before, after) in [
      ('入力欄は1つだけにする。', '布団の中でも片手で書ける'),
      ('・ひとことを残す', '表紙の写真に一言そえる'),
      ('共有機能は入れない。', '点数はつけない'),
    ]) {
      await _tap(tester, find.text(before));
      await tester.enterText(find.byType(TextField), after);
      await tester.pump();
    }
    // 入力欄を開いたまま保存しても、直した内容が残る。
    await _tap(tester, find.text('企画メモを保存'));
    final memo = store.visibleIdeas.single.memos.single;
    expect(memo.how, '布団の中でも片手で書ける');
    expect(memo.features, '表紙の写真に一言そえる');
    expect(memo.scope, '点数はつけない');
    expect(memo.suggested, {'experience', 'catch', 'what', 'who', 'nextStep'});
    expect(memo.reworded, {'value', 'why'});
  });

  test('指示文と企画書は、本人の言葉・決めたこと・AIの提案を分ける', () {
    final memo = Prompts.parseMemo(
      jsonEncode(_aiMemo),
      version: 1,
      reviewDraft: true,
      title: _title,
      history: const [
        QaEntry(questionId: 'origin', question: 'きっかけは？', answer: _origin),
      ],
    )!.copyWith(source: AnswerSource.remote);
    final idea = Idea(
      id: 'i',
      title: _title,
      createdAt: DateTime(2026),
      memos: [memo],
      sessions: [
        DigSession(
          id: 's',
          startedAt: DateTime(2026),
          answers: const [
            QaEntry(questionId: 'origin', question: 'きっかけは？', answer: _origin),
            QaEntry(questionId: 'motive', question: '理由は？', answer: _motive),
          ],
        ),
      ],
    );
    for (final text in [buildDevBrief(idea), buildPlanDocument(idea)]) {
      final words = text.indexOf('## 作りたい理由（本人の言葉）');
      final decided = text.indexOf('## 決めたこと');
      final proposed = text.indexOf('## AIの提案（本人はまだ決めていない）');
      expect(words, greaterThanOrEqualTo(0));
      expect(text.indexOf(_motive), inExclusiveRange(words, decided));
      expect(text.indexOf(_aiMemo['why']! as String), lessThan(proposed));
      expect(text.indexOf(_aiMemo['how']! as String), greaterThan(proposed));
    }
    expect(buildDevBrief(idea), contains('採用する前に、使うかどうかを本人に確かめて'));
  });

  test('提案の印は保存して読み直しても残り、旧データは不明のまま扱う', () {
    PlanMemo memo(Set<String>? suggested) => PlanMemo(
      what: 'a',
      who: 'b',
      why: 'c',
      how: 'd',
      nextStep: 'e',
      openQuestions: '',
      createdAt: DateTime(2026),
      version: 1,
      source: AnswerSource.remote,
      suggested: suggested,
    );
    expect(PlanMemo.fromJson(memo({'who'}).toJson()).suggested, {'who'});
    final old = PlanMemo.fromJson(memo(null).toJson());
    expect(old.suggested, isNull);
    expect(old.suggestionsUnknown, isTrue);
    // 提案のままの欄は「書けた欄」に数えない。
    expect(memo({'who', 'nextStep'}).filledFieldLabels, [
      '何を作る',
      'なぜ',
      'どうやって',
    ]);
  });

  test('「続かない」「〜したい」「〜けど」も、きっかけと使う人の答えとして残る', () {
    final memo = LocalMemoBuilder.build(
      title: '日記アプリ',
      version: 1,
      reviewDraft: true,
      answers: const [
        QaEntry(
          questionId: 'origin',
          question: 'このアイデアを思いついたきっかけは？',
          answer: '日記がいつも続かない',
          axis: 'why',
        ),
        QaEntry(
          questionId: 'motive',
          question: 'どうして自分で作りたいと思った？',
          answer: '自分を責めずに振り返ってみたい',
          axis: 'why',
        ),
        QaEntry(
          questionId: 'who',
          question: '誰に使ってほしい？',
          answer: '書くのは好きだけど三日坊主の人',
          axis: 'who',
        ),
      ],
    );
    expect(memo.why, '日記がいつも続かない。自分を責めずに振り返ってみたい');
    expect(memo.who, '書くのは好きだけど三日坊主の人');
    expect(memo.openQuestions, isEmpty);
    expect(memo.what, '日記アプリ');
  });

  test('AIなしで続きを掘っても、前の版で決めたことは消えない', () async {
    final first = PlanMemo(
      what: '日記アプリ',
      who: '三日坊主の人',
      why: '日記が続かない',
      how: '',
      nextStep: '紙に1行書く',
      openQuestions: '',
      catchCopy: '1行でいい日記',
      createdAt: DateTime(2026),
      version: 1,
      source: AnswerSource.remote,
      suggested: const {'catch'},
    );
    final next = await LocalBackend().summarize(
      idea: Idea(
        id: 'i',
        title: '日記アプリ',
        createdAt: DateTime(2026),
        memos: [first],
      ),
      history: const [
        QaEntry(
          questionId: 'who',
          question: '誰に使ってほしい？',
          answer: '夜に疲れている人',
          axis: 'who',
        ),
      ],
      version: 2,
      reviewDraft: true,
    );
    expect(next.who, '夜に疲れている人');
    expect(next.why, '日記が続かない');
    expect(next.nextStep, '紙に1行書く');
    expect(next.catchCopy, '1行でいい日記');
    expect(next.suggested, {'catch'});
  });

  test('長いきっかけは、最後の一文を引用する', () {
    expect(
      FallbackQuestions.quoteOf('${'本を読むのは昔から好きでした。' * 4}でも感想が残らないのが悔しい。'),
      'でも感想が残らないのが悔しい',
    );
    expect(FallbackQuestions.quoteOf('あ' * 80).runes.length, 45);
  });

  test('本人の回答をもとにした欄でも、言い回しが混ざれば「AIが整えた文」と示す', () {
    const history = [
      QaEntry(questionId: 'origin', question: 'きっかけは？', answer: _origin),
      QaEntry(questionId: 'motive', question: '理由は？', answer: _motive),
    ];
    PlanMemo parse(String why, {PlanMemo? latest}) => Prompts.parseMemo(
      jsonEncode({
        ..._aiMemo,
        'why': why,
        'basis': ['why=$_motive'],
      }),
      version: 1,
      reviewDraft: true,
      title: _title,
      history: history,
      latestMemo: latest,
    )!.copyWith(source: AnswerSource.remote);

    // 句読点だけの違いは、本人の言葉のまま。
    expect(parse('$_origin。$_motive。').originTag('why'), isNull);

    // 一文でも足されていれば印が付き、書き出しと保存にも残る。
    final mixed = parse('$_motive。読書を習慣にして人生を豊かにしたい。');
    expect(mixed.originTag('why'), 'AIが整えた文');
    expect(mixed.originTag('how'), 'AIの提案');
    expect(PlanMemo.fromJson(mixed.toJson()).reworded, {'why'});
    final idea = Idea(
      id: 'i',
      title: _title,
      createdAt: DateTime(2026),
      memos: [mixed],
    );
    expect(buildPlanDocument(idea), contains('（AIが整えた文）'));
    expect(buildDevBrief(idea), contains('回答と食い違うときは、回答を優先'));

    // 次の版で同じ文が返っても、本人の言葉には変わらない。
    expect(parse(mixed.why, latest: mixed).originTag('why'), 'AIが整えた文');
  });

  test('AIが引用を返さない、または本人が言っていない引用なら、すべて提案になる', () {
    for (final basis in [
      null,
      'why',
      ['why=読書を習慣にしたい', 'how', 3],
    ]) {
      final memo = Prompts.parseMemo(
        jsonEncode({..._aiMemo, 'basis': basis}),
        version: 1,
        reviewDraft: true,
        title: _title,
        history: const [
          QaEntry(questionId: 'origin', question: 'きっかけは？', answer: _origin),
        ],
      )!;
      expect(memo.isSuggested('why'), isTrue);
      expect(memo.reworded, isEmpty);
    }
  });

  test('AIへの依頼は、回答の言い直しではなく価値と体験の言語化を求める', () {
    for (final budget in [Prompts.standardBudget, Prompts.nanoBudget]) {
      final prompt = Prompts.summarize(
        title: _title,
        history: const [
          QaEntry(questionId: 'origin', question: 'きっかけは？', answer: _origin),
        ],
        reviewDraft: true,
        budget: budget,
      );
      expect(prompt, contains('- value:'));
      expect(prompt, contains('- experience:'));
      expect(prompt, contains('共通する願い'));
    }
    expect(
      Prompts.reviewMemoSchema['required'],
      containsAll(['value', 'experience']),
    );
  });

  test('価値と目指す体験は、保存し直しても書き出しても残る', () {
    final memo = Prompts.parseMemo(
      jsonEncode(_aiMemo),
      version: 1,
      reviewDraft: true,
      title: _title,
    )!;
    final restored = PlanMemo.fromJson(memo.toJson());
    expect(restored.value, _aiMemo['value']);
    expect(restored.experience, _aiMemo['experience']);
    final brief = buildDevBrief(
      Idea(
        id: 'i',
        title: _title,
        createdAt: DateTime(2026),
        memos: [restored],
      ),
    );
    expect(brief, contains('### アイデアの価値'));
    expect(brief, contains('### 目指す体験'));
  });
}
