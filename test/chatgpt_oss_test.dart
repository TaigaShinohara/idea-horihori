import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/chatgpt_connection.dart';
import 'package:horihori/chatgpt_oauth.dart' hide ChatGptFailure;
import 'package:horihori/chatgpt_responses.dart';
import 'package:horihori/models.dart' show Idea;
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/screens/settings_screen.dart';
import 'package:horihori/store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose/jose.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'store_test.dart' show FakeSecretStore;

// Widget tests override HttpClient globally. Only the fake browser needs a
// real socket, and it connects solely to the listener inside this test.
class _LoopbackHttpOverrides extends HttpOverrides {}

const _account = ChatGptRegistration(
  clientId: 'oaiapp_fixture',
  subject: 'fixture-user',
  email: 'fixture@example.test',
);
const _otherAccount = ChatGptRegistration(
  clientId: 'oaiapp_other',
  subject: 'other-user',
  email: null,
);

ChatGptGrant _grant(
  String token, {
  ChatGptRegistration account = _account,
  bool expired = false,
}) => ChatGptGrant(
  registration: account,
  accessToken: token,
  refreshToken: 'fake-refresh-$token',
  expiresAt: expired ? DateTime.utc(2025) : DateTime.utc(2040),
);

class _TestOAuth extends ChatGptOAuth {
  _TestOAuth(this.next) : super(openBrowser: (_) async => false);

  ChatGptGrant next;
  final started = Completer<void>();
  final refreshing = Completer<ChatGptGrant>();
  ChatGptGrant? revoked;
  int refreshCalls = 0;

  @override
  Future<ChatGptGrant> authorize({
    required String hostId,
    required Future<void> cancelled,
    required Future<void> Function(ChatGptGrant) save,
    ChatGptRegistration? registration,
    bool requestConsent = false,
  }) async {
    await save(next);
    return next;
  }

  @override
  Future<ChatGptGrant> refresh(ChatGptGrant current) {
    refreshCalls++;
    if (current.registration.clientId == _otherAccount.clientId) {
      return Future.value(_grant('other', account: _otherAccount));
    }
    if (!started.isCompleted) started.complete();
    return refreshing.future;
  }

  @override
  Future<void> revoke(ChatGptGrant grant) async => revoked = grant;
}

ChatGptConnection _connection(_TestOAuth oauth, Map<String, String> storage) =>
    ChatGptConnection(
      oauth: oauth,
      readSecret: (key) async => storage[key],
      writeSecret: (key, value) async => storage[key] = value,
    );

http.Response _json(Map<String, Object?> data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('the entry is limited to builds with a privacy policy', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = IdeaStore(secrets: FakeSecretStore());
    addTearDown(store.dispose);
    await store.load();
    store.updateOnDeviceStatusCache(
      const OnDeviceCheck(OnDeviceStatus.unavailable),
    );
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(store: store)));
    await tester.pumpAndSettle();

    if (AppConfig.chatGptPrivacyUrl == null) {
      expect(store.chatGpt, isNull);
      expect(find.text('ChatGPTで続ける'), findsNothing);
      return;
    }
    final login = find.text('ChatGPTで続ける');
    await tester.scrollUntilVisible(
      login,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    expect(login, findsOneWidget);
    expect(find.text('プライバシーポリシー'), findsOneWidget);
    expect(store.chatGpt?.consent, isFalse);
  });

  group('published OAuth', () {
    late JsonWebKey key;

    setUpAll(() {
      key = JsonWebKey.generate('RS256', keyBitLength: 2048);
    });

    for (final scenario in ['verified', 'wrong audience', 'cancelled']) {
      test(scenario, () async {
        final opened = Completer<Uri>();
        final cancelled = Completer<void>();
        final exchange = Completer<void>();
        final release = Completer<void>();
        var writes = 0;
        var exchanges = 0;
        final oauth = ChatGptOAuth(
          openBrowser: (url) async {
            opened.complete(url);
            return true;
          },
        );

        await http.runWithClient(
          () async {
            final result = oauth.authorize(
              hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
              cancelled: cancelled.future,
              save: (_) async => writes++,
            );
            final outcome = switch (scenario) {
              'wrong audience' => expectLater(
                result,
                throwsA(ChatGptFailure.authorization),
              ),
              'cancelled' => expectLater(
                result,
                throwsA(ChatGptFailure.cancelled),
              ),
              _ => expectLater(
                result,
                completion(
                  isA<ChatGptGrant>().having(
                    (grant) => grant.registration.subject,
                    'subject',
                    'fixture-user',
                  ),
                ),
              ),
            };
            final browser = HttpOverrides.runWithHttpOverrides(
              HttpClient.new,
              _LoopbackHttpOverrides(),
            );
            addTearDown(() => browser.close(force: true));
            final url = await opened.future;
            expect(url.host, 'auth.openai.com');
            expect(url.path, '/api/accounts/authorize');
            expect(url.queryParameters['client_id'], 'dynamic_agent_client');
            expect(
              url.queryParameters['scope'],
              contains('chatgpt.tokens.use.direct'),
            );
            final redirect = Uri.parse(url.queryParameters['redirect_uri']!);
            expect(redirect.host, '127.0.0.1');
            final rejected = await (await browser.getUrl(
              redirect.replace(queryParameters: {'state': 'unexpected'}),
            )).close();
            expect(rejected.statusCode, HttpStatus.badRequest);
            await rejected.drain<void>();
            expect(exchanges, 0);

            final valid = (await browser.getUrl(
              redirect.replace(
                queryParameters: {
                  'state': url.queryParameters['state']!,
                  'code': 'fake-code',
                  'client_id': _account.clientId,
                },
              ),
            )).close();
            await exchange.future;
            expect(writes, 0);
            if (scenario == 'cancelled') cancelled.complete();
            release.complete();
            final response = await valid;
            expect(response.statusCode, scenario == 'verified' ? 200 : 400);
            await response.drain<void>();
            await outcome;
            expect(writes, scenario == 'verified' ? 1 : 0);
          },
          () => MockClient((request) async {
            final url = await opened.future;
            expect(request.url.host, 'auth.openai.com');
            expect(request.followRedirects, isFalse);
            if (request.url.path == '/api/accounts/oauth/token') {
              exchanges++;
              expect(request.bodyFields['client_id'], _account.clientId);
              expect(
                request.bodyFields['redirect_uri'],
                url.queryParameters['redirect_uri'],
              );
              final verifier = request.bodyFields['code_verifier']!;
              expect(
                base64Url
                    .encode(sha256.convert(ascii.encode(verifier)).bytes)
                    .replaceAll('=', ''),
                url.queryParameters['code_challenge'],
              );
              exchange.complete();
              await release.future;
              final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
              final jwt =
                  (JsonWebSignatureBuilder()
                        ..jsonContent = {
                          'iss': 'https://auth.openai.com',
                          'aud': scenario == 'wrong audience'
                              ? 'other-app'
                              : _account.clientId,
                          'sub': _account.subject,
                          'nonce': url.queryParameters['nonce'],
                          'iat': now,
                          'exp': now + 600,
                        }
                        ..setProtectedHeader('kid', 'fixture-key')
                        ..addRecipient(key, algorithm: 'RS256'))
                      .build()
                      .toCompactSerialization();
              return _json({
                'id_token': jwt,
                'access_token': 'fake-access',
                'refresh_token': 'fake-refresh',
                'expires_in': 900,
                'scope': 'openid offline_access chatgpt.tokens.use.direct',
              });
            }
            expect(request.url.path, '/.well-known/jwks.json');
            final rsa = key.toJson();
            return _json({
              'keys': [
                {
                  'kty': 'RSA',
                  'kid': 'fixture-key',
                  'n': rsa['n'],
                  'e': rsa['e'],
                },
              ],
            });
          }),
        );
      });
    }
  });

  test(
    'simultaneous requests refresh once and sign-out revokes the rotated token',
    () async {
      final storage = <String, String>{};
      final oauth = _TestOAuth(_grant('old', expired: true));
      final connection = _connection(oauth, storage);
      addTearDown(connection.dispose);
      await connection.signIn();
      connection.setConsent(true);
      final revision = connection.revision;
      final a = expectLater(
        connection.accessToken(revision),
        throwsA(ChatGptFailure.cancelled),
      );
      final b = expectLater(
        connection.accessToken(revision),
        throwsA(ChatGptFailure.cancelled),
      );
      await oauth.started.future;
      final signingOut = connection.signOut();
      oauth.refreshing.complete(_grant('rotated'));
      await Future.wait([a, b, signingOut]);
      expect(oauth.refreshCalls, 1);
      expect(oauth.revoked?.refreshToken, 'fake-refresh-rotated');
      expect(connection.canUsePlan, isFalse);
      final restarted = _connection(oauth, storage);
      addTearDown(restarted.dispose);
      await restarted.restore();
      expect(restarted.canUsePlan, isFalse);
      expect(restarted.consent, isFalse);
    },
  );

  test(
    'another account never inherits an in-flight refresh or consent',
    () async {
      final oauth = _TestOAuth(_grant('old', expired: true));
      final connection = _connection(oauth, {});
      addTearDown(connection.dispose);
      await connection.signIn();
      connection.setConsent(true);
      final waiting = expectLater(
        connection.accessToken(connection.revision),
        throwsA(ChatGptFailure.cancelled),
      );
      await oauth.started.future;
      oauth.next = _grant(
        'other-before-refresh',
        account: _otherAccount,
        expired: true,
      );
      await connection.signIn();
      expect(connection.consent, isFalse);
      connection.setConsent(true);
      expect(await connection.accessToken(connection.revision), 'other');
      oauth.refreshing.complete(_grant('rotated'));
      await waiting;
      expect(await connection.accessToken(connection.revision), 'other');
    },
  );

  test(
    'a ChatGPT quota error uses templates and never switches cloud billing',
    () async {
      final oauth = _TestOAuth(_grant('valid'));
      final connection = _connection(oauth, {});
      addTearDown(connection.dispose);
      await connection.signIn();
      connection.setConsent(true);
      final backend = ResilientBackend(
        null,
        chatGptFactory: () => ChatGptBackend(
          ChatGptResponses(connection, isForeground: () => true),
        ),
        remoteFactory: () => throw StateError('Gemini must not be selected'),
      );
      addTearDown(backend.dispose);
      await http.runWithClient(() async {
        final question = await backend.nextQuestion(
          idea: Idea(id: '1', title: '散歩メモ', createdAt: DateTime(2026)),
          history: const [],
        );
        expect(question.source, AnswerSource.local);
        expect(backend.lastChatGptError, ChatGptFailure.quota);
      }, () => MockClient((_) async => http.Response('', 429)));
    },
  );

  for (final complete in [true, false]) {
    test('Responses only returns terminally completed output: $complete', () async {
      final oauth = _TestOAuth(_grant('valid'));
      final connection = _connection(oauth, {});
      addTearDown(connection.dispose);
      await connection.signIn();
      connection.setConsent(true);
      final responses = ChatGptResponses(connection, isForeground: () => true);
      await http.runWithClient(
        () async {
          final result = responses.generate('synthetic prompt');
          if (complete) {
            expect(await result, 'example');
          } else {
            await expectLater(result, throwsA(ChatGptFailure.response));
          }
        },
        () => MockClient((request) async {
          expect(request.url.host, 'api.openai.com');
          expect(request.headers['authorization'], 'Bearer valid');
          if (request.url.path == '/v1/models') {
            return _json({
              'models': [
                {'visibility': 'hide', 'slug': 'hidden-model'},
                {'visibility': 'list', 'slug': 'listed-model'},
              ],
            });
          }
          expect(request.url.path, '/v1/responses');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'listed-model');
          expect(body['store'], false);
          expect(body['stream'], true);
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"example"}\n\n'
            '${complete ? 'data: {"type":"response.completed"}\n\n' : ''}',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
    });
  }
}
