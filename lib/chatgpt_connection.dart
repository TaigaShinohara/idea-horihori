import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'chatgpt_oauth.dart';

/// Keeps account registrations and their tokens together in one protected record.
class ChatGptConnection extends ChangeNotifier with WidgetsBindingObserver {
  ChatGptConnection({
    required this.readSecret,
    required this.writeSecret,
    ChatGptOAuth? oauth,
    Future<List<String>> Function()? readSignedOut,
    Future<void> Function(List<String>)? writeSignedOut,
  }) : _readSignedOut = readSignedOut ?? _readMarker,
       _writeSignedOut = writeSignedOut ?? _writeMarker,
       _oauth = oauth ?? ChatGptOAuth(openBrowser: _openBrowser) {
    WidgetsBinding.instance.addObserver(this);
  }

  static const _key = 'chatgpt_oss_connections_v1';
  static const _hostKey = 'chatgpt_oss_host_v1';
  static const _signedOutKey = 'chatgpt_oss_signed_out_v1';
  static const _storageTimeout = Duration(seconds: 5);

  final Future<String?> Function(String) readSecret;
  final Future<void> Function(String, String) writeSecret;
  final ChatGptOAuth _oauth;

  /// 保護領域へ書けなくてもサインアウトを覚える控え（秘密を含まないIDのみ）。
  final Future<List<String>> Function() _readSignedOut;
  final Future<void> Function(List<String>) _writeSignedOut;
  final _signedOut = <String>{};
  bool _unsaved = false;

  static Future<List<String>> _readMarker() async =>
      (await SharedPreferences.getInstance()).getStringList(_signedOutKey) ??
      const [];

  static Future<void> _writeMarker(List<String> ids) async {
    final preferences = await SharedPreferences.getInstance();
    if (ids.isEmpty) {
      await preferences.remove(_signedOutKey);
    } else {
      await preferences.setStringList(_signedOutKey, ids);
    }
  }

  Future<void> _saveMarker() async {
    try {
      await _writeSignedOut(_signedOut.toList()).timeout(_storageTimeout);
    } catch (_) {
      // 控えも書けない場合は、保護領域の保存結果を利用者に伝える。
    }
  }

  Map<String, ChatGptGrant> _grants = {};
  String? _activeId;
  String? _hostId;
  Completer<void>? _signIn;
  bool _signInCommitted = false;
  final _refreshing = <String, Future<ChatGptGrant>>{};
  Future<void> _writes = Future.value();
  Future<void>? _restoring;
  bool _signingOut = false;
  bool _switchingAccount = false;
  bool _consent = false;
  int _revision = 0;
  bool _disposed = false;
  String? message;

  ChatGptGrant? get _active => _grants[_activeId];
  ChatGptRegistration? get account => _active?.registration;
  List<ChatGptRegistration> get registrations =>
      _grants.values.map((grant) => grant.registration).toList(growable: false);
  bool get canUsePlan => !_signingOut && _active?.hasPlan == true;
  bool get consent => _consent;
  bool get busy => _signIn != null || _signingOut || _switchingAccount;
  bool get signingIn => _signIn != null;
  int get revision => _revision;

  static Future<bool> _openBrowser(Uri url) => launchUrl(
    url,
    mode: Platform.isIOS
        ? LaunchMode.inAppBrowserView
        : LaunchMode.externalApplication,
  );

  Future<void> restore() => _restoring ??= _restore();

  Future<void> _restore() async {
    try {
      final saved = await readSecret(_key).timeout(_storageTimeout);
      if (saved == null) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      final grants = (data['grants'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(ChatGptGrant.fromJson);
      _grants = {
        for (final grant in grants) grant.registration.clientId: grant,
      };
      _activeId = data['active'] as String?;
      await _applySignedOut();
    } catch (_) {
      message = ChatGptFailure.storage.message;
    }
  }

  /// 保護領域に残った、サインアウト済みの接続を無効にする。
  Future<void> _applySignedOut() async {
    try {
      _signedOut.addAll(await _readSignedOut().timeout(_storageTimeout));
    } catch (_) {
      return;
    }
    if (_signedOut.isEmpty) return;
    for (final id in _signedOut) {
      final grant = _grants[id];
      if (grant != null) _grants[id] = _disconnected(grant);
    }
    try {
      await _persist(_grants, _activeId);
    } on ChatGptFailure {
      // 控えを残し、次の起動でも無効にする。
    }
  }

  void setConsent(bool allowed) {
    _consent = allowed && canUsePlan && !busy;
    _changed();
  }

  Future<void> signIn({
    ChatGptRegistration? registration,
    bool requestConsent = false,
  }) async {
    if (busy) return;
    final signal = _signIn = Completer<void>();
    _signInCommitted = false;
    _consent = false;
    message = null;
    _changed();
    try {
      final hostId = await _installationId();
      if (signal.isCompleted) throw ChatGptFailure.cancelled;
      final grant = await _oauth.authorize(
        hostId: hostId,
        registration: registration,
        requestConsent: requestConsent,
        cancelled: signal.future,
        save: (grant) => _write(() async {
          if (signal.isCompleted) throw ChatGptFailure.cancelled;
          final clientId = grant.registration.clientId;
          final updated = {..._grants, clientId: grant};
          await _persist(updated, clientId);
          if (signal.isCompleted) {
            await _persist(_grants, _activeId);
            throw ChatGptFailure.cancelled;
          }
          _grants = updated;
          _activeId = clientId;
          _signInCommitted = true;
        }),
      );
      if (!signal.isCompleted && !grant.hasPlan) {
        message = '接続しました。ChatGPTプランの利用は許可されていません。';
      }
    } on ChatGptFailure catch (failure) {
      message = failure.message;
    } catch (_) {
      message = ChatGptFailure.authorization.message;
    } finally {
      if (!signal.isCompleted) signal.complete();
      _signIn = null;
      _changed();
    }
  }

  void cancelSignIn() {
    final signIn = _signIn;
    if (!_signInCommitted && signIn != null && !signIn.isCompleted) {
      signIn.complete();
    }
  }

  Future<void> selectAccount(String clientId) async {
    if (busy || clientId == _activeId || !_grants.containsKey(clientId)) return;
    _switchingAccount = true;
    setConsent(false);
    try {
      await _write(() async {
        await _persist(_grants, clientId);
        _activeId = clientId;
      });
      message = null;
    } on ChatGptFailure catch (failure) {
      message = failure.message;
    } finally {
      _switchingAccount = false;
      _changed();
    }
  }

  Future<void> forgetAccount() async {
    final grant = _active;
    if (busy || grant == null || grant.hasPlan) return;
    _switchingAccount = true;
    setConsent(false);
    try {
      await _write(() async {
        final updated = {..._grants}..remove(grant.registration.clientId);
        final next = updated.keys.firstOrNull;
        await _persist(updated, next);
        _grants = updated;
        _activeId = next;
      });
      message = null;
    } on ChatGptFailure catch (failure) {
      message = failure.message;
    } finally {
      _switchingAccount = false;
      _changed();
    }
  }

  Future<void> signOut() async {
    final grant = _active;
    if (busy || grant == null) return;
    _consent = false;
    _signingOut = true;
    message = null;
    _changed();
    ChatGptGrant latest = grant;
    try {
      // A rotating refresh may have just issued a replacement. Requests are
      // already disabled, and the result is used only to revoke this grant.
      final pending = _refreshing[grant.registration.clientId];
      if (pending != null) {
        try {
          final refreshed = await pending;
          if (refreshed.registration.clientId == grant.registration.clientId) {
            latest = refreshed;
          }
        } catch (_) {
          // Revoke the last known token if there was no successful refresh.
          // 保存だけが失敗した場合は、保持している新しいトークンを失効させる。
          latest = _grants[grant.registration.clientId] ?? grant;
        }
      } else {
        latest = _grants[grant.registration.clientId] ?? grant;
      }
      await _write(() async {
        // 先行する保存に消されないよう、書き込みの順番が来てから控える。
        _signedOut.add(grant.registration.clientId);
        await _saveMarker();
        final updated = {
          ..._grants,
          grant.registration.clientId: _disconnected(grant),
        };
        _grants = updated;
        await _persist(updated, _activeId);
      });
      try {
        await _oauth.revoke(latest);
      } catch (_) {
        message = '端末の接続を解除しました。OpenAI側の解除はChatGPTの設定で確認してください。';
      }
    } on ChatGptFailure catch (failure) {
      message = failure.message;
      try {
        await _oauth.revoke(latest);
      } catch (_) {
        // The user-facing storage failure remains the primary result.
      }
    } finally {
      _signingOut = false;
      _changed();
    }
  }

  Future<String> accessToken(int expectedRevision) async {
    final grant = _active;
    if (!consent || expectedRevision != revision || grant?.hasPlan != true) {
      throw ChatGptFailure.cancelled;
    }
    if (_unsaved) {
      try {
        await _write(() => _persist(_grants, _activeId));
      } on ChatGptFailure {
        // 新しいトークンは保持しているので、保存は次の機会にやり直す。
      }
      if (!consent || expectedRevision != revision) {
        throw ChatGptFailure.cancelled;
      }
    }
    if (grant!.expiresAt.isAfter(
      DateTime.now().add(const Duration(minutes: 1)),
    )) {
      return grant.accessToken!;
    }
    final id = grant.registration.clientId;
    final pending = _refreshing.putIfAbsent(id, () => _refresh(grant));
    try {
      final refreshed = await pending;
      if (!consent || expectedRevision != revision || !canUsePlan) {
        throw ChatGptFailure.cancelled;
      }
      return refreshed.accessToken!;
    } finally {
      if (identical(_refreshing[id], pending)) _refreshing.remove(id);
    }
  }

  Future<void> requireReauthorization(int expectedRevision) async {
    final active = _active;
    if (active == null || expectedRevision != revision) return;
    setConsent(false);
    await _deactivate(active);
  }

  Future<ChatGptGrant> _refresh(ChatGptGrant grant) async {
    try {
      final refreshed = await _oauth.refresh(grant);
      await _write(() async {
        final id = grant.registration.clientId;
        if (_signingOut || !identical(_grants[id], grant)) return;
        // 古い更新トークンは使えないため、保存より先に差し替える。
        _grants = {..._grants, id: refreshed};
        _unsaved = true;
        await _persist(_grants, _activeId);
      });
      return refreshed;
    } on ChatGptFailure catch (failure) {
      if (failure == ChatGptFailure.reauthorize && !_signingOut) {
        await _deactivate(grant);
      }
      rethrow;
    }
  }

  Future<void> _deactivate(ChatGptGrant grant) async {
    await _write(() async {
      final id = grant.registration.clientId;
      if (!identical(_grants[id], grant)) return;
      if (_activeId == id) _consent = false;
      _grants = {..._grants, id: _disconnected(grant)};
      message = ChatGptFailure.reauthorize.message;
      _changed();
      await _persist(_grants, _activeId);
    });
  }

  static ChatGptGrant _disconnected(ChatGptGrant grant) => ChatGptGrant(
    registration: grant.registration,
    accessToken: null,
    refreshToken: null,
    expiresAt: grant.expiresAt,
  );

  Future<String> _installationId() async {
    if (_hostId case final id?) return id;
    try {
      final stored = await readSecret(_hostKey).timeout(_storageTimeout);
      if (stored != null && stored.isNotEmpty) return _hostId = stored;
      final bytes = ChatGptOAuth.randomId(16);
      final hex = base64Url
          .decode(base64Url.normalize(bytes))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final id =
          'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-4${hex.substring(13, 16)}-8${hex.substring(17, 20)}-${hex.substring(20)}';
      await writeSecret(_hostKey, id).timeout(_storageTimeout);
      if (await readSecret(_hostKey).timeout(_storageTimeout) != id) {
        throw ChatGptFailure.storage;
      }
      return _hostId = id;
    } catch (_) {
      throw ChatGptFailure.storage;
    }
  }

  Future<void> _persist(
    Map<String, ChatGptGrant> grants,
    String? active,
  ) async {
    final payload = jsonEncode({
      'active': active,
      'grants': grants.values.map((grant) => grant.toJson()).toList(),
    });
    try {
      await writeSecret(_key, payload).timeout(_storageTimeout);
      if (await readSecret(_key).timeout(_storageTimeout) != payload) {
        throw ChatGptFailure.storage;
      }
    } catch (_) {
      throw ChatGptFailure.storage;
    }
    _unsaved = false;
    // 保存できた内容が正になるので、サインアウトの控えは不要。
    if (_signedOut.isNotEmpty) {
      _signedOut.clear();
      await _saveMarker();
    }
  }

  Future<void> _write(Future<void> Function() action) {
    final write = _writes.then((_) => action());
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  void _changed() {
    _revision++;
    if (!_disposed) notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _changed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposed = true;
    cancelSignIn();
    _consent = false;
    _revision++;
    super.dispose();
  }
}
