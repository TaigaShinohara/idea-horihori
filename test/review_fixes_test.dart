import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/fallback.dart';
import 'package:horihori/google_workspace.dart';
import 'package:horihori/google_workspace_config.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/screens/home_screen.dart';
import 'package:horihori/screens/settings_screen.dart';
import 'package:horihori/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'store_test.dart' show FakeSecretStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const readableMemo = {
    'what': '残るメモ',
    'who': '自分',
    'why': '',
    'how': '',
    'nextStep': '',
    'createdAt': '2026-01-03T00:00:00.000',
    'version': 1,
  };

  Map<String, Object> readableIdea() => {
    'id': 'good',
    'title': '残す企画',
    'note': '読めるメモ',
    'createdAt': '2026-01-01T00:00:00.000',
    'sessions': [
      {
        'id': 's1',
        'startedAt': '2026-01-02T00:00:00.000',
        'answers': [
          {'questionId': 'q', 'question': '誰に？', 'answer': '自分'},
          {'questionId': 7},
        ],
      },
    ],
    'memos': [
      readableMemo,
      {'what': 1},
    ],
  };

  test('壊れた回答と企画メモだけを飛ばし、読める内容は残す', () async {
    final raw = jsonEncode([
      readableIdea(),
      {'id': 7, 'title': '壊れた件'},
    ]);
    SharedPreferences.setMockInitialValues({AppConfig.prefsIdeasKey: raw});
    final store = IdeaStore(secrets: FakeSecretStore());
    await store.load();

    expect(store.ideas, hasLength(1));
    expect(store.ideas.single.title, '残す企画');
    expect(store.ideas.single.note, '読めるメモ');
    expect(store.ideas.single.sessions.single.answers.single.answer, '自分');
    expect(store.ideas.single.memos.single.what, '残るメモ');
    expect(store.recoveryPending, isTrue);
    expect(store.dismissRecoveryNotice(), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AppConfig.prefsIdeasBackupKey), raw);

    final kept = await store.addIdea('あとから足した', '');
    // 完全削除は退避からも消えるので、一覧から欠けた状態を直接作る。
    store.ideas.removeWhere((idea) => idea.id == 'good');
    final outcome = await store.restoreIdeasFromBackup();

    expect(outcome.addedIdeas, 1);
    expect(store.recoveryPending, isFalse);
    expect(store.ideasRecoveryNotice, isNull);
    expect(
      store.ideas.map((idea) => idea.title),
      containsAll(['残す企画', 'あとから足した']),
    );
    expect(
      store.ideas.singleWhere((idea) => idea.id == kept.id).title,
      'あとから足した',
    );
    expect(prefs.getString(AppConfig.prefsIdeasBackupKey), raw);
    expect(
      store.ideas.singleWhere((idea) => idea.id == 'good').memos.single.what,
      '残るメモ',
    );
  });

  test('読めない退避データでは今のアイデアを消さず、案内も残す', () async {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefsIdeasKey: '{broken json',
    });
    final store = IdeaStore(secrets: FakeSecretStore());
    await store.load();
    final added = await store.addIdea('残す', '');

    await expectLater(
      store.restoreIdeasFromBackup(),
      throwsA(isA<StoreFailure>()),
    );

    expect(store.ideas.single.id, added.id);
    expect(store.recoveryPending, isTrue);
    expect(store.ideasRecoveryNotice, isNotNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AppConfig.prefsIdeasBackupKey), '{broken json');
  });

  test('決まったことがないメモは実にせず、保存したメモの点数は残る', () {
    final empty = PlanMemo(
      what: '',
      who: '',
      why: '',
      how: '',
      nextStep: '',
      createdAt: DateTime(2026),
      version: 1,
      openQuestions: 'まだ決まっていない',
    );
    final idea = Idea(
      id: '1',
      title: '空',
      createdAt: DateTime(2026),
      sessions: [
        DigSession(
          id: 's',
          startedAt: DateTime(2026),
          answers: const [QaEntry(questionId: 'q', question: 'Q', answer: 'A')],
        ),
      ],
      memos: [empty],
    );
    expect(idea.stage, GrowthStage.sprout);
    expect(empty.filledFieldLabels, isEmpty);

    final saved = PlanMemo(
      what: '形',
      who: '自分',
      why: '',
      how: '手で作る',
      nextStep: '1画面試す',
      createdAt: DateTime(2026),
      version: 1,
      openQuestions: '',
    );
    expect(saved.filledFieldLabels, ['何を作る', '誰に', 'どうやって', '次の一歩']);
    // 穴埋め文と既定の次の一歩は「書けた欄」に数えない。
    expect(
      saved
          .copyWith(who: '（まだ掘れていない）', nextStep: '続きを深掘りする')
          .filledFieldLabels,
      ['何を作る', 'どうやって'],
    );
  });

  test('最初の質問の回答は対応する欄に入り、AIの下書きは言い換えでも欄に残る', () {
    const audience = QaEntry(
      questionId: 'guided_1_audience',
      question: '誰が使う？',
      answer: '自分のための記録',
      axis: 'audience',
    );
    final local = LocalMemoBuilder.build(
      title: '記録',
      answers: const [audience],
      version: 1,
      reviewDraft: true,
    );
    expect(local.who, '自分のための記録');
    expect(local.filledFieldLabels, contains('誰に'));

    const original = QaEntry(
      questionId: 'who',
      question: '誰のため？',
      answer: '自分みたいな個人',
      source: AnswerSource.local,
      choices: ['自分みたいな個人', '家族', 'みんな'],
    );
    final grounded = Prompts.parseMemo(
      jsonEncode({
        'what': '個人向けの新しい記録アプリ',
        'who': '自分みたいな個人',
        'why': 'none',
        'how': 'none',
        'nextStep': 'none',
        'openQuestions': 'none',
      }),
      version: 1,
      reviewDraft: true,
      history: const [original],
    );
    expect(grounded, isNotNull);
    expect(grounded!.who, '自分みたいな個人');
    // v0.6.8: AIの言い換えも「決めたこと」に残す（未確認へ回さない）。
    expect(grounded.what, '個人向けの新しい記録アプリ');
    expect(grounded.openQuestions, isNot(contains('個人向けの新しい記録アプリ')));
  });

  test('続きを書いたアイデアが一覧の上に来る', () async {
    final store = IdeaStore(secrets: FakeSecretStore());
    await store.load();
    final older = await store.addIdea('古い', '');
    await store.addIdea('新しい', '');
    expect(store.visibleIdeas.first.title, '新しい');
    older.memos.add(
      PlanMemo(
        what: '続き',
        who: '自分',
        why: '',
        how: '',
        nextStep: '',
        createdAt: DateTime.now().add(const Duration(days: 1)),
        version: 1,
      ),
    );
    expect(store.visibleIdeas.first.title, '古い');
    expect(store.visibleIdeas.first.stage, GrowthStage.fruit);
  });

  test('使えない端末の記憶は次の起動でも残る', () async {
    final store = IdeaStore(secrets: FakeSecretStore());
    await store.load();
    store.updateOnDeviceStatusCache(
      const OnDeviceCheck(OnDeviceStatus.unavailable, 'この端末では使えません'),
    );
    await store.flushOnDeviceStatusCache();

    final reloaded = IdeaStore(secrets: FakeSecretStore());
    await reloaded.load();
    expect(reloaded.cachedOnDeviceStatus?.status, OnDeviceStatus.unavailable);
    expect(reloaded.cachedOnDeviceStatus?.message, 'この端末では使えません');
  });

  test('ドキュメントを開けないときは案内を返し、例外を外へ出さない', () async {
    final blocked = await GoogleWorkspaceService.openExternalDocument(
      Uri.parse('https://example.com/doc'),
    );
    expect(blocked, contains('安全に開けない'));

    final failed = await GoogleWorkspaceService.openExternalDocument(
      Uri.parse('https://docs.google.com/document/d/abc'),
      launch: (_) async => false,
    );
    expect(failed, contains('開けませんでした'));

    final thrown = await GoogleWorkspaceService.openExternalDocument(
      Uri.parse('https://docs.google.com/document/d/abc'),
      launch: (_) async => throw Exception('no browser'),
    );
    expect(thrown, contains('開けませんでした'));
  });

  test('build.shは設定済みのパスを上書きしない', () {
    final script = File('build.sh').readAsStringSync();
    expect(script, contains('JAVA_HOME:-\$HOME/workspace/tools/jdk21'));
    expect(
      script,
      contains('ANDROID_HOME:-\$HOME/workspace/tools/android-sdk'),
    );
    expect(script, contains('GRADLE_USER_HOME:-'));
    expect(script, contains('FLUTTER_ROOT:-'));
    expect(script, contains('GOOGLE_IOS_CLIENT_ID'));
    expect(script, isNot(contains('1234567890-abcdefghijklmnopqrstuvwxyz')));
  });

  testWidgets('戻す画面から読める企画を残したまま案内を消す', (tester) async {
    final raw = jsonEncode([readableIdea()]);
    SharedPreferences.setMockInitialValues({AppConfig.prefsIdeasKey: raw});
    final store = IdeaStore(secrets: FakeSecretStore());
    await store.load();
    await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
    await tester.pumpAndSettle();

    expect(find.text('通知を閉じる'), findsNothing);
    await tester.tap(find.text('退避した内容を戻す'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('戻す'));
    await tester.pumpAndSettle();

    expect(find.text('残す企画'), findsOneWidget);
    expect(store.ideasRecoveryNotice, isNull);
    expect(store.ideas.single.memos.single.what, '残るメモ');
  });

  testWidgets('iPhoneの設定はクライアントIDが無いとき準備中と出す', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final store = IdeaStore(secrets: FakeSecretStore());
      await store.load();
      store.updateOnDeviceStatusCache(
        const OnDeviceCheck(OnDeviceStatus.unavailable),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            store: store,
            googleService: GoogleWorkspaceService(
              config: const GoogleWorkspaceConfig(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.dragUntilVisible(
        find.text('Google Workspace'),
        find.byType(ListView),
        const Offset(0, -120),
      );

      // v0.6.6: 準備中の間は説明文を出さず、状態1行（準備中）だけにする。
      expect(find.text('準備中'), findsOneWidget);
      expect(find.text('Googleでサインイン'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
