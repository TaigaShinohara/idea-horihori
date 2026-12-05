// ignore_for_file: prefer_initializing_formals
// （gateway / uploader / httpClient はテスト差し替え用の注入パラメータで、
//   初期化フォーマルでは既定値つき差し替えを表せないため意図的に通常代入を使う）
import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'google_workspace_config.dart';
import 'models.dart';
import 'plan_document.dart';

/// Google Workspace 連携で発生する、ユーザー向け例外。
/// メッセージにアクセストークン等の秘密情報は絶対に含めない。
class GoogleWorkspaceException implements Exception {
  final String message;

  /// Drive API が返したHTTPステータス。
  final int? statusCode;

  /// 作成要求が届いたか分からない失敗（時間切れ、切断、5xxなど）。
  final bool mayHaveCreated;

  const GoogleWorkspaceException(
    this.message, {
    this.statusCode,
    this.mayHaveCreated = false,
  });

  @override
  String toString() => message;
}

/// サインイン中の Google アカウントの最小情報。
class GoogleAccountInfo {
  final String id;
  final String email;
  final String? displayName;

  const GoogleAccountInfo({
    required this.id,
    required this.email,
    this.displayName,
  });
}

/// google_sign_in プラグインへの窓口。実機実装は [GoogleSignInGateway]、
/// テストではフェイクを差し替える。
abstract class GoogleAccountGateway {
  /// 前回のサインインを静かに復元する。未サインイン・失敗時は null。
  Future<GoogleAccountInfo?> restoreAccount();

  /// 対話的にサインインする。キャンセル・失敗は
  /// [GoogleWorkspaceException] を投げる。
  Future<GoogleAccountInfo> signIn();

  Future<void> signOut();

  /// drive.file スコープのアクセストークンを返す。
  /// まだ認可されておらず [interactive] が false の場合は null。
  /// 未サインインの場合も null。
  Future<String?> accessToken({required bool interactive});

  /// APIに拒否されたトークンを端末のキャッシュから破棄する。
  Future<void> clearAccessToken(String token);
}

/// google_sign_in 7.x による [GoogleAccountGateway] 実装。
///
/// 7.x の作法: シングルトン [GoogleSignIn.instance] を initialize してから、
/// authenticate() で認証、authorizationClient でスコープ認可を分けて行う。
class GoogleSignInGateway implements GoogleAccountGateway {
  final GoogleWorkspaceConfig config;

  GoogleSignInAccount? _account;
  Future<void>? _initFuture;

  GoogleSignInGateway(this.config);

  Future<void> _ensureInitialized() {
    return _initFuture ??= GoogleSignIn.instance.initialize(
      clientId: config.iosClientId.isEmpty ? null : config.iosClientId,
      serverClientId: config.webClientId.isEmpty ? null : config.webClientId,
    );
  }

  static GoogleAccountInfo _toInfo(GoogleSignInAccount account) =>
      GoogleAccountInfo(
        id: account.id,
        email: account.email,
        displayName: account.displayName,
      );

  static GoogleWorkspaceException _mapError(Object error) {
    if (error is GoogleSignInException) {
      return switch (error.code) {
        GoogleSignInExceptionCode.canceled => const GoogleWorkspaceException(
          'Google サインインがキャンセルされました。',
        ),
        GoogleSignInExceptionCode.clientConfigurationError =>
          const GoogleWorkspaceException(
            'Google 連携の設定に問題があります。セットアップ（パッケージ名と署名の登録）を確認してください。',
          ),
        _ => GoogleWorkspaceException(
          'Google サインインに失敗しました（${error.code.name}）。',
        ),
      };
    }
    return const GoogleWorkspaceException('Google サインインに失敗しました。');
  }

  @override
  Future<GoogleAccountInfo?> restoreAccount() async {
    try {
      await _ensureInitialized();
      final future = GoogleSignIn.instance.attemptLightweightAuthentication();
      if (future == null) return null;
      final account = await future;
      if (account == null) return null;
      _account = account;
      return _toInfo(account);
    } catch (_) {
      // 復元できない場合は未サインイン扱い（アプリは通常どおり動く）。
      return null;
    }
  }

  @override
  Future<GoogleAccountInfo> signIn() async {
    await _ensureInitialized();
    if (!GoogleSignIn.instance.supportsAuthenticate()) {
      throw const GoogleWorkspaceException(
        'この端末では Google サインインを開始できませんでした。',
      );
    }
    try {
      final account = await GoogleSignIn.instance.authenticate();
      _account = account;
      return _toInfo(account);
    } on GoogleSignInException catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> signOut() async {
    await _ensureInitialized();
    await GoogleSignIn.instance.signOut();
    _account = null;
  }

  @override
  Future<void> clearAccessToken(String token) async {
    await _ensureInitialized();
    await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
      accessToken: token,
    );
  }

  @override
  Future<String?> accessToken({required bool interactive}) async {
    await _ensureInitialized();
    var account = _account;
    if (account == null) {
      final restored = await restoreAccount();
      if (restored == null) return null;
      account = _account;
      if (account == null) return null;
    }
    final client = account.authorizationClient;
    try {
      final existing = await client.authorizationForScopes(
        GoogleWorkspaceConfig.scopes,
      );
      if (existing != null) return existing.accessToken;
      if (!interactive) return null;
      final granted = await client.authorizeScopes(
        GoogleWorkspaceConfig.scopes,
      );
      return granted.accessToken;
    } on GoogleSignInException catch (e) {
      throw _mapError(e);
    }
  }
}

/// ドライブへ作成されたドキュメント。
class UploadedGoogleDoc {
  final String id;
  final String name;
  final String? webViewLink;

  const UploadedGoogleDoc({
    required this.id,
    required this.name,
    this.webViewLink,
  });
}

/// Google Drive API v3 へのアップロード（multipart/related）。
/// mimeType に Google ドキュメントを指定すると、テキストが
/// Google ドキュメントへ変換されて保存される。
class GoogleDriveUploader {
  static const String uploadEndpoint =
      'https://www.googleapis.com/upload/drive/v3/files';
  static const String filesEndpoint =
      'https://www.googleapis.com/drive/v3/files';
  static const String sendIdProperty = 'horihoriSendId';
  static const String googleDocMimeType =
      'application/vnd.google-apps.document';
  static const Duration uploadTimeout = Duration(seconds: 20);

  final http.Client? _httpClient;

  final Duration timeout;

  GoogleDriveUploader({http.Client? httpClient, this.timeout = uploadTimeout})
    : _httpClient = httpClient;

  /// multipart 境界を暗号学的に安全な乱数で生成する。
  static String generateBoundary({Random? random}) {
    final rng = random ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final token = base64Url.encode(bytes).replaceAll('=', '');
    return 'horihori-drive-$token';
  }

  /// multipart/related のボディを組み立てる（テスト可能な静的ヘルパー）。
  static String buildMultipartBody({
    required String name,
    required String content,
    String? boundary,
    String? sendId,
  }) {
    final resolvedBoundary = boundary ?? generateBoundary();
    final metadata = jsonEncode({
      'name': name,
      'mimeType': googleDocMimeType,
      if (sendId != null) 'appProperties': {sendIdProperty: sendId},
    });
    final buf = StringBuffer()
      ..write('--$resolvedBoundary\r\n')
      ..write('Content-Type: application/json; charset=UTF-8\r\n\r\n')
      ..write('$metadata\r\n')
      ..write('--$resolvedBoundary\r\n')
      ..write('Content-Type: text/plain; charset=UTF-8\r\n\r\n')
      ..write(content)
      ..write('\r\n--$resolvedBoundary--\r\n');
    return buf.toString();
  }

  /// [sendId] を付けて作成済みの文書を探す。無ければ null。
  /// Google ドキュメントへの変換では事前採番のIDが使えないため、
  /// 結果が分からなかった送信はこの印で照合する。
  Future<UploadedGoogleDoc?> findBySendId({
    required String accessToken,
    required String sendId,
  }) async {
    final uri = Uri.parse(filesEndpoint).replace(
      queryParameters: {
        'q':
            "appProperties has { key='$sendIdProperty' and value='$sendId' } "
            'and trashed=false',
        'fields': 'files(id,name,webViewLink)',
        'spaces': 'drive',
      },
    );
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $accessToken';
    final body = await _send(request);
    try {
      final decoded = json.decode(body);
      final files = decoded is Map ? decoded['files'] : null;
      if (files is! List) throw const FormatException();
      return files.isEmpty
          ? null
          : parseUploadResponse(json.encode(files.first));
    } on FormatException {
      throw const GoogleWorkspaceException(
        'ドライブへの送信に失敗しました（応答形式が不正です）。',
      );
    }
  }

  static UploadedGoogleDoc parseUploadResponse(String body) {
    final decoded = json.decode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const GoogleWorkspaceException(
        'ドライブへの送信に失敗しました（応答形式が不正です）。',
      );
    }
    final id = decoded['id'];
    final name = decoded['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      throw const GoogleWorkspaceException(
        'ドライブへの送信に失敗しました（応答にドキュメント情報がありません）。',
      );
    }
    final link = decoded['webViewLink'];
    return UploadedGoogleDoc(
      id: id,
      name: name,
      webViewLink: link is String && link.isNotEmpty ? link : null,
    );
  }

  Future<UploadedGoogleDoc> uploadAsGoogleDoc({
    required String accessToken,
    required String name,
    required String content,
    String? sendId,
  }) async {
    final uri = Uri.parse(uploadEndpoint).replace(
      queryParameters: {
        'uploadType': 'multipart',
        'fields': 'id,name,webViewLink',
      },
    );
    final boundary = generateBoundary();
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $accessToken'
      ..headers['Content-Type'] = 'multipart/related; boundary=$boundary'
      ..bodyBytes = utf8.encode(
        buildMultipartBody(
          name: name,
          content: content,
          boundary: boundary,
          sendId: sendId,
        ),
      );
    final body = await _send(request);
    try {
      return parseUploadResponse(body);
    } on GoogleWorkspaceException catch (e) {
      throw GoogleWorkspaceException(e.message, mayHaveCreated: true);
    } on FormatException {
      throw const GoogleWorkspaceException(
        'ドライブへの送信に失敗しました（応答形式が不正です）。',
        mayHaveCreated: true,
      );
    }
  }

  Future<String> _send(http.Request request) async {
    final ownedClient = _httpClient == null ? http.Client() : null;
    final client = _httpClient ?? ownedClient!;
    try {
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      if (response.statusCode != 200) {
        throw GoogleWorkspaceException(
          'ドライブへの送信に失敗しました (Status: ${response.statusCode})',
          statusCode: response.statusCode,
          mayHaveCreated: response.statusCode >= 500,
        );
      }
      return utf8.decode(response.bodyBytes);
    } on GoogleWorkspaceException {
      rethrow;
    } on TimeoutException {
      throw const GoogleWorkspaceException(
        'ドライブへの送信がタイムアウトしました。通信状況を確認してもう一度お試しください。',
        mayHaveCreated: true,
      );
    } on http.ClientException {
      throw const GoogleWorkspaceException(
        'ドライブに接続できませんでした。通信状況を確認してください。',
        mayHaveCreated: true,
      );
    } on SocketException {
      throw const GoogleWorkspaceException(
        'ドライブに接続できませんでした。通信状況を確認してください。',
        mayHaveCreated: true,
      );
    } on FormatException {
      throw const GoogleWorkspaceException(
        'ドライブへの送信に失敗しました（応答形式が不正です）。',
        mayHaveCreated: true,
      );
    } finally {
      ownedClient?.close();
    }
  }
}

/// Google Workspace 連携の窓口（設定画面・詳細画面から使う）。
///
/// 未設定ビルドではプラグインに一切触れず、状態表示と例外メッセージだけで
/// 正直に「未設定」を伝える。設定済みビルドでは、サインイン状態の確認、
/// サインイン／サインアウト、企画メモのドキュメント化を提供する。
class GoogleWorkspaceService {
  static const Set<String> _allowedExternalHosts = {
    'docs.google.com',
    'drive.google.com',
  };

  /// 外部ブラウザで開くことを許可する Google ドキュメント／ドライブ URL か検証する。
  static bool isAllowedExternalUrl(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      _allowedExternalHosts.contains(uri.host.toLowerCase());

  static Future<bool> _launchExternal(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  /// 開けたときは null。開けないときは利用者向けの一文を返す。
  static Future<String?> openExternalDocument(
    Uri uri, {
    Future<bool> Function(Uri uri)? launch,
  }) async {
    if (!isAllowedExternalUrl(uri)) {
      return '安全に開けないURLのため、表示を中止しました。';
    }
    try {
      final opened = await (launch ?? _launchExternal)(uri);
      if (!opened) {
        return 'ドキュメントを開けませんでした。端末のブラウザで開けるか確認してください。';
      }
      return null;
    } catch (_) {
      return 'ドキュメントを開けませんでした。端末のブラウザで開けるか確認してください。';
    }
  }
  final GoogleWorkspaceConfig config;
  final GoogleAccountGateway? _gatewayOverride;
  final GoogleDriveUploader _uploader;
  GoogleAccountGateway? _gateway;

  /// 結果が分からなかった送信（内容 → 送信ID）。画面を開き直しても
  /// 重複させないようアプリ起動中は共有する。再起動すると消える。
  static final Map<(String, String), String> _unconfirmed = {};

  GoogleWorkspaceService({
    GoogleWorkspaceConfig? config,
    GoogleAccountGateway? gateway,
    GoogleDriveUploader? uploader,
    http.Client? httpClient,
  }) : config = config ?? GoogleWorkspaceConfig.fromEnvironment,
       _gatewayOverride = gateway,
       _uploader = uploader ?? GoogleDriveUploader(httpClient: httpClient);

  bool get isConfigured => config.isConfigured;

  GoogleAccountGateway get _accountGateway =>
      _gatewayOverride ?? (_gateway ??= GoogleSignInGateway(config));

  void _requireConfigured() {
    if (!isConfigured) {
      throw const GoogleWorkspaceException(
        'Google連携は未設定（セットアップ待ち）です。Google Cloud 側の設定が完了したビルドでお試しください。',
      );
    }
  }

  /// サインイン中のアカウント。未設定・未サインイン・失敗時は null。
  Future<GoogleAccountInfo?> currentAccount() async {
    if (!isConfigured) return null;
    try {
      return await _accountGateway.restoreAccount();
    } catch (_) {
      return null;
    }
  }

  Future<GoogleAccountInfo> signIn() async {
    _requireConfigured();
    return _accountGateway.signIn();
  }

  Future<void> signOut() async {
    if (!isConfigured) return;
    await _accountGateway.signOut();
  }

  /// 企画メモを Google ドキュメントとしてドライブへ送る。
  ///
  /// 認可済みトークンがあればそのまま送り、無ければサインイン→
  /// スコープ認可まで対話的に進める（ボタンのタップから呼ぶ前提）。
  Future<UploadedGoogleDoc> sendPlanToDrive(
    Idea idea, {
    PlanMemo? memo,
  }) async {
    _requireConfigured();
    final target = memo ?? (idea.memos.isEmpty ? null : idea.memos.last);
    if (target == null) {
      throw const GoogleWorkspaceException('企画メモがまだありません。');
    }
    var token = await _accountGateway.accessToken(interactive: false);
    if (token == null) {
      await _accountGateway.signIn();
      token = await _accountGateway.accessToken(interactive: true);
    }
    if (token == null) {
      throw const GoogleWorkspaceException(
        'ドライブへのアクセスが許可されませんでした。',
      );
    }
    final name = planDocumentName(idea, memo: target);
    final content = buildPlanDocument(idea, memo: target);
    try {
      return await _createOnce(token, name, content);
    } on GoogleWorkspaceException catch (e) {
      if (e.statusCode != 401) rethrow;
    }
    // 拒否されたトークンを捨て、静かに取り直せたら一度だけ送り直す。
    await _discard(token);
    final fresh = await _accountGateway.accessToken(interactive: false);
    if (fresh == null || fresh == token) throw _expired;
    try {
      return await _createOnce(fresh, name, content);
    } on GoogleWorkspaceException catch (e) {
      if (e.statusCode != 401) rethrow;
      await _discard(fresh);
      throw _expired;
    }
  }

  static const _expired = GoogleWorkspaceException(
    'Google の認可が無効になりました。もう一度送信してください。',
    statusCode: 401,
  );

  Future<void> _discard(String token) async {
    try {
      await _accountGateway.clearAccessToken(token);
    } catch (_) {
      // 破棄に失敗しても、利用者には認可の失敗を伝える。
    }
  }

  Future<UploadedGoogleDoc> _createOnce(
    String token,
    String name,
    String content,
  ) async {
    final key = (name, content);
    final previous = _unconfirmed[key];
    if (previous != null) {
      final existing = await _uploader.findBySendId(
        accessToken: token,
        sendId: previous,
      );
      if (existing != null) {
        _unconfirmed.remove(key);
        return existing;
      }
    }
    final sendId = previous ?? GoogleDriveUploader.generateBoundary();
    try {
      final doc = await _uploader.uploadAsGoogleDoc(
        accessToken: token,
        name: name,
        content: content,
        sendId: sendId,
      );
      _unconfirmed.remove(key);
      return doc;
    } on GoogleWorkspaceException catch (e) {
      if (e.mayHaveCreated) _unconfirmed[key] = sendId;
      rethrow;
    }
  }
}
