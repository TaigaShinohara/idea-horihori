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

/// 退避データから一覧へ戻した結果。
class IdeaRestoreOutcome {
  final int addedIdeas;
  final int addedPieces;
  final int skippedPieces;

  const IdeaRestoreOutcome({
    required this.addedIdeas,
    required this.addedPieces,
    required this.skippedPieces,
  });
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

  /// 退避した原文から戻すまで、復旧の案内を消さない。
  bool recoveryPending = false;
  bool _ideasWritable = true;
  bool get ideasWritable => _ideasWritable;
  bool _onDeviceStatusPersisted = false;
  Future<void> _onDeviceStatusWrite = Future<void>.value();
  OnDeviceCheck? _cachedOnDeviceStatus;
  DateTime? _cachedOnDeviceStatusAt;
  OnDeviceCheck? get cachedOnDeviceStatus {
    final cached = _cachedOnDeviceStatus;
    final at = _cachedOnDeviceStatusAt;
    if (cached == null || at == null) return null;
    final persistedSkip =
        _onDeviceStatusPersisted &&
        (cached.status == OnDeviceStatus.unavailable ||
            cached.status == OnDeviceStatus.needsDownload);
    final ttl = persistedSkip
        ? onDeviceUnavailablePersistTtl
        : cached.status == OnDeviceStatus.available
        ? onDeviceAvailableCacheTtl
        : onDeviceCacheTtl;
    if (_now().difference(at) >= ttl) {
      return null;
    }
    return cached;
  }

  /// 使えない、または未ダウンロードの端末記憶を次の起動まで残す期間。
  static const Duration onDeviceUnavailablePersistTtl = Duration(days: 30);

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
    _loadPersistedOnDeviceStatus(prefs);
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

  static const _recoveryNotice =
      '読み込めないアイデアデータを端末内に退避しました。戻すまでこの案内は残ります。';

  Future<void> _loadIdeas(SharedPreferences prefs) async {
    ideas = [];
    ideasRecoveryNotice = null;
    await _markRestoredBackupsUsed(prefs);
    recoveryPending =
        prefs.getBool(AppConfig.prefsIdeasRecoveryPendingKey) == true;
    _ideasWritable = true;
    final raw = prefs.get(AppConfig.prefsIdeasKey);
    if (raw == null || raw == '') {
      if (recoveryPending) ideasRecoveryNotice = _recoveryNotice;
      return;
    }
    final decoded = raw is String
        ? decodeIdeaListJson(raw)
        : const IdeaListDecode(ideas: [], skipped: 1, readable: false);
    ideas = List<Idea>.of(decoded.ideas);
    if (decoded.skipped == 0) {
      if (recoveryPending) ideasRecoveryNotice = _recoveryNotice;
      return;
    }
    try {
      final original = raw is String ? raw : jsonEncode(raw);
      final saved = _backupKeys(prefs)
          .where((key) => prefs.get(key) == original)
          .toList();
      if (saved.isNotEmpty) {
        // 同じ原文がまた現れたら、もう一度戻せるようにする。
        final used = _usedBackupKeys(prefs);
        if (saved.any(used.contains)) {
          _checkWrite(
            await prefs.setStringList(
              _usedBackupsKey,
              used.difference(saved.toSet()).toList(),
            ),
          );
        }
      } else {
        final key = prefs.get(AppConfig.prefsIdeasBackupKey) == null
            ? AppConfig.prefsIdeasBackupKey
            : '${AppConfig.prefsIdeasBackupKey}_${DateTime.now().microsecondsSinceEpoch}';
        _checkWrite(await prefs.setString(key, original));
      }
      recoveryPending = true;
      _checkWrite(
        await prefs.setBool(AppConfig.prefsIdeasRecoveryPendingKey, true),
      );
      ideasRecoveryNotice = _recoveryNotice;
    } catch (_) {
      _ideasWritable = false;
      ideasRecoveryNotice = '元データを保護するため、現在は変更を保存できません。';
    }
  }

  /// 一覧へ戻し終えた退避キー。原文は残すが、次の復元には混ぜない。
  static const _usedBackupsKey = 'ideas_backup_used_v1';

  /// 古い順。接尾辞の無いキーが最初の退避。
  static List<String> _backupKeys(SharedPreferences prefs) =>
      prefs
          .getKeys()
          .where(
            (key) =>
                key == AppConfig.prefsIdeasBackupKey ||
                key.startsWith('${AppConfig.prefsIdeasBackupKey}_'),
          )
          .toList()
        ..sort();

  static Set<String> _usedBackupKeys(SharedPreferences prefs) =>
      switch (prefs.get(_usedBackupsKey)) {
        final List<Object?> keys => keys.whereType<String>().toSet(),
        _ => <String>{},
      };

  /// 以前の版で戻し終えた端末は記録が無いので、一度だけ使用済みにする。
  Future<void> _markRestoredBackupsUsed(SharedPreferences prefs) async {
    if (prefs.containsKey(_usedBackupsKey) ||
        prefs.get(AppConfig.prefsIdeasRecoveryPendingKey) != false) {
      return;
    }
    try {
      await prefs.setStringList(_usedBackupsKey, _backupKeys(prefs));
    } catch (_) {
      // 次の読み込みでもう一度試す。
    }
  }

  /// まだ戻していない退避を新しい順に読む。
  List<({String key, String raw, IdeaListDecode decoded})> _unusedBackups(
    SharedPreferences prefs,
  ) {
    final used = _usedBackupKeys(prefs);
    return [
      for (final key in _backupKeys(prefs).reversed)
        if (!used.contains(key))
          if (prefs.get(key) case final String raw)
            (key: key, raw: raw, decoded: decodeIdeaListJson(raw)),
    ];
  }

  /// 退避した原文（新しい順）と、一覧へ戻せる内容があるか。
  Future<({String text, bool restorable})> exportIdeasBackup() =>
      _changeIdeas(() async {
        final backups = _unusedBackups(await _prefs());
        if (backups.isEmpty) {
          throw const StoreFailure('退避したデータが見つかりません。今の一覧はそのままです。');
        }
        return (
          text: backups.map((backup) => backup.raw).join('\n\n'),
          restorable: backups.any((backup) => backup.decoded.readable),
        );
      });

  /// 戻せない原文を書き出したあとで案内を閉じる。原文は端末に残す。
  Future<void> closeUnreadableRecovery() => _changeIdeas(() async {
    final prefs = await _prefs();
    final backups = _unusedBackups(prefs);
    if (backups.any((backup) => backup.decoded.readable)) {
      throw const StoreFailure('戻せる内容があります。先に「戻す」を試してください。');
    }
    // 壊れた保存値を今の一覧で置き換え、次の起動で同じ案内を出さない。
    await _saveIdeas();
    _checkWrite(
      await prefs.setStringList(_usedBackupsKey, [
        ..._usedBackupKeys(prefs),
        ...backups.map((backup) => backup.key),
      ]),
    );
    _checkWrite(
      await prefs.setBool(AppConfig.prefsIdeasRecoveryPendingKey, false),
    );
    recoveryPending = false;
    ideasRecoveryNotice = null;
    notifyListeners();
  });

  /// 退避した原文から、読めるアイデア・回答・企画メモだけを今の一覧へ足す。
  /// 今あるデータと退避した原文は消さない。読めない原文なら案内も残す。
  /// 同じ項目は、今の一覧、新しい退避、古い退避の順に優先する。
  Future<IdeaRestoreOutcome> restoreIdeasFromBackup() => _changeIdeas(() async {
    if (!_ideasWritable) {
      throw StoreFailure(ideasRecoveryNotice ?? '現在は変更を保存できません。');
    }
    final prefs = await _prefs();
    if (_backupKeys(prefs).isEmpty) {
      throw const StoreFailure(
        '退避したデータが見つかりません。今の一覧はそのままです。',
      );
    }
    final backups = _unusedBackups(prefs);
    final readable = backups.where((backup) => backup.decoded.readable);
    if (backups.isNotEmpty && readable.isEmpty) {
      throw const StoreFailure(
        '退避したデータを読めませんでした。元の退避はそのまま残しています。',
      );
    }
    final beforeIds = ideas.map((idea) => idea.id).toSet();
    final snapshot = ideas.map((idea) => Idea.fromJson(idea.toJson())).toList();
    var addedIdeas = 0;
    var addedPieces = 0;
    var skipped = 0;
    for (final backup in backups) {
      skipped += backup.decoded.skipped;
      for (final incoming in backup.decoded.ideas) {
        final existed = beforeIds.contains(incoming.id);
        addedPieces += _mergeRecoveredIdea(incoming);
        if (!existed) {
          addedIdeas++;
          beforeIds.add(incoming.id);
        }
      }
    }
    try {
      await _saveIdeas();
    } catch (_) {
      ideas
        ..clear()
        ..addAll(snapshot);
      rethrow;
    }
    // ここからは一覧への保存が済んでいる。記録に失敗しても戻した結果を返し、
    // 案内は残して次の操作でやり直せるようにする。
    try {
      _checkWrite(
        await prefs.setStringList(_usedBackupsKey, [
          ..._usedBackupKeys(prefs),
          ...readable.map((backup) => backup.key),
        ]),
      );
      // 読めない原文が残るときは、書き出せるように案内を残す。
      if (backups.every((backup) => backup.decoded.readable)) {
        _checkWrite(
          await prefs.setBool(AppConfig.prefsIdeasRecoveryPendingKey, false),
        );
        recoveryPending = false;
        ideasRecoveryNotice = null;
      }
    } catch (_) {}
    notifyListeners();
    return IdeaRestoreOutcome(
      addedIdeas: addedIdeas,
      addedPieces: addedPieces,
      skippedPieces: skipped,
    );
  });

  int _mergeRecoveredIdea(Idea incoming) {
    final index = ideas.indexWhere((idea) => idea.id == incoming.id);
    if (index < 0) {
      ideas.add(incoming);
      return incoming.sessions.length + incoming.memos.length + 1;
    }
    final current = ideas[index];
    var added = 0;
    if (current.title.trim().isEmpty && incoming.title.trim().isNotEmpty) {
      current.title = incoming.title;
      added++;
    }
    if (current.note.trim().isEmpty && incoming.note.trim().isNotEmpty) {
      current.note = incoming.note;
      added++;
    }
    if (current.conceptSet == null && incoming.conceptSet != null) {
      current.conceptSet = incoming.conceptSet;
      added++;
    }
    for (final session in incoming.sessions) {
      final at = current.sessions.indexWhere((s) => s.id == session.id);
      if (at < 0) {
        _insertByTime(current.sessions, session, (s) => s.startedAt);
        added++;
        continue;
      }
      added += _mergeRecoveredSession(current.sessions[at], session);
    }
    // 重複の判定は、この退避を足す前の一覧に対して行う。
    final known = List<PlanMemo>.of(current.memos);
    for (final memo in incoming.memos) {
      final duplicate = known.any(
        (currentMemo) =>
            currentMemo.version == memo.version &&
            (memo.createdAtUnknown || currentMemo.createdAt == memo.createdAt) &&
            currentMemo.what == memo.what &&
            currentMemo.who == memo.who &&
            currentMemo.why == memo.why &&
            currentMemo.how == memo.how &&
            currentMemo.nextStep == memo.nextStep,
      );
      if (duplicate) continue;
      _insertByTime(current.memos, memo, (m) => m.createdAt);
      added++;
    }
    return added;
  }

  /// 画面は末尾を最新として扱うので、古い退避の内容は時刻の位置へ入れる。
  static void _insertByTime<T>(
    List<T> list,
    T item,
    DateTime Function(T) time,
  ) {
    final at = list.indexWhere((other) => time(other).isAfter(time(item)));
    list.insert(at < 0 ? list.length : at, item);
  }

  int _mergeRecoveredSession(DigSession existing, DigSession incoming) {
    var added = 0;
    // 下書きがある深掘りは今の回答に対して作られているので、回答を足さない。
    if (existing.reviewDraft == null) {
      // 同じ質問への別の回答は、先にある新しい方を残す。
      final known = List<QaEntry>.of(existing.answers);
      for (final answer in incoming.answers) {
        final duplicate = known.any(
          (other) =>
              other.questionId == answer.questionId &&
              other.question == answer.question,
        );
        if (duplicate) continue;
        existing.answers.add(answer);
        added++;
      }
    }
    // 退避より先へ進んだ深掘りには、当時の質問や下書きを戻さない。
    final behind = existing.answers.any(
      (answer) => !incoming.answers.any(
        (other) =>
            other.questionId == answer.questionId &&
            other.question == answer.question &&
            other.answer == answer.answer,
      ),
    );
    if (!existing.finished && !behind) {
      final pending = incoming.pendingQuestion;
      if (existing.pendingQuestion == null &&
          pending != null &&
          !existing.hasAnswered(pending)) {
        existing.pendingQuestion = pending;
        added++;
      }
      final draft = incoming.reviewDraft;
      if (existing.reviewDraft == null &&
          draft != null &&
          existing.draftFits(draft)) {
        existing.reviewDraft = draft;
        existing.reviewOpen = incoming.reviewOpen;
        added++;
      }
    }
    existing.dropStaleState();
    return added;
  }

  /// 完全に削除するアイデアを、すべての退避からも取り除く。
  /// JSONとして読めない原文は中を特定できないので、そのまま残る。
  Future<void> _purgeFromBackups(String ideaId) async {
    final prefs = await _prefs();
    for (final key in _backupKeys(prefs)) {
      final raw = prefs.get(key);
      if (raw is! String) continue;
      Object? records;
      try {
        records = jsonDecode(raw);
      } on FormatException {
        continue;
      }
      if (records is! List) continue;
      final kept = records
          .where((record) => record is! Map || record['id'] != ideaId)
          .toList();
      if (kept.length == records.length) continue;
      // キーは退避の順番を表すので、空になっても残す。
      _checkWrite(await prefs.setString(key, jsonEncode(kept)));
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
      ideas.where((i) => !i.archived).toList()..sort(_byRecentActivity);

  List<Idea> get archivedIdeas =>
      ideas.where((i) => i.archived).toList()..sort(_byRecentActivity);

  static int _byRecentActivity(Idea a, Idea b) {
    final byActivity = ideaLastActivity(b).compareTo(ideaLastActivity(a));
    if (byActivity != 0) return byActivity;
    return b.createdAt.compareTo(a.createdAt);
  }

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
      catchCopy: edited.catchCopy.trim(),
      features: edited.features.trim(),
      scope: edited.scope.trim(),
      value: edited.value.trim(),
      experience: edited.experience.trim(),
      suggested: edited.suggested,
      reworded: edited.reworded,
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

  /// 取り消した生成が残した下書きだけを外す。別の版は触らない。
  Future<void> discardMemoDraft({
    required String ideaId,
    required String sessionId,
    required String revision,
  }) => _changeIdeas(() async {
    final (_, session) = _digSession(ideaId, sessionId);
    final draft = session.reviewDraft;
    if (session.finished || draft == null || draft.revision != revision) {
      return;
    }
    session.reviewDraft = null;
    session.reviewOpen = false;
    await _saveIdeas();
    notifyListeners();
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
    if (!loaded || loadError != null || !_ideasWritable) {
      throw const StoreFailure('現在は変更を保存できません。');
    }
    // 先に退避から消す。失敗したときは一覧に残り、もう一度削除できる。
    await _purgeFromBackups(idea.id);
    final removed = ideas.removeAt(index);
    try {
      await _saveIdeas();
    } catch (_) {
      ideas.insert(index, removed);
      rethrow;
    }
    notifyListeners();
  });

  /// 復旧の案内を閉じる。戻す操作が残っているあいだは閉じられない。
  bool dismissRecoveryNotice() {
    if (!_ideasWritable || ideasRecoveryNotice == null || recoveryPending) {
      return false;
    }
    ideasRecoveryNotice = null;
    notifyListeners();
    return true;
  }

  /// 端末AI診断結果のキャッシュを更新する。
  /// 使えない端末と未ダウンロードは、次の起動でも覚えている。
  void updateOnDeviceStatusCache(OnDeviceCheck status) {
    final changed =
        _cachedOnDeviceStatus?.status != status.status ||
        _cachedOnDeviceStatus?.message != status.message;
    _cachedOnDeviceStatus = status;
    _cachedOnDeviceStatusAt = _now();
    _onDeviceStatusPersisted = false;
    _onDeviceStatusWrite = _persistOnDeviceStatus(status);
    if (changed) notifyListeners();
  }

  /// 端末AIの記憶の書き込みが終わるまで待つ（テスト用）。
  Future<void> flushOnDeviceStatusCache() => _onDeviceStatusWrite;

  /// R-04: 端末AI診断結果のキャッシュをクリアする。
  void clearOnDeviceStatusCache() {
    final hadMemory =
        _cachedOnDeviceStatus != null || _cachedOnDeviceStatusAt != null;
    _cachedOnDeviceStatus = null;
    _cachedOnDeviceStatusAt = null;
    _onDeviceStatusPersisted = false;
    _onDeviceStatusWrite = _removePersistedOnDeviceStatus();
    if (hadMemory) notifyListeners();
  }

  void _loadPersistedOnDeviceStatus(SharedPreferences prefs) {
    final raw = prefs.getString(AppConfig.prefsOnDeviceStatusKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return;
      final name = json['status'];
      OnDeviceStatus? status;
      for (final candidate in OnDeviceStatus.values) {
        if (candidate.name == name) status = candidate;
      }
      if (status != OnDeviceStatus.unavailable &&
          status != OnDeviceStatus.needsDownload) {
        return;
      }
      final at = DateTime.tryParse(
        json['at'] is String ? json['at'] as String : '',
      );
      if (at == null) return;
      _cachedOnDeviceStatus = OnDeviceCheck(
        status!,
        json['message'] is String ? json['message'] as String : '',
      );
      _cachedOnDeviceStatusAt = at;
      _onDeviceStatusPersisted = true;
    } catch (_) {
      // 壊れた記憶は無視し、次回の診断に任せる。
    }
  }

  Future<void> _persistOnDeviceStatus(OnDeviceCheck status) async {
    try {
      final prefs = await _prefs();
      final keep =
          status.status == OnDeviceStatus.unavailable ||
          status.status == OnDeviceStatus.needsDownload;
      if (!keep) {
        await prefs.remove(AppConfig.prefsOnDeviceStatusKey);
        return;
      }
      final saved = jsonEncode({
        'status': status.status.name,
        'message': status.message,
        'at': (_cachedOnDeviceStatusAt ?? _now()).toIso8601String(),
      });
      await prefs.setString(AppConfig.prefsOnDeviceStatusKey, saved);
    } catch (_) {
      // 記憶できなくても、今回の起動中のキャッシュは残す。
    }
  }

  Future<void> _removePersistedOnDeviceStatus() async {
    try {
      final prefs = await _prefs();
      await prefs.remove(AppConfig.prefsOnDeviceStatusKey);
    } catch (_) {}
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
