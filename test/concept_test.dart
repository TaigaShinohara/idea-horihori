import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/concept_draft.dart';
import 'package:horihori/dev_brief.dart';
import 'package:horihori/dig_mode.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/plan_document.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/screens/concept_screen.dart';
import 'package:horihori/screens/detail_screen.dart';
import 'package:horihori/screens/dig_screen.dart';
import 'package:horihori/store.dart';
import 'package:horihori/widgets/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _CapturingSummarizeBackend extends ResilientBackend {
  _CapturingSummarizeBackend() : super(null);

  Idea? summarizedIdea;

  @override
  Future<PlanMemo> summarize({
    required Idea idea,
    required List<QaEntry> history,
    required int version,
    DigStyle style = DigStyle.friend,
    bool templateOnly = false,
    bool reviewDraft = false,
  }) async {
    summarizedIdea = idea;
    return _memo();
  }
}

class _FailingConceptBackend extends ResilientBackend {
  _FailingConceptBackend({this.shouldFail = true}) : super(null);

  bool shouldFail;
  int draftCalls = 0;

  @override
  Future<ConceptSet> draftConcept({
    required Idea idea,
    bool templateOnly = false,
  }) async {
    draftCalls++;
    if (shouldFail) {
      throw StateError('network error');
    }
    return _concept();
  }
}

class _BackendOverrideStore extends IdeaStore {
  _BackendOverrideStore({required this.customBackend, super.secrets});

  final ResilientBackend customBackend;

  @override
  ResilientBackend backend() => customBackend;
}

PlanMemo _memo() => PlanMemo(
  what: '散歩中に思いつきを声で残せるアプリ',
  who: '散歩好きのメモ魔',
  why: '歩きながらだとメモを取る手が止まってしまう',
  how: '声で吹き込むと自動で整理される',
  nextStep: '録音の試作を作る',
  createdAt: DateTime(2026, 11, 29),
  version: 1,
);

ConceptSet _concept() => ConceptSet(
  concept: '散歩のひらめきを、手を止めずに残す',
  pillars: const ['声だけで完結', 'あとから探せる', '歩く邪魔をしない'],
  updatedAt: DateTime(2026, 11, 29),
);

Idea _idea({bool withMemo = true, bool withConcept = false}) => Idea(
  id: 'i1',
  title: '散歩メモ',
  note: '歩きながらメモしたい',
  createdAt: DateTime(2026, 11, 29),
  memos: withMemo ? [_memo()] : const [],
  conceptSet: withConcept ? _concept() : null,
);

void main() {
  group('ConceptSet: 保存と復元', () {
    test('Idea の JSON ラウンドトリップで保持される', () {
      final restored = Idea.fromJson(
        jsonDecode(jsonEncode(_idea(withConcept: true).toJson()))
            as Map<String, dynamic>,
      );
      expect(restored.conceptSet, isNotNull);
      expect(restored.conceptSet!.concept, '散歩のひらめきを、手を止めずに残す');
      expect(restored.conceptSet!.pillars, ['声だけで完結', 'あとから探せる', '歩く邪魔をしない']);
    });

    test('旧データ（conceptSet なし）は null で読める', () {
      final json = _idea().toJson()..remove('conceptSet');
      final restored = Idea.fromJson(json);
      expect(restored.conceptSet, isNull);
    });
  });

  group('Prompts.parseConcept', () {
    test('正常なJSONを受け取る', () {
      final set = Prompts.parseConcept(
        '{"concept":"歩く人のためのメモ","pillars":["声だけ","探せる","邪魔しない"]}',
      );
      expect(set, isNotNull);
      expect(set!.pillars.length, 3);
    });

    test('ピラーが3つでない・重複・空は null', () {
      expect(
        Prompts.parseConcept('{"concept":"x","pillars":["a","b"]}'),
        isNull,
      );
      expect(
        Prompts.parseConcept('{"concept":"x","pillars":["a","a","b"]}'),
        isNull,
      );
      expect(
        Prompts.parseConcept('{"concept":"","pillars":["a","b","c"]}'),
        isNull,
      );
      expect(Prompts.parseConcept('not json'), isNull);
    });
  });

  group('プロンプトへの差し込み', () {
    test('nextQuestion にコンセプトとピラーが入る', () {
      final prompt = Prompts.nextQuestion(
        title: '散歩メモ',
        history: const [],
        conceptSet: _concept(),
      );
      expect(prompt, contains('散歩のひらめきを、手を止めずに残す'));
      expect(prompt, contains('声だけで完結'));
      expect(prompt, contains('ぶれないように'));
    });

    test('未定義ならコンセプト欄は出ない', () {
      final prompt = Prompts.nextQuestion(title: '散歩メモ', history: const []);
      expect(prompt, isNot(contains('コアピラー')));
    });

    test('summarize にもコンセプトが入る', () {
      final prompt = Prompts.summarize(
        title: '散歩メモ',
        history: const [],
        conceptSet: _concept(),
      );
      expect(prompt, contains('歩く邪魔をしない'));
    });

    test('conceptDraft は企画メモを土台にする', () {
      final prompt = Prompts.conceptDraft(title: '散歩メモ', memo: _memo());
      expect(prompt, contains('散歩中に思いつきを声で残せるアプリ'));
      expect(prompt, contains('コアピラー'));
    });
  });

  group('ローカル下書き', () {
    test('LocalConceptDraft は必ず3つのピラーを返す', () {
      final draft = LocalConceptDraft.generate(memo: _memo());
      expect(draft.concept, isNotEmpty);
      expect(draft.pillars.length, 3);
      expect(draft.pillars.toSet().length, 3);
    });

    test('ResilientBackend はローカル下書きに source=local を付ける', () async {
      final backend = ResilientBackend(null);
      final draft = await backend.draftConcept(idea: _idea());
      expect(draft.pillars.length, 3);
      expect(draft.source, AnswerSource.local);
    });
  });

  group('書き出しへの反映', () {
    test('企画書にコンセプト節が入る', () {
      final doc = buildPlanDocument(_idea(withConcept: true));
      expect(doc, contains('## コンセプト'));
      expect(doc, contains('声だけで完結'));
    });

    test('指示書にもコンセプト節が入る', () {
      final brief = buildDevBrief(_idea(withConcept: true));
      expect(brief, contains('## コアピラー（守るべき柱）'));
    });

    test('未定義なら節は出ない', () {
      expect(buildPlanDocument(_idea()), isNot(contains('## コンセプト')));
    });
  });

  group('widget: 詳細画面のコンセプト表示', () {
    Future<IdeaStore> loadedStoreWith(Idea idea) async {
      SharedPreferences.setMockInitialValues({});
      final store = IdeaStore(secrets: FakeSecretStore());
      await store.load();
      final added = await store.addIdea(idea.title, idea.note);
      added.memos.addAll(idea.memos);
      added.conceptSet = idea.conceptSet;
      await store.updateIdea(added);
      return store;
    }

    ThemeData theme() => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: kAccent),
      scaffoldBackgroundColor: Colors.transparent,
    );

    testWidgets('未定義なら「コンセプトを決める」が出る', (tester) async {
      final store = await loadedStoreWith(_idea());
      final idea = store.visibleIdeas.first;
      await tester.pumpWidget(
        MaterialApp(theme: theme(), home: DetailScreen(store: store, idea: idea)),
      );
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('コンセプトを決める'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('コンセプトを決める'), findsOneWidget);
    });

    testWidgets('定義済みならコンセプトとピラーが見える', (tester) async {
      final store = await loadedStoreWith(_idea(withConcept: true));
      final idea = store.visibleIdeas.first;
      await tester.pumpWidget(
        MaterialApp(theme: theme(), home: DetailScreen(store: store, idea: idea)),
      );
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('散歩のひらめきを、手を止めずに残す'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('散歩のひらめきを、手を止めずに残す'), findsOneWidget);
      expect(find.text('声だけで完結'), findsOneWidget);
    });

    testWidgets('コンセプト編集画面は定義済みの値で開く', (tester) async {
      final store = await loadedStoreWith(_idea(withConcept: true));
      final idea = store.visibleIdeas.first;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme(),
          home: ConceptScreen(store: store, idea: idea),
        ),
      );
      await tester.pump();
      expect(find.text('散歩のひらめきを、手を止めずに残す'), findsOneWidget);
      expect(find.text('声だけで完結'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('保存する'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      expect(find.text('保存する'), findsOneWidget);
    });

    testWidgets('生成エラー時もエラーと再試行ボタンの下に入力フォームが残り手動編集・保存できる', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final backend = _FailingConceptBackend(shouldFail: true);
      final store = _BackendOverrideStore(
        customBackend: backend,
        secrets: FakeSecretStore(),
      );
      await store.load();
      final idea = await store.addIdea('散歩メモ', '歩きながらメモしたい');
      idea.memos.add(_memo());
      await store.updateIdea(idea);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme(),
          home: ConceptScreen(store: store, idea: idea),
        ),
      );
      await tester.pumpAndSettle();

      // エラーカードと「やり直す」ボタンが表示される
      expect(
        find.text('下書きを作れませんでした。通信状態を確認して、もう一度お試しください。'),
        findsOneWidget,
      );
      expect(find.text('やり直す'), findsOneWidget);

      // 入力欄は隠れず編集でき、glassInputDecoration（filled）が使われている
      final conceptField = find.byType(TextField).first;
      expect(conceptField, findsOneWidget);
      final decoration = tester.widget<TextField>(conceptField).decoration;
      expect(decoration?.filled, isTrue);
      expect(decoration?.fillColor, isNotNull);

      await tester.enterText(conceptField, '手動で作ったコンセプト');
      await tester.pump();

      for (var i = 0; i < 3; i++) {
        final label = find.text('コアピラー ${i + 1}');
        await tester.scrollUntilVisible(
          label,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        final fields = find.byType(TextField);
        await tester.enterText(fields.at(i + 1), '手動ピラー${i + 1}');
        await tester.pump();
      }

      await tester.scrollUntilVisible(
        find.text('保存する'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(find.text('保存する'));
      await tester.pumpAndSettle();

      expect(idea.conceptSet, isNotNull);
      expect(idea.conceptSet!.concept, '手動で作ったコンセプト');
      expect(idea.conceptSet!.pillars, ['手動ピラー1', '手動ピラー2', '手動ピラー3']);
    });

    testWidgets('生成エラー後に「やり直す」で再生成に成功するとエラーが消えて下書きが入る', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final backend = _FailingConceptBackend(shouldFail: true);
      final store = _BackendOverrideStore(
        customBackend: backend,
        secrets: FakeSecretStore(),
      );
      await store.load();
      final idea = await store.addIdea('散歩メモ', '歩きながらメモしたい');
      idea.memos.add(_memo());
      await store.updateIdea(idea);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme(),
          home: ConceptScreen(store: store, idea: idea),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('やり直す'), findsOneWidget);
      expect(backend.draftCalls, 1);

      backend.shouldFail = false;
      await tester.tap(find.text('やり直す'));
      await tester.pumpAndSettle();

      expect(backend.draftCalls, 2);
      expect(find.text('やり直す'), findsNothing);
      expect(find.text('散歩のひらめきを、手を止めずに残す'), findsOneWidget);
      expect(find.text('声だけで完結'), findsOneWidget);
    });

    testWidgets('深掘り画面の上部にコンセプト帯が出る', (tester) async {
      final store = await loadedStoreWith(_idea(withConcept: true));
      store.updateOnDeviceStatusCache(
        const OnDeviceCheck(OnDeviceStatus.unavailable),
      );
      final idea = store.visibleIdeas.first;
      await tester.pumpWidget(
        MaterialApp(theme: theme(), home: DigScreen(store: store, idea: idea)),
      );
      await tester.pumpAndSettle();
      expect(find.text('散歩のひらめきを、手を止めずに残す'), findsOneWidget);
      expect(find.textContaining('歩く邪魔をしない'), findsOneWidget);
    });

    testWidgets('深掘りまとめ時に idea.conceptSet が backend.summarize へ渡される', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final backend = _CapturingSummarizeBackend();
      final store = _BackendOverrideStore(
        customBackend: backend,
        secrets: FakeSecretStore(),
      );
      await store.load();
      store.updateOnDeviceStatusCache(
        const OnDeviceCheck(OnDeviceStatus.unavailable),
      );
      final added = await store.addIdea('散歩メモ', '歩きながらメモしたい');
      added.conceptSet = _concept();
      added.sessions.add(
        DigSession(
          id: 's-complete',
          startedAt: DateTime(2026, 11, 29),
          answers: List.generate(
            AppConfig.questionsPerSession,
            (i) => QaEntry(
              questionId: 'q$i',
              question: '質問$i',
              answer: '回答$i',
            ),
          ),
        ),
      );
      await store.updateIdea(added);

      await tester.pumpWidget(
        MaterialApp(theme: theme(), home: DigScreen(store: store, idea: added)),
      );
      await tester.pumpAndSettle();

      expect(backend.summarizedIdea, isNotNull);
      expect(backend.summarizedIdea!.conceptSet, isNotNull);
      expect(
        backend.summarizedIdea!.conceptSet!.concept,
        '散歩のひらめきを、手を止めずに残す',
      );
      expect(
        backend.summarizedIdea!.conceptSet!.pillars,
        ['声だけで完結', 'あとから探せる', '歩く邪魔をしない'],
      );
    });
  });
}
