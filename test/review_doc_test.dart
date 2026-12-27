import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_device_ai/flutter_device_ai.dart';
import 'package:flutter_device_ai/flutter_device_ai_platform_interface.dart';
import 'package:flutter_device_ai/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/dev_brief.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/plan_document.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/screens/detail_screen.dart';
import 'package:horihori/screens/dig_screen.dart';
import 'package:horihori/store.dart';
import 'package:horihori/widgets/memo_review_pane.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'store_test.dart' show FakeSecretStore;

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

    testWidgets('キャッチコピー無しの下書きでは「書き足す」から追加できる', (tester) async {
      PlanMemo? changed;
      await pumpPane(
        tester,
        idea: idea(),
        memo: memo(catchCopy: ''),
        onChanged: (m) => changed = m,
      );
      expect(find.text('映画SNS'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'キャッチコピー'), findsOneWidget);
      await tester.ensureVisible(find.widgetWithText(TextButton, 'キャッチコピー'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'キャッチコピー'));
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

    test('詳細な企画書フィールド（主な機能と使い方・こだわりとやらないこと・長文）の解釈と往復', () {
      final detailedFeatures =
          '・起動後すぐに観た映画を選んで一番印象に残ったシーンを1行で投稿できる\n'
          '・ネタバレ防止のぼかしを自動でかけ、観た人だけがワンタップで開ける\n'
          '・同じシーンに心を動かされた人の感想だけが静かに並んで見える\n'
          '${'補足説明の文章を詳しく書いても500字上限で弾かれないことを検証する。' * 12}';
      expect(detailedFeatures.length, greaterThan(500));

      final parsed = Prompts.parseMemo(
        jsonEncode({
          'catch': '観た直後の熱量を、ネタバレなしで分かち合う。',
          'what': '映画を観終わった直後の余韻が残っているうちに、一番心に残った場面やセリフへの感想を残せるSNSアプリ。総合点や星の数ではなく、具体的なワンシーンへの共感でつながる。あとから自分だけの映画ノートとしても見返せる。',
          'who': '映画館からの帰り道や、自宅で配信を観終えた直後に「あの場面が良かった」と誰かに話したい映画好き。SNSに書くとネタバレになりそうで我慢していた人が使う。',
          'why': '既存の映画レビューサイトは長文の考察や点数評価が中心で、観た直後の素直な感動を気軽に書きにくい。ネタバレを気にして下書きのまま消してしまうモヤモヤをなくし、同じ場面が好きな人と安心して余韻を共有できる状態をつくる。',
          'how': '作品名を選んで心に残ったシーンと気持ちのタグを選ぶだけで30秒以内に投稿できる仕組みにする。未鑑賞の人には自動で伏せ字表示にし、観た人同士だけが感想を開けるようにする。',
          'features': detailedFeatures,
          'scope': '観た直後に迷わず30秒で書ける軽さを最優先で守る。最初の版では星評価・ランキング・フォロワー数表示・DM機能はあえて入れず、評価疲れや炎上が起きない場にする。',
          'openQuestions': '作品データの取得元APIの利用条件を確認する',
          'nextStep':
              'よく観る映画3本を題材にシーン投稿カードの手書きモックを作り、映画好きの友人2人に30秒で書けそうか試してもらう。',
        }),
        version: 1,
        reviewDraft: true,
      );
      expect(parsed, isNotNull);
      expect(parsed!.features, detailedFeatures);
      expect(parsed.scope, contains('星評価'));
      // 本人の回答に裏づけのない欄は、すべてAIの提案のまま。
      expect(parsed.filledFieldLabels, isEmpty);
      expect(parsed.copyWith(suggested: const {}).filledFieldLabels, [
        '何を作る',
        '誰に',
        'なぜ',
        'どうやって',
        '主な機能と使い方',
        'こだわりとやらないこと',
        '次の一歩',
      ]);

      final restored = PlanMemo.fromJson(parsed.toJson());
      expect(restored.features, detailedFeatures);
      expect(restored.scope, parsed.scope);

      // プロンプトが詳細企画書の各章を要求し、端末AI予算でも2000字未満に収まること
      final cloudPrompt = Prompts.summarize(
        title: '映画SNS',
        history: const [
          QaEntry(questionId: 'q1', question: 'きっかけは？', answer: '観た直後に語りたい'),
        ],
        reviewDraft: true,
      );
      expect(cloudPrompt, contains('詳細な企画書'));
      expect(cloudPrompt, contains('features'));
      expect(cloudPrompt, contains('scope'));

      final nanoPrompt = Prompts.summarize(
        title: 'あ' * 2000,
        note: 'い' * 2000,
        history: List.generate(
          40,
          (i) => QaEntry(
            questionId: 'q$i',
            question: '質問$i',
            answer: '回答$i ${'詳細' * 100}',
          ),
        ),
        budget: Prompts.nanoBudget,
        reviewDraft: true,
      );
      expect(nanoPrompt.runes.length, lessThan(2500));
    });

    test('端末AIの企画書生成では出力トークン上限を1536に広げる', () async {
      final original = FlutterDeviceAiPlatform.instance;
      addTearDown(() => FlutterDeviceAiPlatform.instance = original);
      final configs = <GenerationConfig?>[];
      final platform = _ConfigCapturingPlatform(
        configs: configs,
        responder: (_, _) => jsonEncode({
          'catch': '忘れる前に企画になる',
          'what': 'アイデアを育てるアプリ',
          'who': '個人開発者',
          'why': 'メモが埋もれる',
          'how': '質問に答える',
          'features': '・1行保存\n・深掘り質問\n・企画書生成',
          'scope': 'ログイン不要。最初の版では共同編集は入れない。',
          'openQuestions': '',
          'nextStep': '自分で3件試す',
        }),
      );
      FlutterDeviceAiPlatform.instance = platform;
      final backend = OnDeviceBackend(client: FlutterOnDeviceClient());
      final memo = await backend.summarize(
        idea: idea(),
        history: const [],
        version: 1,
        reviewDraft: true,
      );
      expect(memo.features, contains('企画書生成'));
      expect(memo.scope, contains('共同編集は入れない'));
      expect(configs.single?.maxTokens, 1536);
    });

    testWidgets('確認画面・詳細画面・書き出しに「主な機能と使い方」「こだわりとやらないこと」が一貫して出る', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final store = IdeaStore(secrets: FakeSecretStore());
      await store.load();

      PlanMemo? edited;
      final detailed = memo().copyWith(
        features: '・観た直後にシーンを1行で投稿\n・鑑賞済みマークでネタバレを自動解除',
        scope: '30秒で投稿できる軽さを守る。最初の版では点数評価やDMは入れない。',
      );
      await pumpPane(
        tester,
        idea: idea(),
        memo: detailed,
        onChanged: (m) => edited = m,
      );
      expect(find.text('主な機能と使い方'), findsOneWidget);
      expect(find.text('こだわりとやらないこと'), findsOneWidget);
      expect(find.textContaining('鑑賞済みマークでネタバレを自動解除'), findsOneWidget);

      await tester.ensureVisible(find.text('こだわりとやらないこと'));
      await tester.tap(find.text('こだわりとやらないこと'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '最初の版ではランキングとDMを入れない。');
      expect(edited?.scope, '最初の版ではランキングとDMを入れない。');

      final targetIdea = Idea(
        id: 'detail-1',
        title: '映画SNS',
        note: 'ネタバレを防ぐ',
        createdAt: DateTime(2026, 12, 7),
        memos: [edited!],
      );
      store.ideas.add(targetIdea);

      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(store: store, idea: targetIdea),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('観た直後の最高のシーンを、みんなで見つける。'), findsOneWidget);
      expect(find.text('主な機能と使い方'), findsOneWidget);
      expect(find.text('こだわりとやらないこと'), findsOneWidget);
      expect(find.text('最初の版ではランキングとDMを入れない。'), findsOneWidget);

      final doc = buildPlanDocument(targetIdea);
      expect(doc, contains('### 何を作る（企画の概要）'));
      expect(doc, contains('### 主な機能と使い方'));
      expect(doc, contains('### こだわりとやらないこと'));
      expect(doc, contains('最初の版ではランキングとDMを入れない。'));

      final brief = buildDevBrief(targetIdea);
      expect(brief, contains('## キャッチコピー'));
      expect(brief, contains('### 主な機能と使い方'));
      expect(brief, contains('### こだわりとやらないこと'));
    });
  });
}

class _ConfigCapturingPlatform extends FakeOnDeviceAiPlatform {
  _ConfigCapturingPlatform({required this.configs, super.responder})
    : super(
        availability: const OnDeviceAiAvailability(
          status: ModelFeatureStatus.available,
          reason: AvailabilityReason.ready,
          message: 'ready',
        ),
      );

  final List<GenerationConfig?> configs;

  @override
  Future<String> createSession({
    String? systemInstruction,
    List<OnDeviceAiTool>? tools,
    GenerationConfig? config,
  }) {
    configs.add(config);
    return super.createSession(
      systemInstruction: systemInstruction,
      tools: tools,
      config: config,
    );
  }
}
