// v0.6.7 の追加仕様: 固定質問（体験／ターゲット）・推奨マーカー・
// 最低3問ルール・具体化率・確認画面でテキストを隠さないこと。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/models.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/session_logic.dart';
import 'package:horihori/widgets/memo_review_pane.dart';

void main() {
  group('具体化率（本人の指定した階段）', () {
    test('回答数ごとの率が指定どおり', () {
      expect(concretenessPercent(0), 0);
      expect(concretenessPercent(3), 50);
      expect(concretenessPercent(4), 75);
      expect(concretenessPercent(5), 85);
      expect(concretenessPercent(6), 90);
      expect(concretenessPercent(7), 92);
      expect(concretenessPercent(8), 94);
      expect(concretenessPercent(9), 95);
      expect(concretenessPercent(13), 99);
      expect(concretenessPercent(14), 99.5);
      expect(concretenessPercent(15), 99.7);
      expect(concretenessPercent(16), 99.8);
      expect(concretenessPercent(17), 99.9);
      expect(concretenessPercent(18), 100);
    });

    test('100%を超えて答えても率は100のまま', () {
      expect(concretenessPercent(19), 100);
      expect(concretenessPercent(50), 100);
    });

    test('表示は整数は小数なし、小数は1桁', () {
      expect(concretenessLabel(3), '50%');
      expect(concretenessLabel(14), '99.5%');
      expect(concretenessLabel(18), '100%');
    });
  });

  group('推奨マーカー', () {
    test('末尾の（推奨）を見分け、保存用に外せる', () {
      expect(isRecommendedChoice('朝の散歩で使える（推奨）'), isTrue);
      expect(isRecommendedChoice('朝の散歩で使える'), isFalse);
      expect(stripRecommendedMark('朝の散歩で使える（推奨）'), '朝の散歩で使える');
      expect(stripRecommendedMark('朝の散歩で使える'), '朝の散歩で使える');
    });
  });

  group('固定質問の選択肢生成', () {
    test('parseChoices は3件までを検証して取り込む', () {
      final choices = Prompts.parseChoices('{"choices":["a（推奨）","b","c","d"]}');
      expect(choices, ['a（推奨）', 'b', 'c']);
      expect(Prompts.parseChoices('{"choices":["a"]}'), isNull);
      expect(Prompts.parseChoices('壊れた応答'), isNull);
      expect(Prompts.parseChoices('{"choices":["a","a","b"]}'), ['a', 'b']);
    });

    test('ターゲットの選択肢が人を指していなければ使わない', () {
      const features = '{"choices":["散歩の記録をつける（推奨）","道を提案する","写真を残す"]}';
      expect(Prompts.parseChoices(features, questionId: 'who'), isNull);
      // 体験の質問には人の判定をかけない。
      expect(Prompts.parseChoices(features, questionId: 'why'), hasLength(3));
      expect(
        Prompts.parseChoices(
          '{"choices":["運動不足が気になる会社員（推奨）","犬を飼っている家族","道を提案する"]}',
          questionId: 'who',
        ),
        ['運動不足が気になる会社員（推奨）', '犬を飼っている家族'],
      );
    });

    test('文の途中で切れた選択肢は使わない', () {
      expect(
        Prompts.parseChoices(
          '{"choices":["毎日を楽しくしたい人が（推奨）","犬を飼っている家族","散歩が日課の会社員"]}',
          questionId: 'who',
        ),
        ['犬を飼っている家族', '散歩が日課の会社員'],
      );
      expect(
        Prompts.parseChoices(
          '{"choices":["毎日の散歩を","記録が残るから","気持ちが軽くなる"]}',
          questionId: 'why',
        ),
        isNull,
      );
      // 「も」「の」「ため」で終わる言い切りは残す。
      expect(
        Prompts.parseChoices(
          '{"choices":["いつでも（推奨）","自分だけのもの","家族のため"]}',
          questionId: 'why',
        ),
        ['いつでも（推奨）', '自分だけのもの', '家族のため'],
      );
    });

    test('ターゲットの選択肢プロンプトは人で書くよう指示する', () {
      final prompt = Prompts.fixedQuestionChoices(
        title: '散歩アプリ',
        history: const [],
        questionText: 'ターゲットは？',
        questionId: 'who',
      );
      expect(prompt, contains('「使う人」を表す'));
    });

    test('選択肢プロンプトは質問文と履歴と推奨の指示を含む', () {
      final prompt = Prompts.fixedQuestionChoices(
        title: '返品期限メモ',
        note: 'レシート画像は送らない',
        history: const [
          QaEntry(
            questionId: 'why',
            question: '目指す体験は？',
            answer: '困ったときにすぐ助かる',
          ),
        ],
        questionText: 'ターゲットは？',
      );
      expect(prompt, contains('ターゲットは？'));
      expect(prompt, contains('困ったときにすぐ助かる'));
      expect(prompt, contains('（推奨）'));
    });

    test('3問目以降の質問プロンプトは企画書の不足と推奨を指示する', () {
      final prompt = Prompts.nextQuestion(
        title: '返品期限メモ',
        history: const [
          QaEntry(
            questionId: 'why',
            question: '目指す体験は？',
            answer: '困ったときにすぐ助かる',
          ),
        ],
      );
      expect(prompt, contains('企画書'));
      expect(prompt, contains('（推奨）'));
      expect(prompt, contains('困ったときにすぐ助かる'));
    });
  });

  testWidgets('確認画面は企画書表示で全文が読め、タップで編集欄が開く', (tester) async {
    final longText = List.filled(8, 'とても長い決めたことのテキスト').join('\n');
    final idea = Idea(
      id: 'i1',
      title: 'テスト企画',
      note: '',
      createdAt: DateTime(2026),
    );
    final memo = PlanMemo(
      what: longText,
      who: '使う人',
      why: '困るから',
      how: 'こうする',
      nextStep: 'まず試す',
      createdAt: DateTime(2026),
      version: 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MemoReviewPane(
            idea: idea,
            memo: memo,
            busy: false,
            canSave: true,
            onChanged: (_) {},
            onBlur: () {},
            onSave: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // v0.7.0: 初期表示は文書（入力欄は無い）。リード文は全文が読める。
    expect(find.byType(TextField), findsNothing);
    expect(find.text(longText), findsOneWidget);
    // タップすると、その場が全文表示の入力欄（行数上限なし）に切り替わる。
    await tester.tap(find.text(longText));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == longText,
      ),
    );
    expect(field.maxLines, isNull);
  });
}
