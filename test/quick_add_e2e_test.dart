import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/dig_mode.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/screens/detail_screen.dart';
import 'package:horihori/screens/home_screen.dart';
import 'package:horihori/store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Test storage failure at the plugin boundary without altering the schema.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'ondevice_test.dart' show FakeOnDeviceClient;
import 'store_test.dart' show FakeSecretStore;

class _OfflineStore extends IdeaStore {
  _OfflineStore() : super(secrets: FakeSecretStore());

  @override
  ResilientBackend backend() => ResilientBackend(null);
}

class _FailingPreferences extends InMemorySharedPreferencesStore {
  _FailingPreferences() : super.empty();

  bool rejectWrite = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.${AppConfig.prefsIdeasKey}' && rejectWrite) {
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

Idea _sampleIdea() => Idea(
      id: 'idea-3tier',
      title: '買い物メモアプリ',
      note: 'スーパーの売り場ごとに並べ替えたい',
      createdAt: DateTime(2026, 12, 1),
    );

const _onDeviceQuestionJson =
    '{"id":"od_q1","text":"端末AIからの質問です","choices":["選択肢1","選択肢2","選択肢3"]}';
const _remoteQuestionJson =
    '{"id":"gm_q1","text":"Geminiからの質問です","choices":["案A","案B","案C"]}';
const _onDeviceMemoJson =
    '{"what":"端末AIまとめ","who":"買い物客","why":"買い忘れ防止",'
    '"how":"売り場順リスト","nextStep":"紙で試す","ease":3,"spark":2}';
const _remoteMemoJson =
    '{"what":"Geminiまとめ","who":"共働き世帯","why":"時短したい",'
    '"how":"音声入力で追加","nextStep":"画面スケッチ","ease":2,"spark":3}';

http.Response _geminiOkResponse(String payloadText) => http.Response(
      jsonEncode({
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'parts': [
                {'text': payloadText},
              ],
            },
          },
        ],
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> tapText(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  group('1行クイック追加とコアE2Eフロー', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('空のタイトル送信はガードされ、保存されずシートが開いたままになる', (tester) async {
      final store = _OfflineStore();
      await store.load();

      await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
      await tester.pumpAndSettle();

      expect(find.text('思いついたら、1行で残しておきましょう'), findsOneWidget);

      // FAB を押してクイック追加シートを開く
      await tapText(tester, 'アイデアを追加');
      expect(find.text('ストックする'), findsOneWidget);

      // 空文字のままではボタンが無効
      final submitButton = find.widgetWithText(FilledButton, 'ストックする');
      expect(tester.widget<FilledButton>(submitButton).onPressed, isNull);

      // キーボードの done アクションで空送信しても保存されずシートは閉じない
      final titleField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == 'どんなアプリですか？ 1行で',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('ストックする'), findsOneWidget);
      expect(store.visibleIdeas, isEmpty);

      // 空白のみ入力してもボタンは無効のまま＆done 送信でも保存されない
      await tester.enterText(titleField, '   　 ');
      await tester.pump();
      expect(tester.widget<FilledButton>(submitButton).onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('ストックする'), findsOneWidget);
      expect(store.visibleIdeas, isEmpty);
    });

    testWidgets(
      '1行追加→ホーム表示→詳細→深掘り回答→まとめ→下書き保存→詳細画面に企画メモ表示まで完走する',
      (tester) async {
        final store = _OfflineStore();
        await store.load();

        await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
        await tester.pumpAndSettle();

        expect(find.text('思いついたら、1行で残しておきましょう'), findsOneWidget);

        // 1. クイック追加シートでタイトルと任意メモを入力してストック
        await tapText(tester, 'アイデアを追加');
        final titleField = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.hintText == 'どんなアプリですか？ 1行で',
        );
        final noteField = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.hintText == 'メモ（任意）',
        );
        await tester.enterText(titleField, '冷蔵庫の食材管理アプリ');
        await tester.enterText(noteField, '賞味期限が近いものから献立を出したい');
        await tester.pump();
        await tapText(tester, 'ストックする');

        // シートが閉じ、ホームにアイデアが表示される
        expect(find.text('ストックする'), findsNothing);
        expect(find.text('冷蔵庫の食材管理アプリ'), findsOneWidget);
        expect(store.visibleIdeas, hasLength(1));

        // 2. アイデアをタップして詳細画面を開き、深掘りを開始する
        await tapText(tester, '冷蔵庫の食材管理アプリ');
        expect(find.byType(DetailScreen), findsOneWidget);
        expect(find.text('まだ企画メモはありません'), findsOneWidget);
        expect(find.text('賞味期限が近いものから献立を出したい'), findsOneWidget);

        await tapText(tester, '深掘りする');

        // 3. 深掘り画面で1問回答する
        await tester.enterText(find.byType(TextField), '平日の夜に冷蔵庫を開けたとき');
        await tapText(tester, '答える');
        expect(find.text('1 / 5問'), findsOneWidget);

        // 4. いったんまとめて確認画面へ進み、企画メモを保存する
        await tapText(tester, 'いったんまとめる');
        expect(find.text('企画メモを確認'), findsOneWidget);

        final nextStepField = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '次に試すこと',
        );
        await tester.ensureVisible(nextStepField);
        await tester.enterText(nextStepField, '手入力で3品登録して試す');
        await tester.pump();

        await tapText(tester, '企画メモを保存');

        // 5. DetailScreen に戻り、保存した企画メモが表示される
        expect(find.byType(DetailScreen), findsOneWidget);
        expect(find.text('企画メモ'), findsOneWidget);
        expect(find.text('メモ v1'), findsOneWidget);
        expect(find.text('手入力で3品登録して試す'), findsOneWidget);

        final savedIdea = store.visibleIdeas.single;
        expect(savedIdea.title, '冷蔵庫の食材管理アプリ');
        expect(savedIdea.note, '賞味期限が近いものから献立を出したい');
        expect(savedIdea.memos, hasLength(1));
        expect(savedIdea.memos.single.version, 1);
        expect(savedIdea.memos.single.nextStep, '手入力で3品登録して試す');
        expect(savedIdea.sessions.single.finished, isTrue);
      },
    );

    testWidgets('クイック追加の保存失敗時に入力内容が保持され、再試行で保存できる', (tester) async {
      final preferences = _FailingPreferences();
      SharedPreferencesStorePlatform.instance = preferences;
      final store = _OfflineStore();
      await store.load();

      await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
      await tester.pumpAndSettle();

      await tapText(tester, 'アイデアを追加');
      final titleField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == 'どんなアプリですか？ 1行で',
      );
      final noteField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'メモ（任意）',
      );
      await tester.enterText(titleField, '消えてほしくないアイデア');
      await tester.enterText(noteField, '細かい補足メモも残ってほしい');
      await tester.pump();

      // 永続化を失敗させる
      preferences.rejectWrite = true;
      await tapText(tester, 'ストックする');

      // エラーが表示され、シートは閉じずに入力内容が保持されている
      expect(find.text('保存できませんでした。入力内容を残しています。'), findsOneWidget);
      expect(
        tester.widget<TextField>(titleField).controller!.text,
        '消えてほしくないアイデア',
      );
      expect(
        tester.widget<TextField>(noteField).controller!.text,
        '細かい補足メモも残ってほしい',
      );
      expect(store.visibleIdeas, isEmpty);

      // 復旧後にそのまま再試行して保存できる
      preferences.rejectWrite = false;
      await tapText(tester, 'ストックする');
      expect(find.text('ストックする'), findsNothing);
      expect(find.text('消えてほしくないアイデア'), findsOneWidget);
      expect(store.visibleIdeas.single.note, '細かい補足メモも残ってほしい');
    });
  });

  group('3段階AIフォールバック遷移（onDevice -> remote Gemini -> local）', () {
    test('オンデバイス成功時はオンデバイスを採用し、リモートGeminiを呼ばない', () async {
      var remoteCalls = 0;
      final remote = GeminiBackend(
        apiKey: 'test-key',
        client: MockClient((request) async {
          remoteCalls++;
          return _geminiOkResponse(_remoteQuestionJson);
        }),
      );
      final onDeviceClient = FakeOnDeviceClient(
        status: OnDeviceStatus.available,
        responses: [_onDeviceQuestionJson, _onDeviceMemoJson],
      );
      final phases = <AiPhase>[];
      final backend = ResilientBackend(
        remote,
        onDevice: OnDeviceBackend(
          client: onDeviceClient,
          generationRetryDelay: Duration.zero,
        ),
      )..onPhase = phases.add;

      final question = await backend.nextQuestion(
        idea: _sampleIdea(),
        history: const [],
      );
      expect(question.id, 'od_q1');
      expect(question.text, '端末AIからの質問です');
      expect(question.source, AnswerSource.onDevice);
      expect(backend.lastSource, AnswerSource.onDevice);
      expect(backend.lastOnDeviceFailed, isFalse);
      expect(backend.lastRemoteFailed, isFalse);
      expect(backend.currentModeKind, DigModeKind.onDevice);
      expect(phases, [AiPhase.onDevice]);
      expect(remoteCalls, 0);

      phases.clear();
      final memo = await backend.summarize(
        idea: _sampleIdea(),
        history: const [],
        version: 1,
      );
      expect(memo.what, '端末AIまとめ');
      expect(memo.source, AnswerSource.onDevice);
      expect(backend.lastSource, AnswerSource.onDevice);
      expect(phases, [AiPhase.onDevice]);
      expect(remoteCalls, 0);
    });

    test('オンデバイス失敗時はリモートGeminiへフォールバックして成功する', () async {
      var remoteCalls = 0;
      final remoteResponses = [_remoteQuestionJson, _remoteMemoJson];
      final remote = GeminiBackend(
        apiKey: 'test-key',
        client: MockClient((request) async {
          remoteCalls++;
          return _geminiOkResponse(remoteResponses.removeAt(0));
        }),
      );
      final onDeviceClient = FakeOnDeviceClient(
        status: OnDeviceStatus.unavailable,
        message: 'AICore unavailable',
      );
      final phases = <AiPhase>[];
      final backend = ResilientBackend(
        remote,
        onDevice: OnDeviceBackend(
          client: onDeviceClient,
          generationRetryDelay: Duration.zero,
        ),
      )..onPhase = phases.add;

      final question = await backend.nextQuestion(
        idea: _sampleIdea(),
        history: const [],
      );
      expect(question.id, 'gm_q1');
      expect(question.text, 'Geminiからの質問です');
      expect(question.source, AnswerSource.remote);
      expect(backend.lastSource, AnswerSource.remote);
      expect(backend.lastOnDeviceFailed, isTrue);
      expect(backend.lastOnDeviceError, isNotNull);
      expect(backend.lastRemoteFailed, isFalse);
      expect(backend.lastRemoteError, isNull);
      expect(backend.currentModeKind, DigModeKind.ai);
      expect(phases, [AiPhase.onDevice, AiPhase.cloud]);
      expect(remoteCalls, 1);

      phases.clear();
      final memo = await backend.summarize(
        idea: _sampleIdea(),
        history: const [],
        version: 1,
      );
      expect(memo.what, 'Geminiまとめ');
      expect(memo.source, AnswerSource.remote);
      expect(backend.lastSource, AnswerSource.remote);
      expect(backend.lastOnDeviceFailed, isTrue);
      expect(backend.lastRemoteFailed, isFalse);
      expect(phases, [AiPhase.onDevice, AiPhase.cloud]);
      expect(remoteCalls, 2);
    });

    test('オンデバイスとリモートGeminiの両方が失敗した場合はローカル定型へ安全にフォールバックする', () async {
      var remoteCalls = 0;
      final remote = GeminiBackend(
        apiKey: 'test-key',
        client: MockClient((request) async {
          remoteCalls++;
          return http.Response('Service Unavailable', 503);
        }),
      );
      final onDeviceClient = FakeOnDeviceClient(
        status: OnDeviceStatus.unavailable,
        message: 'AICore unavailable',
      );
      final phases = <AiPhase>[];
      final backend = ResilientBackend(
        remote,
        onDevice: OnDeviceBackend(
          client: onDeviceClient,
          generationRetryDelay: Duration.zero,
        ),
      )..onPhase = phases.add;

      final question = await backend.nextQuestion(
        idea: _sampleIdea(),
        history: const [],
      );
      expect(question.id, 'who');
      expect(question.text, isNotEmpty);
      expect(question.source, AnswerSource.local);
      expect(backend.lastSource, AnswerSource.local);
      expect(backend.lastOnDeviceFailed, isTrue);
      expect(backend.lastRemoteFailed, isTrue);
      expect(backend.lastRemoteError, GeminiFailure.unavailable);
      expect(backend.currentModeKind, DigModeKind.templateFailed);
      expect(phases, [AiPhase.onDevice, AiPhase.cloud]);
      expect(remoteCalls, 1);

      phases.clear();
      final memo = await backend.summarize(
        idea: _sampleIdea(),
        history: const [
          QaEntry(questionId: 'who', question: '誰に？', answer: '料理をする自分'),
        ],
        version: 1,
      );
      expect(memo.version, 1);
      expect(memo.what, isNotEmpty);
      expect(memo.source, AnswerSource.local);
      expect(backend.lastSource, AnswerSource.local);
      expect(backend.lastOnDeviceFailed, isTrue);
      expect(backend.lastRemoteFailed, isTrue);
      expect(backend.lastRemoteError, GeminiFailure.unavailable);
      expect(backend.currentModeKind, DigModeKind.templateFailed);
      expect(phases, [AiPhase.onDevice, AiPhase.cloud]);
      expect(remoteCalls, 2);
    });
  });
}
