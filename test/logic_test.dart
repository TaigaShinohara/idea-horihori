import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/fallback.dart';
import 'package:horihori/models.dart';
import 'package:horihori/prompts.dart';

Idea _idea({List<DigSession>? sessions, List<PlanMemo>? memos}) => Idea(
  id: '1',
  title: '天気で服を決めるアプリ',
  createdAt: DateTime(2026, 11, 20),
  sessions: sessions,
  memos: memos,
);

DigSession _sessionWith(int n) => DigSession(
  id: 's$n',
  startedAt: DateTime(2026, 11, 20),
  answers: List.generate(
    n,
    (i) => QaEntry(questionId: 'q$i', question: 'Q$i', answer: 'A$i'),
  ),
);

PlanMemo _memo(int v) => PlanMemo(
  what: 'w',
  who: 'u',
  why: 'y',
  how: 'h',
  nextStep: 'n',
  createdAt: DateTime(2026, 11, 20),
  version: v,
);

void main() {
  group('成長段階判定', () {
    test('登録直後は種', () {
      expect(_idea().stage, GrowthStage.seed);
      expect(_idea().growthValue, closeTo(0.08, 0.001));
    });
    test('回答があれば芽', () {
      final idea = _idea(sessions: [_sessionWith(1)]);
      expect(idea.stage, GrowthStage.sprout);
      expect(idea.growthValue, greaterThan(0.08));
      expect(idea.growthValue, lessThan(0.5));
    });
    test('回答だけでは半分まで。「まだ分からない」では伸びない', () {
      expect(
        _idea(sessions: [_sessionWith(9)]).growthValue,
        closeTo(0.5, 0.001),
      );
      final undecided = DigSession(
        id: 'u',
        startedAt: DateTime(2026, 11, 20),
        answers: const [
          QaEntry(
            questionId: 'q1',
            question: 'Q1',
            answer: 'まだ分からない',
            undecided: true,
          ),
        ],
      );
      expect(_idea(sessions: [undecided]).growthValue, closeTo(0.08, 0.001));
    });
    test('メモがあれば実（メモ優先）', () {
      final idea = _idea(sessions: [_sessionWith(3)], memos: [_memo(1)]);
      expect(idea.stage, GrowthStage.fruit);
      expect(idea.growthValue, closeTo(1.0, 0.01));
    });
    test('メモの保存回数では成長値が伸びない', () {
      final one = _idea(memos: [_memo(1)]).growthValue;
      final three = _idea(memos: [_memo(1), _memo(2), _memo(3)]).growthValue;
      expect(three, one);
    });
    test('書けた欄が増えるほど成長値が満ちる', () {
      PlanMemo partial(int v, {String how = '', String next = ''}) => PlanMemo(
        what: 'w',
        who: '',
        why: '',
        how: how,
        nextStep: next,
        createdAt: DateTime(2026, 11, 20),
        version: v,
      );
      final one = _idea(memos: [partial(1)]).growthValue;
      final three = _idea(
        memos: [partial(1, how: 'h', next: 'n')],
      ).growthValue;
      final five = _idea(memos: [_memo(1)]).growthValue;
      // 書けた割合がそのまま値になり、5欄すべてのときだけ満ちる。
      expect(one, closeTo(0.2, 0.001));
      expect(three, closeTo(0.6, 0.001));
      expect(five, closeTo(1.0, 0.001));
      // 回答で伸びた分より、メモを作って縮むことはない。
      expect(
        _idea(sessions: [_sessionWith(5)], memos: [partial(1)]).growthValue,
        closeTo(0.5, 0.001),
      );
      // 後の版で欄が減っても、過去の最大を保つ。
      expect(
        _idea(memos: [_memo(1), partial(2)]).growthValue,
        closeTo(1.0, 0.001),
      );
    });
  });

  group('フォールバック質問', () {
    test('7問の定型セット（きっかけ→体験→作りたい理由→使う人→形→助け方→最初の一歩）が順に出る', () {
      expect(FallbackQuestions.questions.length, 7);
      expect(FallbackQuestions.nextAfter(0)?.id, 'origin');
      expect(FallbackQuestions.nextAfter(1)?.id, 'why');
      expect(FallbackQuestions.nextAfter(2)?.id, 'motive');
      expect(FallbackQuestions.nextAfter(3)?.id, 'who');
      expect(FallbackQuestions.nextAfter(6)?.id, 'next');
      expect(FallbackQuestions.nextAfter(7), isNull);
    });
    test('全質問に選択肢が3つある', () {
      for (final q in FallbackQuestions.questions) {
        expect(q.choices.length, 3, reason: q.id);
      }
    });
    test('LocalBackendは既出質問を飛ばす', () async {
      final backend = LocalBackend();
      final history = [
        const QaEntry(questionId: 'origin', question: '', answer: '困ったことがあった'),
      ];
      final q = await backend.nextQuestion(idea: _idea(), history: history);
      expect(q.id, 'why');
    });
    test('LocalBackendは定型を使い切ると広げ質問を出す', () async {
      final backend = LocalBackend();
      final history = FallbackQuestions.questions
          .map((q) => QaEntry(questionId: q.id, question: q.text, answer: 'x'))
          .toList();
      final q = await backend.nextQuestion(idea: _idea(), history: history);
      expect(q.id, startsWith('extra'));
      expect(q.choices.length, 3);
    });
  });

  group('ローカルメモ整形', () {
    test('回答が型の各欄に埋まる', () {
      final answers = FallbackQuestions.questions
          .map(
            (q) => QaEntry(
              questionId: q.id,
              question: q.text,
              answer: q.choices.first,
              source: AnswerSource.local,
            ),
          )
          .toList();
      final memo = LocalMemoBuilder.build(
        title: '天気アプリ',
        answers: answers,
        version: 1,
      );
      expect(memo.who, '自分と同じことで困っている人');
      expect(memo.why, '自分が実際に困ったことがあった。困ったときにすぐ助かる');
      expect(memo.what, contains('天気アプリ'));
      expect(memo.what, contains('サッと記録する'));
      expect(memo.how, '自動でやってくれる');
      expect(memo.nextStep, 'まず自分が毎日使う');
      expect(memo.version, 1);
    });
    test('回答が無い欄は未掘りとして埋まる', () {
      final memo = LocalMemoBuilder.build(
        title: 'x',
        answers: const [],
        version: 2,
      );
      expect(memo.who, contains('まだ掘れていない'));
      expect(memo.nextStep, '続きを深掘りする');
      expect(memo.version, 2);
    });
  });

  group('プロンプト生成と応答解釈', () {
    test('質問プロンプトにタイトルと履歴が入る', () {
      final p = Prompts.nextQuestion(
        title: '天気アプリ',
        history: const [
          QaEntry(questionId: 'who', question: '誰の？', answer: '個人'),
        ],
      );
      expect(p, contains('天気アプリ'));
      expect(p, contains('誰の？'));
      expect(p, contains('個人'));
    });
    test('要約プロンプトに型のキーが入る', () {
      final p = Prompts.summarize(
        title: 'レシートで返品期限を覚える',
        note: 'レシート画像は端末外へ送らない。',
        history: const [
          QaEntry(questionId: 'q1', question: 'どんな場面？', answer: '期限を忘れた。'),
        ],
        latestMemo: _memo(1),
        budget: Prompts.compactNanoBudget,
      );
      for (final k in ['what', 'who', 'why', 'how', 'nextStep']) {
        expect(p, contains(k));
      }
      expect(p, contains('レシート画像は端末外へ送らない。'));
      expect(p, contains('期限を忘れた。'));
      expect(p.indexOf('元メモ'), lessThan(p.indexOf('今回のQ&A')));
      expect(p.indexOf('今回のQ&A'), lessThan(p.indexOf('参考情報')));
    });
    test('要約には予算内の元メモと回答を省略せずに入れる', () {
      final note = 'まずは手元のレシートで試す。${'使い方' * 64}。末尾の条件は画像を端末外へ送らないこと。';
      final answer = '紙に書いた返品期限を忘れた。${'経緯' * 145}。次は手入力で試したい。';
      final prompt = Prompts.summarize(
        title: '返品期限メモ',
        note: note,
        history: [
          QaEntry(questionId: 'q1', question: 'どんな場面？', answer: answer),
        ],
        latestMemo: _memo(1),
        budget: Prompts.compactNanoBudget,
      );
      expect(prompt, contains(note));
      expect(prompt, contains(answer));
      expect(prompt, contains('前回の企画メモ'));
    });
    test('長い元メモは前回メモより優先し、冒頭と末尾の条件を残す', () {
      final prompt = Prompts.summarize(
        title: '返品期限メモ',
        note: '冒頭の意図は返品期限を忘れないこと。${'説明' * 1200}末尾の条件はレシート画像を端末外へ送らないこと。',
        history: const [
          QaEntry(
            questionId: 'q1',
            question: 'どんな場面？',
            answer: '期限を知っていたが忘れた。',
          ),
        ],
        latestMemo: _memo(1),
        budget: Prompts.compactNanoBudget,
      );
      expect(prompt, contains('冒頭の意図は返品期限を忘れないこと。'));
      expect(prompt, contains('（元メモの一部を省略）'));
      expect(prompt, contains('末尾の条件はレシート画像を端末外へ送らないこと。'));
      expect(prompt, contains('期限を知っていたが忘れた。'));
      expect(prompt, isNot(contains('前回の企画メモ')));
    });
    test('質問JSONを解釈できる（フェンス付きでも）', () {
      final q = Prompts.parseQuestion(
        '```json\n{"id":"q1","text":"誰のため？","choices":["a","b","c"]}\n```',
      );
      expect(q, isNotNull);
      expect(q!.text, '誰のため？');
      expect(q.choices, ['a', 'b', 'c']);
    });
    test('壊れた応答は null', () {
      expect(Prompts.parseQuestion('こんにちは'), isNull);
      expect(Prompts.parseMemo('{}', version: 1), isNull);
    });
    test('メモJSONを解釈できる', () {
      final m = Prompts.parseMemo(
        '{"what":"W","who":"U","why":"Y","how":"H","nextStep":"N"}',
        version: 3,
      );
      expect(m, isNotNull);
      expect(m!.what, 'W');
      expect(m.version, 3);
    });
  });

  group('定型要約の出典', () {
    test('同じIDは最後の回答が使われる（再深掘り反映）', () {
      final memo = LocalMemoBuilder.build(
        title: 'x',
        answers: const [
          QaEntry(questionId: 'who', question: '誰に使ってほしい？', answer: '古い相手'),
          QaEntry(
            questionId: 'who',
            question: '対象をはっきりさせよう。誰に使ってほしい？',
            answer: '新しい相手',
          ),
        ],
        version: 2,
      );
      expect(memo.who, '新しい相手');
    });

    test('定型のIDや本文が似ていてもAIの回答は欄に割り当てない', () {
      final memo = LocalMemoBuilder.build(
        title: 'レシートアプリ',
        answers: const [
          QaEntry(
            questionId: 'who',
            question: '誰のためのアプリ？',
            answer: '忙しい親',
            source: AnswerSource.remote,
          ),
          QaEntry(
            questionId: 'who',
            question: '画像はどこに保存する？',
            answer: '画像は端末内だけに保存する',
          ),
        ],
        version: 1,
      );
      expect(memo.who, '（まだ掘れていない）');
      expect(memo.what, 'レシートアプリ');
    });

    test('自由な質問の回答で要約の空欄を埋めない', () {
      final memo = LocalMemoBuilder.build(
        title: 'x',
        answers: const [
          QaEntry(questionId: 'q1', question: '自由に教えて', answer: 'Aさん'),
          QaEntry(questionId: 'q2', question: '自由に教えて', answer: 'Bの悩み'),
        ],
        version: 1,
      );
      expect(memo.who, '（まだ掘れていない）');
      expect(memo.why, '（まだ掘れていない）');
    });

    test('定型5問の後の自由回答もWhatへ混ぜない', () {
      final answers = <QaEntry>[
        ...FallbackQuestions.questions.map(
          (q) => QaEntry(
            questionId: q.id,
            question: q.text,
            answer: q.choices.first,
          ),
        ),
        const QaEntry(questionId: 'q9', question: '自由に教えて', answer: '追加メモ'),
      ];
      final memo = LocalMemoBuilder.build(
        title: 'x',
        answers: answers,
        version: 1,
      );
      expect(memo.what, isNot(contains('追加メモ')));
      expect(memo.who, '自分と同じことで困っている人');
    });
  });

  group('ローカル深掘り2周目', () {
    test('履歴を現セッションだけに絞れば定型5問が最初から出る', () async {
      final backend = LocalBackend();
      // 1周目の全履歴では extra しか出ない（従来の不具合の再現確認）
      final fullHistory = FallbackQuestions.questions
          .map((q) => QaEntry(questionId: q.id, question: q.text, answer: 'x'))
          .toList();
      final withFull = await backend.nextQuestion(
        idea: _idea(),
        history: fullHistory,
      );
      expect(withFull.id, startsWith('extra'));

      // DigScreen がローカル時に渡す「現セッションのみ」の履歴では
      // 固定質問（思いついたきっかけ→どんな体験にしたいか→作りたい理由）の順に出る
      final q = await backend.nextQuestion(idea: _idea(), history: const []);
      expect(q.id, 'origin');
      final q2 = await backend.nextQuestion(
        idea: _idea(),
        history: const [
          QaEntry(
            questionId: 'origin',
            question: 'このアイデアを思いついたきっかけは？',
            answer: '困ったことがあった',
          ),
        ],
      );
      expect(q2.id, 'why');
      final q3 = await backend.nextQuestion(
        idea: _idea(),
        history: const [
          QaEntry(
            questionId: 'origin',
            question: 'このアイデアを思いついたきっかけは？',
            answer: '困ったことがあった',
          ),
          QaEntry(questionId: 'why', question: 'どんな体験にしたい？', answer: '楽になる'),
        ],
      );
      expect(q3.id, 'motive');
    });
  });

  group('シリアライズ往復', () {
    test('Idea の toJson/fromJson でセッションとメモが保たれる', () {
      final idea = _idea(sessions: [_sessionWith(2)], memos: [_memo(1)]);
      idea.sessions.first.pendingQuestion = FallbackQuestions.questions[4];
      final restored = Idea.fromJson(idea.toJson());
      expect(restored.title, idea.title);
      expect(restored.totalAnswers, 2);
      expect(restored.memos.length, 1);
      expect(restored.stage, GrowthStage.fruit);
      expect(restored.resumableSession?.pendingQuestion?.id, 'what');
    });
    test('未完了セッションだけ再開対象になる', () {
      final done = _sessionWith(5)..finished = true;
      final open = _sessionWith(1);
      final idea = _idea(sessions: [done, open]);
      expect(idea.resumableSession?.id, open.id);
      final allDone = _idea(sessions: [done]);
      expect(allDone.resumableSession, isNull);
    });
  });
}
