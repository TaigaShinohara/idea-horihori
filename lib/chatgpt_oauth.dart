import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:jose/jose.dart';

import 'app_config.dart';

enum ChatGptFailure implements Exception {
  cancelled('ChatGPTとの接続を中止しました。'),
  browser('認証用ブラウザを開けませんでした。'),
  authorization('ChatGPTとの接続を確認できませんでした。'),
  reauthorize('ChatGPTとの接続が切れました。設定から再接続してください。'),
  noPlan('このChatGPTアカウントでプラン利用を確認できません。'),
  quota('ChatGPTプランの利用上限に達しました。'),
  network('ChatGPTに接続できませんでした。時間を置いてお試しください。'),
  response('ChatGPTから使える応答が返りませんでした。'),
  storage('この端末のChatGPT接続情報を保存または消去できませんでした。');

  const ChatGptFailure(this.message);
  final String message;
}

class ChatGptRegistration {
  const ChatGptRegistration({
    required this.clientId,
    required this.subject,
    required this.email,
  });

  final String clientId;
  final String subject;
  final String? email;

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'subject': subject,
    'email': email,
  };

  factory ChatGptRegistration.fromJson(Map<String, dynamic> json) =>
      ChatGptRegistration(
        clientId: json['clientId'] as String,
        subject: json['subject'] as String,
        email: json['email'] as String?,
      );
}

class ChatGptGrant {
  const ChatGptGrant({
    required this.registration,
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final ChatGptRegistration registration;
  final String? accessToken;
  final String? refreshToken;
  final DateTime expiresAt;

  bool get hasPlan => accessToken != null && refreshToken != null;

  Map<String, Object?> toJson() => {
    'registration': registration.toJson(),
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.toIso8601String(),
  };

  factory ChatGptGrant.fromJson(Map<String, dynamic> json) => ChatGptGrant(
    registration: ChatGptRegistration.fromJson(
      json['registration'] as Map<String, dynamic>,
    ),
    accessToken: json['accessToken'] as String?,
    refreshToken: json['refreshToken'] as String?,
    expiresAt: DateTime.parse(json['expiresAt'] as String),
  );
}

/// OpenAI's published OSS OAuth client. A sign-in attempt has one listener and
/// one authorization code. Nobody outside this process can ask it to persist.
class ChatGptOAuth {
  ChatGptOAuth({
    required this.openBrowser,
    this.signInTimeout = const Duration(minutes: 5),
  });

  static const _origin = 'https://auth.openai.com';
  static const _resource = 'https://api.openai.com/v1';
  static const _planScope = 'chatgpt.tokens.use.direct';
  static const _scopes =
      'openid profile email offline_access resource.invoke $_planScope';
  static const _callbackPath = '/auth/callback';
  static const _timeout = Duration(seconds: 15);
  static final _identifier = RegExp(r'^[A-Za-z0-9_-]{1,200}$');
  final Future<bool> Function(Uri) openBrowser;
  final Duration signInTimeout;

  static String randomId([int length = 32]) {
    final random = Random.secure();
    return base64Url
        .encode(List<int>.generate(length, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  Future<ChatGptGrant> authorize({
    required String hostId,
    required Future<void> cancelled,
    required Future<void> Function(ChatGptGrant) save,
    ChatGptRegistration? registration,
    bool requestConsent = false,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: _callbackPath,
    );
    final state = randomId();
    final nonce = randomId();
    final verifier = randomId();
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final url = Uri.parse('$_origin/api/accounts/authorize').replace(
      queryParameters: {
        'client_id': registration?.clientId ?? 'dynamic_agent_client',
        if (registration == null) 'agent_name_hint': AppConfig.appName,
        'ext_agent_host_id': hostId,
        'response_type': 'code',
        'redirect_uri': redirect.toString(),
        'scope': _scopes,
        'resource': _resource,
        'state': state,
        'nonce': nonce,
        'code_challenge_method': 'S256',
        'code_challenge': challenge,
        if (requestConsent) 'prompt': 'consent',
      },
    );
    final callback = Completer<HttpRequest>();
    final finished = Completer<void>();
    unawaited(
      cancelled.then((_) {
        if (!finished.isCompleted) finished.complete();
      }),
    );

    server.listen((request) {
      final params = request.uri.queryParametersAll;
      final hosts = request.headers[HttpHeaders.hostHeader];
      if (request.method != 'GET' ||
          request.uri.path != _callbackPath ||
          hosts?.length != 1 ||
          hosts!.single != redirect.authority ||
          params['state']?.length != 1 ||
          params['state']!.single != state ||
          callback.isCompleted ||
          finished.isCompleted) {
        unawaited(_reply(request, HttpStatus.badRequest, '認証リクエストを確認できません。'));
        return;
      }
      callback.complete(request);
    });
    Future<T> untilCancelled<T>(Future<T> future) => Future.any([
      future,
      finished.future.then<T>((_) => throw ChatGptFailure.cancelled),
    ]);
    final timer = Timer(signInTimeout, () {
      if (!finished.isCompleted) finished.complete();
    });
    HttpRequest? request;
    try {
      if (!await untilCancelled(openBrowser(url))) throw ChatGptFailure.browser;
      final accepted = await untilCancelled<HttpRequest>(callback.future);
      request = accepted;
      timer.cancel();
      final params = accepted.uri.queryParametersAll;
      if (params.containsKey('error')) throw ChatGptFailure.cancelled;
      final code = params['code'];
      final returnedId = params['client_id'];
      final issuedId = _issuedClientId(returnedId, registration?.clientId);
      if (code == null || code.length != 1 || code.single.isEmpty) {
        throw ChatGptFailure.authorization;
      }
      final body = await _json(
        '/api/accounts/oauth/token',
        abort: finished.future,
        fields: {
          'grant_type': 'authorization_code',
          'client_id': issuedId,
          'code': code.single,
          'code_verifier': verifier,
          'redirect_uri': redirect.toString(),
          'resource': _resource,
        },
      );
      final identity = await _identity(
        body['id_token'],
        clientId: issuedId,
        nonce: nonce,
        abort: finished.future,
      );
      if (registration != null && registration.subject != identity.subject) {
        throw ChatGptFailure.authorization;
      }
      final grant = _grant(body, identity);
      if (finished.isCompleted) throw ChatGptFailure.cancelled;
      await save(grant);
      await _reply(request, HttpStatus.ok, '接続が完了しました。アイデアホリホリに戻ってください。');
      return grant;
    } on ChatGptFailure {
      if (request != null) {
        await _reply(
          request,
          HttpStatus.badRequest,
          '接続を完了できませんでした。アイデアホリホリに戻ってください。',
        );
      }
      rethrow;
    } catch (_) {
      if (request != null) {
        await _reply(
          request,
          HttpStatus.badRequest,
          '接続を完了できませんでした。アイデアホリホリに戻ってください。',
        );
      }
      throw finished.isCompleted
          ? ChatGptFailure.cancelled
          : ChatGptFailure.authorization;
    } finally {
      timer.cancel();
      if (!finished.isCompleted) finished.complete();
      await server.close(force: true);
    }
  }

  static String _issuedClientId(List<String>? returned, String? saved) {
    if (returned == null && saved != null) return saved;
    if (returned?.length != 1) throw ChatGptFailure.authorization;
    final id = returned!.single;
    if (!_identifier.hasMatch(id) ||
        id == 'dynamic_agent_client' ||
        (saved != null && id != saved)) {
      throw ChatGptFailure.authorization;
    }
    return id;
  }

  static Future<void> _reply(
    HttpRequest request,
    int status,
    String message,
  ) async {
    try {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType('text', 'plain', charset: 'utf-8')
        ..headers.set('Cache-Control', 'no-store')
        ..headers.set('Referrer-Policy', 'no-referrer')
        ..headers.set(
          'Content-Security-Policy',
          "default-src 'none'; frame-ancestors 'none'",
        )
        ..write(message);
      await request.response.close().timeout(const Duration(seconds: 2));
    } catch (_) {
      // The browser may have closed after receiving the result.
    }
  }

  Future<ChatGptRegistration> _identity(
    Object? token, {
    required String clientId,
    required String nonce,
    required Future<void> abort,
  }) async {
    if (token is! String || token.length > 32768) {
      throw ChatGptFailure.authorization;
    }
    final segments = token.split('.');
    if (segments.length != 3) throw ChatGptFailure.authorization;
    final header = _decodeMap(
      utf8.decode(base64Url.decode(base64Url.normalize(segments.first))),
    );
    final kid = header['kid'];
    if (header['alg'] != 'RS256' ||
        kid is! String ||
        !_identifier.hasMatch(kid) ||
        header.keys.any(
          (key) => key != 'alg' && key != 'kid' && key != 'typ',
        )) {
      throw ChatGptFailure.authorization;
    }
    final jwks = await _json('/.well-known/jwks.json', abort: abort);
    final keys = jwks['keys'];
    if (keys is! List) throw ChatGptFailure.authorization;
    final matching = keys.whereType<Map<String, dynamic>>().where(
      (key) =>
          key['kid'] == kid &&
          key['kty'] == 'RSA' &&
          (key['alg'] == null || key['alg'] == 'RS256') &&
          (key['use'] == null || key['use'] == 'sig'),
    );
    if (matching.length != 1) throw ChatGptFailure.authorization;
    final keyStore = JsonWebKeyStore()
      ..addKey(JsonWebKey.fromJson(matching.single));
    final signed = JsonWebSignature.fromCompactSerialization(token);
    final payload = await signed.getPayload(
      keyStore,
      allowedAlgorithms: ['RS256'],
    );
    final claims = _decodeMap(payload.stringContent);
    final audience = claims['aud'];
    final subject = claims['sub'];
    final expiry = claims['exp'];
    final issuedAt = claims['iat'];
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (claims['iss'] != _origin ||
        (audience != clientId &&
            !(audience is List &&
                audience.length == 1 &&
                audience.single == clientId)) ||
        (claims.containsKey('azp') && claims['azp'] != clientId) ||
        claims['nonce'] != nonce ||
        expiry is! num ||
        expiry <= now ||
        issuedAt is! num ||
        issuedAt > now + 60 ||
        subject is! String ||
        subject.isEmpty ||
        subject.length > 512) {
      throw ChatGptFailure.authorization;
    }
    final email = claims['email'];
    return ChatGptRegistration(
      clientId: clientId,
      subject: subject,
      email:
          claims['email_verified'] == true &&
              email is String &&
              email.length <= 254
          ? email
          : null,
    );
  }

  Future<ChatGptGrant> refresh(ChatGptGrant current) async {
    final refresh = current.refreshToken;
    if (refresh == null) throw ChatGptFailure.reauthorize;
    final body = await _json(
      '/api/accounts/oauth/token',
      refreshing: true,
      fields: {
        'grant_type': 'refresh_token',
        'client_id': current.registration.clientId,
        'refresh_token': refresh,
        'resource': _resource,
      },
    );
    final grant = _grant(body, current.registration, previousRefresh: refresh);
    if (!grant.hasPlan) throw ChatGptFailure.reauthorize;
    return grant;
  }

  Future<void> revoke(ChatGptGrant grant) async {
    final refresh = grant.refreshToken;
    if (refresh == null) return;
    final discovery = await _json('/.well-known/openid-configuration');
    const path = '/api/accounts/oauth/revoke';
    if (discovery['issuer'] != _origin ||
        discovery['revocation_endpoint'] != '$_origin$path') {
      throw ChatGptFailure.authorization;
    }
    final fields = {
      'client_id': grant.registration.clientId,
      'token': refresh,
      'token_type_hint': 'refresh_token',
    };
    try {
      await _json(path, emptyOk: true, fields: fields);
    } on ChatGptFailure catch (failure) {
      if (failure != ChatGptFailure.network) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await _json(path, emptyOk: true, fields: fields);
    }
  }

  static ChatGptGrant _grant(
    Map<String, dynamic> body,
    ChatGptRegistration registration, {
    String? previousRefresh,
  }) {
    final scope = body['scope'];
    final hasPlan =
        (scope is String && scope.split(RegExp(r'\s+')).contains(_planScope)) ||
        (scope == null && previousRefresh != null);
    final access = body['access_token'];
    final refresh = body['refresh_token'] ?? previousRefresh;
    final expiry = body['expires_in'];
    if (hasPlan &&
        (access is! String ||
            access.isEmpty ||
            refresh is! String ||
            refresh.isEmpty ||
            expiry is! int ||
            expiry <= 0)) {
      throw ChatGptFailure.authorization;
    }
    return ChatGptGrant(
      registration: registration,
      accessToken: hasPlan ? access as String : null,
      refreshToken: hasPlan ? refresh as String : null,
      expiresAt: DateTime.now().add(
        Duration(seconds: hasPlan ? expiry as int : 0),
      ),
    );
  }

  static Map<String, dynamic> _decodeMap(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic>) throw ChatGptFailure.authorization;
    return decoded;
  }

  static Future<Map<String, dynamic>> _json(
    String path, {
    Map<String, String>? fields,
    Future<void>? abort,
    bool refreshing = false,
    bool emptyOk = false,
  }) async {
    final client = http.Client();
    try {
      final request = http.AbortableRequest(
        fields == null ? 'GET' : 'POST',
        Uri.parse('$_origin$path'),
        abortTrigger: abort,
      )..followRedirects = false;
      if (fields != null) request.bodyFields = fields;
      final response = await (() async {
        final streamed = await client.send(request);
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in streamed.stream) {
          if (bytes.length + chunk.length > 1024 * 1024) {
            throw ChatGptFailure.authorization;
          }
          bytes.add(chunk);
        }
        return http.Response.bytes(bytes.takeBytes(), streamed.statusCode);
      })().timeout(_timeout);
      if (response.statusCode == 200 && emptyOk && response.bodyBytes.isEmpty) {
        return {};
      }
      if (response.statusCode >= 500 || response.statusCode == 429) {
        throw ChatGptFailure.network;
      }
      if (response.statusCode != 200 && !refreshing) {
        throw ChatGptFailure.authorization;
      }
      final body = _decodeMap(utf8.decode(response.bodyBytes));
      if (response.statusCode != 200) {
        if (const {
          'invalid_grant',
          'invalid_refresh_token',
          'token_expired',
          'refresh_token_expired',
          'refresh_token_invalidated',
          'refresh_token_reused',
        }.contains(body['error'])) {
          throw ChatGptFailure.reauthorize;
        }
        throw ChatGptFailure.authorization;
      }
      return body;
    } on ChatGptFailure {
      rethrow;
    } on http.RequestAbortedException {
      throw ChatGptFailure.cancelled;
    } on FormatException {
      throw ChatGptFailure.authorization;
    } catch (_) {
      throw ChatGptFailure.network;
    } finally {
      client.close();
    }
  }
}
