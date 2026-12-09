import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/chatgpt_connection.dart';
import 'package:horihori/chatgpt_oauth.dart';
import 'package:horihori/google_workspace.dart';
import 'package:horihori/google_workspace_config.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/prompts.dart';
import 'package:horihori/screens/settings_screen.dart';
import 'package:horihori/store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'store_test.dart' show FakeSecretStore;

const _badBodies = ['{}', '{"memo":{"what":"x"}}', '{"error":"cannot comply"}'];
const _step = 'まず友達3人に使ってもらって反応を確認する。';
const _history = [
  QaEntry(questionId: 'q1', question: '次にどうする？', answer: _step),
];

Idea _idea() => Idea(
  id: 'i1',
  title: '散歩メモ',
  createdAt: DateTime(2026),
  memos: [
    PlanMemo(
      what: 'w',
      who: '',
      why: '',
      how: '',
      nextStep: '',
      createdAt: DateTime(2026),
      version: 1,
    ),
  ],
);

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _JunkOnDevice implements OnDeviceTextClient {
  _JunkOnDevice(this.output);
  final String output;
  int calls = 0;

  @override
  Future<OnDeviceCheck> checkStatus() async =>
      const OnDeviceCheck(OnDeviceStatus.available);

  @override
  Future<String> generate(String prompt) async {
    calls++;
    return output;
  }

  @override
  Future<void> downloadModel() async {}
}

class _Gateway implements GoogleAccountGateway {
  final tokens = ['stale', 'fresh'];
  final cleared = <String>[];

  @override
  Future<GoogleAccountInfo?> restoreAccount() async => null;
  @override
  Future<GoogleAccountInfo> signIn() async =>
      const GoogleAccountInfo(id: 'i', email: 'e@example.test');
  @override
  Future<void> signOut() async {}
  @override
  Future<String?> accessToken({required bool interactive}) async =>
      tokens.first;
  @override
  Future<void> clearAccessToken(String token) async {
    cleared.add(token);
    tokens.remove(token);
  }
}

class _OAuth extends ChatGptOAuth {
  _OAuth() : super(openBrowser: (_) async => false);
  final used = <String>[];
  bool offline = false;

  @override
  Future<ChatGptGrant> refresh(ChatGptGrant current) async {
    used.add(current.refreshToken!);
    return ChatGptGrant(
      registration: current.registration,
      accessToken: 'a2',
      refreshToken: 'r2',
      expiresAt: DateTime.utc(2040),
    );
  }

  @override
  Future<void> revoke(ChatGptGrant grant) async {
    if (offline) throw ChatGptFailure.network;
  }
}

String _stored(DateTime expiresAt) => jsonEncode({
  'active': 'c',
  'grants': [
    ChatGptGrant(
      registration: const ChatGptRegistration(
        clientId: 'c',
        subject: 's',
        email: null,
      ),
      accessToken: 'a1',
      refreshToken: 'r1',
      expiresAt: expiresAt,
    ).toJson(),
  ],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('1. 形の違う下書き応答は失敗にする', () {
    for (final body in _badBodies) {
      test('Gemini $body', () async {
        final backend = ResilientBackend(
          GeminiBackend(
            apiKey: 'k',
            client: MockClient(
              (_) async => _json({
                'candidates': [
                  {
                    'finishReason': 'STOP',
                    'content': {
                      'parts': [
                        {'text': body},
                      ],
                    },
                  },
                ],
              }),
            ),
          ),
        );
        final memo = await backend.summarize(
          idea: _idea(),
          history: _history,
          version: 1,
          reviewDraft: true,
        );
        expect(memo.source, AnswerSource.local);
        expect(backend.lastRemoteFailed, isTrue);
      });

      test('端末AI $body', () async {
        final backend = ResilientBackend(
          null,
          onDevice: OnDeviceBackend(client: _JunkOnDevice(body)),
        );
        final memo = await backend.summarize(
          idea: _idea(),
          history: _history,
          version: 1,
          reviewDraft: true,
        );
        expect(memo.source, AnswerSource.local);
        expect(backend.lastOnDeviceFailed, isTrue);
      });
    }

    test('全欄を空文字で返した正しい形は受け付ける', () {
      final memo = Prompts.parseMemo(
        '{"what":"","who":"","why":"","how":"","openQuestions":"","nextStep":""}',
        version: 1,
        reviewDraft: true,
      );
      expect(memo, isNotNull);
    });
  });

  group('2. AIの下書きをそのまま採用する（v0.6.8）', () {
    test('AIの文は欄に残り、未確認のことへは回さない', () {
      final memo = Prompts.parseMemo(
        jsonEncode({'what': '散歩アプリ', 'nextStep': '友人に試してもらう'}),
        version: 1,
        reviewDraft: true,
        history: _history,
      )!;
      expect(memo.what, '散歩アプリ');
      expect(memo.nextStep, '友人に試してもらう');
      expect(memo.openQuestions, isNot(contains('散歩アプリ')));
    });

    test('AIのnextStepが空なら、本人が答えた次の一歩で埋める', () {
      final memo = Prompts.parseMemo(
        jsonEncode({'what': '散歩アプリ', 'nextStep': ''}),
        version: 1,
        reviewDraft: true,
        history: _history,
      )!;
      expect(memo.nextStep, _step);
    });

    test('AIが別の欄に書いた文はその欄に残る', () {
      final memo = Prompts.parseMemo(
        jsonEncode({'how': _step, 'nextStep': ''}),
        version: 1,
        reviewDraft: true,
        history: _history,
      )!;
      expect(memo.how, _step);
      expect(memo.nextStep, _step);
    });
  });

  group('4. Driveの401', () {
    GoogleWorkspaceService service(_Gateway gateway, http.Client client) =>
        GoogleWorkspaceService(
          config: const GoogleWorkspaceConfig(webClientId: 'w'),
          gateway: gateway,
          httpClient: client,
        );

    test('古いトークンを破棄し、取り直して一度だけ再送する', () async {
      final gateway = _Gateway();
      final auth = <String?>[];
      final doc = await service(
        gateway,
        MockClient((r) async {
          auth.add(r.headers['Authorization']);
          return auth.length == 1
              ? http.Response('', 401)
              : _json({'id': 'd', 'name': 'n'});
        }),
      ).sendPlanToDrive(_idea());
      expect(doc.id, 'd');
      expect(gateway.cleared, ['stale']);
      expect(auth, ['Bearer stale', 'Bearer fresh']);
    });

    test('取り直しても401なら破棄して失敗にする', () async {
      final gateway = _Gateway();
      var posts = 0;
      await expectLater(
        service(
          gateway,
          MockClient((_) async {
            posts++;
            return http.Response('', 401);
          }),
        ).sendPlanToDrive(_idea()),
        throwsA(isA<GoogleWorkspaceException>()),
      );
      expect(posts, 2);
      expect(gateway.cleared, ['stale', 'fresh']);
    });
  });

  group('7. タイムアウト後の再試行', () {
    test('作成済みなら同じ文書を返し、重複して作らない', () async {
      final created = <Map<String, dynamic>>[];
      var slow = true;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          final q = request.url.queryParameters['q']!;
          return _json({
            'files': [
              for (final file in created)
                if (q.contains(file['sendId'] as String))
                  {'id': file['id'], 'name': 'n'},
            ],
          });
        }
        final sendId = RegExp(r'"horihoriSendId":"([^"]+)"')
            .firstMatch(utf8.decode(request.bodyBytes))
            ?.group(1);
        created.add({'id': 'd${created.length + 1}', 'sendId': sendId ?? '-'});
        // サーバーは作成を終えるが、応答が時間内に届かない。
        if (slow) await Future<void>.delayed(const Duration(milliseconds: 100));
        return _json({'id': created.last['id'], 'name': 'n'});
      });
      GoogleWorkspaceService open() => GoogleWorkspaceService(
        config: const GoogleWorkspaceConfig(webClientId: 'w'),
        gateway: _Gateway(),
        uploader: GoogleDriveUploader(
          httpClient: client,
          timeout: const Duration(milliseconds: 20),
        ),
      );
      final idea = _idea();
      await expectLater(
        open().sendPlanToDrive(idea),
        throwsA(isA<GoogleWorkspaceException>()),
      );
      slow = false;
      // 画面を開き直して別のサービスになっても重複させない。
      final doc = await open().sendPlanToDrive(idea);
      expect(doc.id, 'd1');
      expect(created, hasLength(1));
      // 成功を確認した後にもう一度送るのは、本人の意図した新規作成。
      await open().sendPlanToDrive(idea);
      expect(created, hasLength(2));
    });
  });

  group('5・6. ChatGPTの保存失敗', () {
    test('サインアウトの保存と失効が失敗しても、再起動後に戻らない', () async {
      final saved = _stored(DateTime.utc(2040));
      final oauth = _OAuth()..offline = true;
      Future<void> locked(String key, String value) async =>
          throw Exception('locked');
      ChatGptConnection open() => ChatGptConnection(
        readSecret: (_) async => saved,
        writeSecret: locked,
        oauth: oauth,
      );
      final first = open();
      addTearDown(first.dispose);
      await first.restore();
      expect(first.canUsePlan, isTrue);
      await first.signOut();
      expect(first.canUsePlan, isFalse);
      final restarted = open();
      addTearDown(restarted.dispose);
      await restarted.restore();
      expect(restarted.canUsePlan, isFalse);
    });

    test('更新後の保存に失敗しても、新しいトークンを保持して後で保存する', () async {
      var saved = _stored(DateTime.utc(2025));
      var locked = true;
      final oauth = _OAuth();
      final connection = ChatGptConnection(
        readSecret: (_) async => saved,
        writeSecret: (_, value) async {
          if (locked) throw Exception('locked');
          saved = value;
        },
        oauth: oauth,
      );
      addTearDown(connection.dispose);
      await connection.restore();
      connection.setConsent(true);
      await expectLater(
        connection.accessToken(connection.revision),
        throwsA(ChatGptFailure.storage),
      );
      locked = false;
      expect(await connection.accessToken(connection.revision), 'a2');
      expect(oauth.used, ['r1']);
      expect(saved, contains('r2'));
    });
  });

  testWidgets('3・8. 設定画面に外部へ送る内容を省かず書く', (tester) async {
    final store = IdeaStore(secrets: FakeSecretStore());
    addTearDown(store.dispose);
    await store.load();
    store.updateOnDeviceStatusCache(
      const OnDeviceCheck(OnDeviceStatus.unavailable),
    );
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    await tester.pumpAndSettle();
    String textStartingWith(String head) => tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .singleWhere((t) => t.startsWith(head), orElse: () => '');
    // v0.6.6: 開示の詳細は常時表示から「送信内容の詳細」を開いたときの表示へ
    // 移した（R-04 の下限2要素は常時表示のまま）。中身を省いていないことは
    // 開いた状態で従来どおり担保する。
    await tester.tap(find.text('クラウドAI（Gemini API）'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('送信内容の詳細'));
    await tester.tap(find.text('送信内容の詳細'));
    await tester.pumpAndSettle();
    final gemini =
        textStartingWith('送信内容：') + textStartingWith('Gemini APIの送信内容の詳細：');
    for (final item in [
      'タイトル',
      '元メモ',
      '質問と回答',
      '過去の回',
      '企画メモ',
      'コンセプト',
      'ピラー',
    ]) {
      expect(gemini, contains(item), reason: 'Gemini: $item');
    }
    // v0.6.6: Workspace が未設定の間はカードを状態1行だけにし、開示は
    // 使える状態（設定済みビルド）で初めて出す。Drive の開示は設定済みの
    // 画面で従来どおり担保する。
    // 同じ型の画面を差し替えると State が再利用されてしまうため、
    // 一度空にしてから設定済みのサービスで開き直す。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          store: store,
          googleService: GoogleWorkspaceService(
            config: const GoogleWorkspaceConfig(webClientId: 'web-client-id'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final drive = textStartingWith('ドライブへ送る内容：');
    for (final item in ['タイトル', '企画メモ', '元メモ', '質問と回答', 'コンセプト', 'ピラー']) {
      expect(drive, contains(item), reason: 'Drive: $item');
    }
  });
}
