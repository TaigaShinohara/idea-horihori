import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_backend.dart';
import 'app_config.dart';
import 'chatgpt_connection.dart';
import 'chatgpt_responses.dart';
import 'dig_mode.dart';
import 'models.dart';
import 'on_device_backend.dart';

/// 端末内のみの保存（SharedPreferences に JSON）。アカウント・同期なし。
/// APIキーはここに保存するが、ログには決して出さない。
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformSecretStore implements SecretStore {
  static const FlutterSecureStorage _defaultStorage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final FlutterSecureStorage _storage;
  PlatformSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? _defaultStorage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class StoreFailure implements Exception {
  const StoreFailure(this.message);
  final String message;
}

class IdeaStore extends ChangeNotifier {
  static const Duration onDeviceCacheTtl = Duration(minutes: 2);
  static const Duration onDeviceAvailableCacheTtl = Duration(minutes: 5);

  final SecretStore _secrets;
  final DateTime Function() _now;

  IdeaStore({SecretStore? secrets, DateTime Function()? now})
    : _secrets = secrets ?? PlatformSecretStore(),
      _now = now ?? DateTime.now;

  late final ChatGptConnection? chatGpt = AppConfig.chatGptPrivacyUrl == null
      ? null
      : ChatGptConnection(readSecret: _secrets.read, writeSecret: _secrets.write);

  List<Idea> ideas = [];
  String _apiKey = '';
  String get apiKey => _apiKey;
  String _model = AppConfig.defaultGeminiModel;
  String get model => _model;
  bool loaded = false;
  bool _loading = false;
  Future<void>? _loadFuture;
  String? loadError;
  bool _remoteConsent = false;
  bool get remoteConsent => _remoteConsent;
  bool _legacyChatGptRemoved = false;
  bool _legacyChatGptCleanupFailed = false;
  bool _legacyChatGptConsentRemovalPending = false;
  bool get legacyChatGptCleanupFailed => _legacyChatGptCleanupFailed;
  String? get legacyChatGptNotice {
    if (_legacyChatGptCleanupFailed) {
      return '旧ChatGPT連携は終了しました。端末の認証情報の削除を確認できませんでした。';
    }
    if (_legacyChatGptRemoved) {
      return '旧ChatGPT連携は終了しました。この端末に旧連携の認証情報は残っていません。';
    }
    return null;
  }

  String? keyStorageError;
  String? ideasRecoveryNotice;
  bool _ideasWritable = true;
  bool get ideasWritable => _ideasWritable;
  OnDeviceCheck? _cachedOnDeviceStatus;
  DateTime? _cachedOnDeviceStatusAt;
  OnDeviceCheck? get cachedOnDeviceStatus {
    final cached = _cachedOnDeviceStatus;
    final at = _cachedOnDeviceStatusAt;
    if (cached == null || at == null) return null;
    final ttl = cached.status == OnDeviceStatus.available
        ? onDeviceAvailableCacheTtl
        : onDeviceCacheTtl;
    if (_now().difference(at) >= ttl) {
      return null;
    }
    return cached;
  }

  final _cloudChanges = ChangeNotifier();
  int _cloudRevision = 0;
  int _consentRevision = 0;
  int _idSeq = 0;
  Future<void> _settingsQueue = Future.value();
  Future<void> _ideasQueue = Future.value();

  /// K3: キー未設定時の初回案内を出したかどうか（1回だけ出す）。
  bool keyGuideShown = false;

  /// 掘り方スタイル（v0.2 項目1）。既定は友達モード。再起動後も保持する。
  DigStyle digStyle = DigStyle.friend;

  Future<SharedPreferences> _prefs() =>
      SharedPreferences.getInstance().timeout(const Duration(seconds: 6));

  Future<void> load() {
    if (_loading) return _loadFuture ?? Future.value();
    _loading = true;
    loadError = null;
    notifyListeners();
    final future = _saveSettings(
      () => _changeIdeas(() async {
        try {
          await _readPreferences(await _prefs());
          loaded = true;
        } catch (_) {
          loadError = '端末のデータを読み込めませんでした。';
        } finally {
          _loading = false;
          _loadFuture = null;
          notifyListeners();
        }
      }),
    );
    _loadFuture = future;
    return future;
  }

  Future<void> _readPreferences(SharedPreferences prefs) async {
    keyStorageError = null;
    _revokeCloud();
    try {
      await _loadApiKey(prefs);
      _remoteConsent =
          hasRemoteKey && prefs.get(AppConfig.prefsRemoteConsentKey) == true;
    } catch (_) {
      _apiKey = '';
      keyStorageError = 'APIキーを安全な保存先から読み込めませんでした。設定で確認してください。';
    }
    final storedModel = prefs.get(AppConfig.prefsModelKey);
    _model = AppConfig.geminiModel(storedModel is String ? storedModel : null);
    if (storedModel is String && storedModel != _model) {
      try {
        await prefs.setString(AppConfig.prefsModelKey, _model);
      } catch (_) {
        // 次回も読み込み時に旧モデルを移行する。
      }
    }
    keyGuideShown = prefs.get(AppConfig.prefsKeyGuideShownKey) == true;
    final style = prefs.get(AppConfig.prefsDigStyleKey);
    digStyle = DigStyleX.fromStorage(style is String ? style : null);
    await _loadIdeas(prefs);
    await _removeLegacyChatGptCredentials(prefs);
    await chatGpt?.restore();
  }

  // 旧版と同じ保護ストレージで、このアプリが保存したキーだけを対象にする。
  static const _legacyChatGptKeys = [
    'chatgpt_access_token',
    'chatgpt_refresh_token',
    'chatgpt_id_token',
    'chatgpt_account_id',
    'chatgpt_expires_at',
  ];
  static const _legacyChatGptConsentKey = 'chatgpt_remote_consent_v1';
  static const _legacyCleanupTimeout = Duration(seconds: 2);

  Future<void> _removeLegacyChatGptCredentials(SharedPreferences prefs) async {
    // 他のキーの削除に失敗しても、残りのキーと同意を処理する。
    _legacyChatGptCleanupFailed = false;
    await Future.wait(_legacyChatGptKeys.map((key) async {
      try {
        if (await _secrets.read(key).timeout(_legacyCleanupTimeout) == null) {
          return;
        }
        await _secrets.delete(key).timeout(_legacyCleanupTimeout);
        if (await _secrets.read(key).timeout(_legacyCleanupTimeout) != null) {
          throw const StoreFailure('旧ChatGPT連携の認証情報が残っています。');
        }
        _legacyChatGptRemoved = true;
      } catch (_) {
        _legacyChatGptCleanupFailed = true;
      }
    }));
    if (_legacyChatGptConsentRemovalPending ||
        prefs.containsKey(_legacyChatGptConsentKey)) {
      try {
        _checkWrite(
          await prefs
              .remove(_legacyChatGptConsentKey)
              .timeout(_legacyCleanupTimeout),
        );
        _legacyChatGptConsentRemovalPending = false;
        _legacyChatGptRemoved = true;
      } catch (_) {
        // SharedPreferences は永続化失敗時もメモリ上の値を先に変える。
        // 再試行で永続化を確認するまで、削除済みとは扱わない。
        _legacyChatGptCleanupFailed = true;
        _legacyChatGptConsentRemovalPending = true;
      }
    }
  }

  Future<void> retryLegacyChatGptCleanup() => _saveSettings(() async {
    try {
      await _removeLegacyChatGptCredentials(await _prefs());
    } catch (_) {
      _legacyChatGptCleanupFailed = true;
    }
    notifyListeners();
  });

  Future<void> _loadApiKey(SharedPreferences prefs) async {
    _apiKey = await _readKey() ?? '';
    final legacy = prefs.get(AppConfig.prefsApiKeyKey);
    if (legacy is! String || legacy.isEmpty) return;
    if (_apiKey.isEmpty && legacy.trim().isNotEmpty) {
      await _writeKey(legacy.trim());
      _apiKey = legacy.trim();
    }
    _checkWrite(await prefs.remove(AppConfig.prefsApiKeyKey));
  }

  Future<void> _loadIdeas(SharedPreferences prefs) async {
    ideas = [];
    ideasRecoveryNotice = null;
    _ideasWritable = true;
    final raw = prefs.get(AppConfig.prefsIdeasKey);
    if (raw == null || raw == '') return;
    var damaged = 0;
    try {
      final records = jsonDecode(raw as String) as List;
      for (final record in records) {
        try {
          ideas.add(Idea.fromJson(record as Map<String, dynamic>));
        } catch (_) {
          damaged++;
        }
      }
    } catch (_) {
      damaged++;
    }
    if (damaged == 0) return;
    try {
      final original = raw is String ? raw : jsonEncode(raw);
      final backup = prefs.get(AppConfig.prefsIdeasBackupKey);
      final alreadySaved = backup == original || prefs.getKeys().any(
        (key) => key.startsWith('${AppConfig.prefsIdeasBackupKey}_') &&
            prefs.get(key) == original,
      );
      if (!alreadySaved) {
        final key = backup == null
            ? AppConfig.prefsIdeasBackupKey
            : '${AppConfig.prefsIdeasBackupKey}_${DateTime.now().microsecondsSinceEpoch}';
        _checkWrite(await prefs.setString(key, original));
      }
      ideasRecoveryNotice = '読み込めないアイデアデータを端末内に退避しました。';
    } catch (_) {
      _ideasWritable = false;
      ideasRecoveryNotice = '元データを保護するため、現在は変更を保存できません。';
    }
  }

  Future<void> _saveIdeas() async {
    if (!loaded || loadError != null) {
      throw const StoreFailure('データの読み込みが完了していません。');
    }
    if (!_ideasWritable) throw StoreFailure(ideasRecoveryNotice!);
    final snapshot = jsonEncode(ideas.map((e) => e.toJson()).toList());
    final prefs = await _prefs();
    _checkWrite(await prefs.setString(AppConfig.prefsIdeasKey, snapshot));
  }

  Future<T> _changeIdeas<T>(Future<T> Function() change) {
    final write = _ideasQueue.then((_) => change());
    _ideasQueue = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  static void _checkWrite(bool saved) {
    if (!saved) throw const StoreFailure('端末に保存できませんでした。もう一度お試しください。');
  }

  List<Idea> get visibleIdeas =>
      ideas.where((i) => !i.archived).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  List<Idea> get archivedIdeas =>
      ideas.where((i) => i.archived).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  /// リモート（Gemini）を使える設定かどうか。
  bool get hasRemoteKey => apiKey.isNotEmpty;

  Future<Idea> addIdea(String title, String note) => _changeIdeas(() async {
    final now = _now();
    final idea = Idea(
      id: '${now.microsecondsSinceEpoch}_${_idSeq++}',
      title: title.trim(),
      note: note.trim(),
      createdAt: now,
    );
    ideas.add(idea);
    try {
      await _saveIdeas();
    } catch (_) {
      ideas.remove(idea);
      rethrow;
    }
    notifyListeners();
    return idea;
  });

  Future<void> updateIdea(Idea idea) => _changeIdeas(() async {
    final index = ideas.indexWhere((e) => e.id == idea.id);
    if (index < 0) throw const StoreFailure('アイデアを確認できませんでした。');
    final previous = ideas[index];
    ideas[index] = idea;
    try {
      await _saveIdeas();
    } catch (_) {
      ideas[index] = previous;
      rethrow;
    }
    notifyListeners();
  });

  (Idea, DigSession) _digSession(String ideaId, String sessionId) {
    for (final idea in ideas) {
      if (idea.id != ideaId || idea.archived) continue;
      for (final session in idea.sessions) {
        if (session.id == sessionId) return (idea, session);
      }
    }
    throw const StoreFailure('深掘りの記録を確認できませんでした。');
  }

  Future<void> saveMemoDraft({
    required String ideaId,
    required String sessionId,
    required String? expectedRevision,
    required MemoDraft draft,
    required bool reviewOpen,
  }) => _changeIdeas(() async {
    final (_, session) = _digSession(ideaId, sessionId);
    final previous = session.reviewDraft;
    final wasOpen = session.reviewOpen;
    if (session.finished ||
        previous?.revision != expectedRevision ||
        draft.memo.input?.sessionId != session.id ||
        draft.memo.input?.answerCount != session.answers.length) {
      throw const StoreFailure('深掘りの記録が更新されました。');
    }
    session.reviewDraft = draft;
    session.reviewOpen = reviewOpen;
    try {
      await _saveIdeas();
    } catch (_) {
      session.reviewDraft = previous;
      session.reviewOpen = wasOpen;
      rethrow;
    }
    notifyListeners();
  });

  Future<PlanMemo> confirmMemoDraft({
    required String ideaId,
    required String sessionId,
    required String revision,
    required PlanMemo edited,
  }) => _changeIdeas(() async {
    final (idea, session) = _digSession(ideaId, sessionId);
    if (session.finished) {
      for (final memo in idea.memos.reversed) {
        if (memo.input?.sessionId == session.id) return memo;
      }
      throw const StoreFailure('すでに完了した深掘りです。');
    }
    final draft = session.reviewDraft;
    if (draft == null ||
        draft.revision != revision ||
        draft.memo.input?.answerCount != session.answers.length) {
      throw const StoreFailure('深掘りの記録が更新されました。');
    }
    final memo = draft.memo.copyWith(
      what: edited.what.trim(),
      who: edited.who.trim(),
      why: edited.why.trim(),
      how: edited.how.trim(),
      nextStep: edited.nextStep.trim(),
      openQuestions: edited.openQuestions?.trim() ?? '',
      createdAt: _now(),
      version: idea.memos.length + 1,
    );
    if (!memo.canConfirm(idea)) {
      throw const StoreFailure('保存する内容を入力してください。');
    }
    final pending = session.pendingQuestion;
    final wasOpen = session.reviewOpen;
    idea.memos.add(memo);
    session.finished = true;
    session.pendingQuestion = null;
    session.reviewDraft = null;
    session.reviewOpen = false;
    try {
      await _saveIdeas();
    } catch (_) {
      idea.memos.removeLast();
      session.finished = false;
      session.pendingQuestion = pending;
      session.reviewDraft = draft;
      session.reviewOpen = wasOpen;
      rethrow;
    }
    notifyListeners();
    return memo;
  });

  Future<void> archiveIdea(Idea idea) => _setArchived(idea, true);

  /// アーカイブから一覧へ戻す。
  Future<void> unarchiveIdea(Idea idea) => _setArchived(idea, false);

  Future<void> _setArchived(Idea idea, bool archived) => _changeIdeas(() async {
    final index = ideas.indexWhere((e) => e.id == idea.id);
    if (index < 0) return;
    final target = ideas[index];
    if (target.archived == archived) return;
    target.archived = archived;
    idea.archived = archived;
    try {
      await _saveIdeas();
    } catch (_) {
      target.archived = !archived;
      idea.archived = !archived;
      rethrow;
    }
    notifyListeners();
  });

  /// 完全に削除する（復元不可。呼び出し側で確認を取ること）。
  Future<void> deleteIdea(Idea idea) => _changeIdeas(() async {
    final index = ideas.indexWhere((e) => e.id == idea.id);
    if (index < 0) return;
    final removed = ideas.removeAt(index);
    try {
      await _saveIdeas();
    } catch (_) {
      ideas.insert(index, removed);
      rethrow;
    }
    notifyListeners();
  });

  /// R-06: 復旧通知を閉じる。元データ保護中（ideasWritable == false）は閉じられない。
  bool dismissRecoveryNotice() {
    if (!_ideasWritable || ideasRecoveryNotice == null) return false;
    ideasRecoveryNotice = null;
    notifyListeners();
    return true;
  }

  /// R-04: 端末AI診断結果のメモリ内キャッシュを更新する。
  void updateOnDeviceStatusCache(OnDeviceCheck status) {
    final changed =
        _cachedOnDeviceStatus?.status != status.status ||
        _cachedOnDeviceStatus?.message != status.message;
    _cachedOnDeviceStatus = status;
    _cachedOnDeviceStatusAt = _now();
    if (changed) notifyListeners();
  }

  /// R-04: 端末AI診断結果のキャッシュをクリアする。
  void clearOnDeviceStatusCache() {
    if (_cachedOnDeviceStatus == null && _cachedOnDeviceStatusAt == null) {
      return;
    }
    _cachedOnDeviceStatus = null;
    _cachedOnDeviceStatusAt = null;
    notifyListeners();
  }

  /// K3: 初回案内を表示済みにし、以後は再表示しない。
  Future<void> markKeyGuideShown() => _saveSettings(() async {
    final prefs = await _prefs();
    _checkWrite(await prefs.setBool(AppConfig.prefsKeyGuideShownKey, true));
    keyGuideShown = true;
    notifyListeners();
  });

  /// 掘り方スタイルを保存する（v0.2 項目1）。
  Future<void> saveDigStyle(DigStyle style) => _saveSettings(() async {
    final prefs = await _prefs();
    _checkWrite(
      await prefs.setString(AppConfig.prefsDigStyleKey, style.storageValue),
    );
    digStyle = style;
    notifyListeners();
  });

  void _invalidateCloud() {
    _cloudRevision++;
    _cloudChanges.notifyListeners();
  }

  Future<void> _saveSettings(Future<void> Function() action) {
    final write = _settingsQueue.then((_) => action());
    _settingsQueue = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> _writeKey(String value) async {
    await _secrets
        .write(AppConfig.secureApiKeyKey, value)
        .timeout(const Duration(seconds: 6));
    if (await _readKey() != value) {
      throw const StoreFailure('APIキーを保存先から読み戻せませんでした。');
    }
  }

  Future<String?> _readKey() => _secrets
      .read(AppConfig.secureApiKeyKey)
      .timeout(const Duration(seconds: 6));

  void _revokeCloud() {
    _consentRevision++;
    _remoteConsent = false;
    _invalidateCloud();
  }

  Future<void> saveApiKey(String key) {
    final value = key.trim();
    if (value.isEmpty) return deleteApiKey();
    if (value == _apiKey && keyStorageError == null) return Future.value();
    _revokeCloud();
    return _saveSettings(() async {
      try {
        final prefs = await _prefs();
        _checkWrite(
          await prefs.setBool(AppConfig.prefsRemoteConsentKey, false),
        );
        await _writeKey(value);
        _apiKey = value;
        keyStorageError = null;
        try {
          await prefs.remove(AppConfig.prefsApiKeyKey);
        } catch (_) {
          // 旧保存先の削除失敗は非致命的（SecureStorage 側の保存は完了済み）。
        }
      } catch (_) {
        keyStorageError = 'APIキーの保存を確認できませんでした。';
        throw StoreFailure(keyStorageError!);
      } finally {
        notifyListeners();
      }
    });
  }

  Future<void> deleteApiKey() {
    _revokeCloud();
    return _saveSettings(() async {
      try {
        final prefs = await _prefs();
        _checkWrite(
          await prefs.setBool(AppConfig.prefsRemoteConsentKey, false),
        );
        _checkWrite(await prefs.remove(AppConfig.prefsApiKeyKey));
        await _secrets
            .delete(AppConfig.secureApiKeyKey)
            .timeout(const Duration(seconds: 6));
        if (await _readKey() != null) {
          throw const StoreFailure('削除後もキーが残っています。');
        }
        _apiKey = '';
        keyStorageError = null;
      } catch (_) {
        keyStorageError = 'APIキーの削除を確認できませんでした。';
        throw StoreFailure(keyStorageError!);
      } finally {
        notifyListeners();
      }
    });
  }

  Future<void> saveRemoteConsent(bool consent) {
    if (!consent) _revokeCloud();
    final revision = ++_consentRevision;
    return _saveSettings(() async {
      if (consent && (!hasRemoteKey || keyStorageError != null)) {
        throw const StoreFailure('先にAPIキーを保存してください。');
      }
      final prefs = await _prefs();
      _checkWrite(
        await prefs.setBool(AppConfig.prefsRemoteConsentKey, consent),
      );
      if (_consentRevision == revision) {
        _remoteConsent = consent;
        notifyListeners();
      }
    });
  }

  Future<void> saveModel(String value) {
    final next = AppConfig.geminiModel(value);
    if (!AppConfig.validGeminiModel(next)) {
      return Future.error(const StoreFailure('モデル名の形式を確認してください。'));
    }
    return _saveSettings(() async {
      final prefs = await _prefs();
      _checkWrite(await prefs.setString(AppConfig.prefsModelKey, next));
      if (_model != next) _invalidateCloud();
      _model = next;
      notifyListeners();
    });
  }

  bool _isForegroundLifecycle() {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  GeminiBackend? _remote() {
    if (!remoteConsent || !hasRemoteKey || keyStorageError != null) return null;
    final grant = _cloudRevision;
    return GeminiBackend(
      apiKey: _apiKey,
      model: _model,
      consentChanges: _cloudChanges,
      maySend: () =>
          remoteConsent && _cloudRevision == grant && _isForegroundLifecycle(),
    );
  }

  OnDeviceBackend onDeviceBackend({void Function(double?)? onDownloadProgress}) =>
      OnDeviceBackend(
        onDownloadProgress: onDownloadProgress,
        readCachedStatus: () => cachedOnDeviceStatus,
        writeCachedStatus: updateOnDeviceStatusCache,
        clearCachedStatus: clearOnDeviceStatusCache,
      );

  /// 現在の設定でバックエンドを組む。
  /// 優先順は オンデバイス → Gemini（キー＋同意がある場合）→ 定型。
  ResilientBackend backend() => ResilientBackend(
    null,
    onDevice: onDeviceBackend(),
    remoteFactory: _remote,
    chatGptFactory: () {
      final connection = chatGpt;
      if (connection == null || !connection.canUsePlan || !connection.consent) {
        return null;
      }
      return ChatGptBackend(
        ChatGptResponses(connection, isForeground: _isForegroundLifecycle),
      );
    },
  );

  @override
  void dispose() {
    _invalidateCloud();
    _cloudChanges.dispose();
    chatGpt?.dispose();
    super.dispose();
  }
}
