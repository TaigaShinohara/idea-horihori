import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/dig_mode.dart';
import 'package:horihori/first_dig.dart';
import 'package:horihori/fallback.dart';
import 'package:horihori/models.dart';

Idea _idea(String title, {String note = ''}) =>
    Idea(id: title, title: title, note: note, createdAt: DateTime(2026));

/// チップの先頭を押し続けて基本6問すべてに答える（定型経路）。
Future<List<DigQuestion>> _runBasic(
  Idea idea, {
  DigStyle style = DigStyle.friend,
}) async {
  final backend = LocalBackend();
  final history = <QaEntry>[];
  final asked = <DigQuestion>[];
  for (var i = 0; i < FallbackQuestions.questions.length; i++) {
    final q = await backend.nextQuestion(
      idea: idea,
      history: history,
      style: style,
      firstDig: i < 2
          ? FirstDigContext(firstAnswer: i == 0 ? null : history.first)
          : null,
    );
    asked.add(q);
    history.add(
      QaEntry(
        questionId: q.id,
        question: q.text,
        answer: q.choices.first,
        choices: q.choices,
        source: AnswerSource.local,
      ),
    );
  }
  return asked;
}

void main() {
  test('同じチップ回答でも、3問目以降の質問にタイトルが出る', () async {
    final a = await _runBasic(_idea('お弁当の献立ノート'));
    final b = await _runBasic(_idea('忘れ物チェッカー'));
    for (var i = 2; i < FallbackQuestions.questions.length; i++) {
      expect(a[i].text, contains('お弁当の献立ノート'), reason: a[i].id);
      expect(b[i].text, contains('忘れ物チェッカー'), reason: b[i].id);
      expect(a[i].text, isNot(b[i].text));
      expect(a[i].text.endsWith(FallbackQuestions.questions[i].text), isTrue);
    }
    // 題名があるときは、直前の回答を重ねて引用しない。
    expect(a[3].text, isNot(contains(a[2].choices.first)));
  });

  test('最初の一歩の選択肢にタイトルが入り、急かす語はない', () async {
    final q = (await _runBasic(_idea('お弁当の献立ノート'))).last;
    expect(q.choices.length, 3);
    for (final c in q.choices) {
      expect(c, contains('お弁当の献立ノート'));
      expect(c, isNot(contains('毎日')));
    }
  });

  test('形の選択肢は題材で出し分け、チップ回答では題材を決めない', () {
    List<String> f(String t, [List<QaEntry> h = const []]) =>
        FallbackQuestions.formChoicesFor(title: t, history: h);
    expect(f('旅のお店を探すアプリ'), isNot(f('写真を編集する')));
    expect(f('日記アプリ'), contains('サッと記録して見返せる'));
    expect(f('名前だけのアイデア'), ['サッと記録する', '毎日開く相棒', '作る・編集する道具']);
    // チップ「続けていて楽しい」だけでは習慣系に寄らない。
    final chip = QaEntry(
      questionId: 'why',
      question: 'q',
      answer: '続けていて楽しい',
      choices: const ['続けていて楽しい', 'a', 'b'],
    );
    expect(f('名前だけのアイデア', [chip]), f('名前だけのアイデア'));
    // 自由入力は題材として読む。
    const free = QaEntry(questionId: 'who', question: 'q', answer: '勉強中の学生');
    expect(f('名前だけのアイデア', [free]), contains('毎日ひらいて続けられる'));
    // 全系統が「アプリ」へ自然に続く形（〜する／〜できる／〜相棒／〜道具）。
    for (final t in ['作る', '探す', '習慣', '記録']) {
      for (final c in f(t)) {
        expect(
          c.endsWith('る') || c.endsWith('れる') || c.endsWith('きる'),
          isTrue,
          reason: c,
        );
      }
    }
  });

  test('未決・長文・かぎ括弧・記号だけの回答を引用に出さない', () {
    String line(String answer, {bool undecided = false}) =>
        FallbackQuestions.contextLine('タイトル', [
          QaEntry(
            questionId: 'who',
            question: 'q',
            answer: answer,
            undecided: undecided,
          ),
        ]);
    expect(line('まだ決めてない', undecided: true), '「タイトル」について');
    expect(line('😀!!'), '「タイトル」について');
    expect(line('とても長い回答がだらだらと続いていく文章で二十字を超えます'), '「タイトル」について');
    expect(line('忙しい人。それ以外も'), '「タイトル」について');
    expect(line('「引用」'), '「タイトル」について');
    expect(
      FallbackQuestions.contextLine('「引用」のアプリ', const []),
      contains('『引用』'),
    );
    expect(
      FallbackQuestions.contextLine('', [
        const QaEntry(questionId: 'who', question: 'q', answer: '忙しい人'),
      ]),
      '「忙しい人」を思い浮かべながら',
    );
    expect(
      FallbackQuestions.contextLine('とても長いタイトルがここに入ってしまった場合の例です', const []),
      contains('…'),
    );
  });

  test('上司モードでも本文末尾は定型のまま、メモ整形は定型回答として読む', () async {
    final qs = await _runBasic(_idea('献立ノート'), style: DigStyle.boss);
    expect(qs[2].text.contains('\n'), isTrue);
    final answers = [
      for (final q in qs)
        QaEntry(
          questionId: q.id,
          question: q.text,
          answer: q.choices.first,
          source: AnswerSource.local,
        ),
    ];
    final memo = LocalMemoBuilder.build(
      title: '献立ノート',
      answers: answers,
      version: 1,
    );
    expect(memo.who, answers[2].answer);
    expect(memo.what, contains(answers[3].answer));
    expect(memo.how, answers[4].answer);
    expect(memo.nextStep, answers[5].answer);
  });
}
