import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/models.dart';
import 'package:horihori/plan_document.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/screens/dig_screen.dart';
import 'package:horihori/widgets/memo_review_pane.dart';

/// v0.7.0: 確認画面の「企画書」レイアウトとキャッチコピーの検証。
void main() {
  group('キャッチコピーのデータ経路', () {
    test('parseMemo（確認用）が catch を catchCopy に取り込む', () {
      final memo = Prompts.parseMemo(
        '{"catch":"忘れる前に、企画になる。","what":"アプリ","who":"自分",'
        '"why":"消える","how":"質問で育てる","openQuestions":"",'
        '"nextStep":"1件試す"}',
        version: 1,
        reviewDraft: true,
      );
      expect(memo, isNotNull);
      expect(memo!.catchCopy, '忘れる前に、企画になる。');
    });

    test('PlanMemo の JSON 往復で catchCopy が保たれる', () {
      final memo = PlanMemo(
        what: 'w',
        who: 'u',
        why: 'y',
        how: 'h',
        nextStep: 'n',
        createdAt: DateTime(2026, 12, 7),
        version: 2,
        catchCopy: 'キャッチ',
      );
      final restored = PlanMemo.fromJson(memo.toJson());
      expect(restored.catchCopy, 'キャッチ');
      // 旧データ（キー無し）は空文字で読める。
      final legacy = PlanMemo.fromJson({...memo.toJson()}..remove('catchCopy'));
      expect(legacy.catchCopy, '');
    });

    test('企画書テキストにキャッチコピーが決めたことより前に出る', () {
      final idea = Idea(
        id: 'i1',
        title: '題',
        note: '',
        createdAt: DateTime(2026),
        memos: [
          PlanMemo(
            what: 'アプリ',
            who: '自分',
            why: '消える',
            how: '質問',
            nextStep: '試す',
            openQuestions: '',
            catchCopy: '忘れる前に、企画になる。',
            createdAt: DateTime(2026, 12, 7),
            version: 1,
          ),
        ],
      );
      final doc = buildPlanDocument(idea);
      expect(doc, contains('## キャッチコピー'));
      expect(doc.indexOf('忘れる前に、企画になる。'), lessThan(doc.indexOf('## 決めたこと')));
    });
  });

  group('v0.7.1: 推奨の見せ方と、やさしい言葉づかい', () {
    test('質問・選択肢・下書きのプロンプトに「やさしい日本語」の指示が入る', () {
      final next = Prompts.nextQuestion(title: '題', history: const []);
      expect(next, contains('やさしい日本語'));
      final fixed = Prompts.fixedQuestionChoices(
        title: '題',
        history: const [],
        questionText: '目指す体験は？',
      );
      expect(fixed, contains('やさしい日本語'));
      final draft = Prompts.summarize(
        title: '題',
        history: const [],
        reviewDraft: true,
      );
      expect(draft, contains('やさしい日本語'));
    });

    testWidgets('推奨だけでは枠に色が付かず、選択中だけ色枠になる', (tester) async {
      Color? borderColor(WidgetTester t) {
        final container = t
            .widgetList<Container>(find.byType(Container))
            .firstWhere((c) => c.decoration is BoxDecoration);
        return (container.decoration as BoxDecoration).border?.top.color;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChoiceRow(
              label: '選択肢（推奨）',
              selected: false,
              recommended: true,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(borderColor(tester), Colors.transparent);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChoiceRow(
              label: '選択肢（推奨）',
              selected: true,
              recommended: true,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(borderColor(tester), isNot(Colors.transparent));
      expect(find.byType(ChoiceRow), findsOneWidget);
    });
  });

  group('企画書レイアウト', () {
    Idea idea({ConceptSet? conceptSet}) => Idea(
      id: 'i1',
      title: '映画SNS',
      note: '',
      createdAt: DateTime(2026),
      conceptSet: conceptSet,
    );

    PlanMemo memo({String catchCopy = '観た直後の最高のシーンを、みんなで見つける。'}) => PlanMemo(
      what: '映画の感想を共有するSNS',
      who: '映画ファン',
      why: '共感を呼ぶシーンを発見するため',
      how: '感情タグとAIスコアで質を担保する',
      nextStep: '投稿画面のモックを1枚作る',
      openQuestions: '導線は未定',
      catchCopy: catchCopy,
      createdAt: DateTime(2026, 12, 7),
      version: 1,
      source: AnswerSource.onDevice,
    );

    Future<void> pumpPane(
      WidgetTester tester, {
      required Idea idea,
      required PlanMemo memo,
      ValueChanged<PlanMemo>? onChanged,
      bool canSave = true,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MemoReviewPane(
              idea: idea,
              memo: memo,
              busy: false,
              canSave: canSave,
              onChanged: onChanged ?? (_) {},
              onBlur: () {},
              onSave: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('キャッチコピーが見出しになり、入力欄は初期表示されない', (tester) async {
      await pumpPane(tester, idea: idea(), memo: memo());
      expect(find.text('企画メモ'), findsOneWidget);
      expect(find.text('キャッチコピー'), findsOneWidget);
      expect(find.text('観た直後の最高のシーンを、みんなで見つける。'), findsOneWidget);
      expect(find.text('映画の感想を共有するSNS'), findsOneWidget);
      expect(find.text('次の一歩'), findsOneWidget);
      expect(find.text('投稿画面のモックを1枚作る'), findsOneWidget);
      expect(find.text('未確認のこと'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      // 見出しは大きく太字。
      final headline = tester.widget<Text>(find.text('観た直後の最高のシーンを、みんなで見つける。'));
      expect(headline.style?.fontSize, 24);
      expect(headline.style?.fontWeight, FontWeight.w800);
    });

    testWidgets('コンセプト設定済みならコンセプトが見出しになる', (tester) async {
      await pumpPane(
        tester,
        idea: idea(
          conceptSet: ConceptSet(
            concept: '思いつきを放っておかない',
            pillars: const ['a', 'b', 'c'],
            updatedAt: DateTime(2026),
          ),
        ),
        memo: memo(),
      );
      expect(find.text('コンセプト'), findsOneWidget);
      final headline = tester.widget<Text>(find.text('思いつきを放っておかない'));
      expect(headline.style?.fontSize, 24);
      // キャッチコピーは一段小さい見出しとして併記される。
      expect(find.text('観た直後の最高のシーンを、みんなで見つける。'), findsOneWidget);
    });

    testWidgets('セクションをタップすると編集でき、変更が通知される', (tester) async {
      PlanMemo? changed;
      await pumpPane(
        tester,
        idea: idea(),
        memo: memo(),
        onChanged: (m) => changed = m,
      );
      await tester.tap(find.text('映画ファン'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), '映画好きの友人同士');
      expect(changed?.who, '映画好きの友人同士');
      // キャッチコピーも編集内容に保たれる。
      expect(changed?.catchCopy, '観た直後の最高のシーンを、みんなで見つける。');
    });

    testWidgets('キャッチコピー無しの下書きでは「書く」タイルから追加できる', (tester) async {
      PlanMemo? changed;
      await pumpPane(
        tester,
        idea: idea(),
        memo: memo(catchCopy: ''),
        onChanged: (m) => changed = m,
      );
      expect(find.text('映画SNS'), findsOneWidget);
      expect(find.text('キャッチコピーを足す'), findsOneWidget);
      await tester.tap(find.text('キャッチコピーを足す'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '新しいキャッチ');
      expect(changed?.catchCopy, '新しいキャッチ');
    });

    testWidgets('保存ボタン上の案内は、状態ごとに短い1つだけ出る', (tester) async {
      final empty = PlanMemo(
        what: '',
        who: '',
        why: '',
        how: '',
        nextStep: '',
        createdAt: DateTime(2026, 12, 7),
        version: 1,
      );
      const cannot = 'どれか1つの欄を書くと保存できます。';
      const noFruit = 'このまま保存できます。「実」は、欄を書いて保存したときに付きます。';
      await pumpPane(tester, idea: idea(), memo: empty, canSave: false);
      expect(find.text(cannot), findsOneWidget);
      expect(find.text(noFruit), findsNothing);
      await pumpPane(tester, idea: idea(), memo: empty);
      expect(find.text(cannot), findsNothing);
      expect(find.text(noFruit), findsOneWidget);
      await pumpPane(tester, idea: idea(), memo: memo());
      expect(find.text(cannot), findsNothing);
      expect(find.text(noFruit), findsNothing);
    });
  });
}
