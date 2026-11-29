import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};
  String? ignoreDeletionFor;


  @override
  Future<void> delete(String key) async {
    if (key != ignoreDeletionFor) values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('アーカイブ復元・削除', () {
    test('アーカイブすると visible から消え archived に出る', () async {
      final store = IdeaStore();
      await store.load();
      final idea = await store.addIdea('テストアイデア', '');
      expect(store.visibleIdeas.length, 1);
      expect(store.archivedIdeas, isEmpty);

      await store.archiveIdea(idea);
      expect(store.visibleIdeas, isEmpty);
      expect(store.archivedIdeas.length, 1);
      expect(store.archivedIdeas.first.id, idea.id);
    });

    test('戻すと一覧に再表示される（永続化も往復する）', () async {
      final store = IdeaStore();
      await store.load();
      final idea = await store.addIdea('戻したいアイデア', '');
      await store.archiveIdea(idea);
      await store.unarchiveIdea(idea);
      expect(store.visibleIdeas.length, 1);
      expect(store.archivedIdeas, isEmpty);

      // 再読み込みしても戻った状態が保たれる
      final reloaded = IdeaStore();
      await reloaded.load();
      expect(reloaded.visibleIdeas.length, 1);
      expect(reloaded.archivedIdeas, isEmpty);
    });

    test('アーカイブ状態も永続化される', () async {
      final store = IdeaStore();
      await store.load();
      final idea = await store.addIdea('しまうアイデア', '');
      await store.archiveIdea(idea);

      final reloaded = IdeaStore();
      await reloaded.load();
      expect(reloaded.visibleIdeas, isEmpty);
      expect(reloaded.archivedIdeas.length, 1);
    });

    test('完全に削除するとどこにも残らない', () async {
      final store = IdeaStore();
      await store.load();
      final a = await store.addIdea('消すアイデア', '');
      await store.addIdea('残すアイデア', '');
      await store.archiveIdea(a);
      await store.deleteIdea(a);
      expect(store.archivedIdeas, isEmpty);
      expect(store.visibleIdeas.length, 1);
      expect(store.ideas.length, 1);

      final reloaded = IdeaStore();
      await reloaded.load();
      expect(reloaded.ideas.length, 1);
      expect(reloaded.visibleIdeas.first.title, '残すアイデア');
    });
  });

  group('hasRemoteKey', () {
    test('キー未設定なら false、保存すると true', () async {
      final store = IdeaStore(secrets: FakeSecretStore());
      await store.load();
      expect(store.hasRemoteKey, isFalse);
      await store.saveApiKey('dummy-key');
      expect(store.hasRemoteKey, isTrue);
    });
    test('secure storageへ保存し旧SharedPreferences値を削除する', () async {
      final secrets = FakeSecretStore();
      SharedPreferences.setMockInitialValues({
        AppConfig.prefsApiKeyKey: 'legacy-key',
      });
      final store = IdeaStore(secrets: secrets);
      await store.load();
      expect(store.apiKey, 'legacy-key');
      expect(secrets.values[AppConfig.secureApiKeyKey], 'legacy-key');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.prefsApiKeyKey), isNull);

      await store.saveApiKey('new-key');
      expect(secrets.values[AppConfig.secureApiKeyKey], 'new-key');

      await store.deleteApiKey();
      expect(store.apiKey, isEmpty);
      expect(secrets.values[AppConfig.secureApiKeyKey], isNull);
    });
    test('リモート同意なしではbackendにGeminiを渡さない', () async {
      final secrets = FakeSecretStore();
      final store = IdeaStore(secrets: secrets);
      await store.load();
      await store.saveApiKey('dummy-key');
      expect(store.backend().remote, isNull);
      await store.saveRemoteConsent(true);
      expect(store.backend().remote, isNotNull);
    });
  });

  group('データ消失ガード', () {
    test('壊れたJSONはバックアップキーへ退避してから空で開始する', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.prefsIdeasKey: '{broken json',
      });
      final store = IdeaStore();
      await store.load();
      expect(store.ideas, isEmpty);
      expect(store.loaded, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.prefsIdeasBackupKey), '{broken json');

      // その後の保存で新しいデータが書け、退避した原文は残る
      await store.addIdea('新しいアイデア', '');
      expect(prefs.getString(AppConfig.prefsIdeasBackupKey), '{broken json');
      final reloaded = IdeaStore();
      await reloaded.load();
      expect(reloaded.visibleIdeas.length, 1);
    });

    test('正常なJSONは退避されない', () async {
      final store = IdeaStore();
      await store.load();
      await store.addIdea('普通のアイデア', '');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConfig.prefsIdeasBackupKey), isNull);
    });

    test('退避成功（ideasWritable == true）のときだけ復旧通知を閉じられる（R-06）', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.prefsIdeasKey: '{broken json',
      });
      final store = IdeaStore();
      await store.load();
      expect(store.ideasWritable, isTrue);
      expect(store.ideasRecoveryNotice, isNotNull);
      expect(store.dismissRecoveryNotice(), isTrue);
      expect(store.ideasRecoveryNotice, isNull);
      // 既に空なら false
      expect(store.dismissRecoveryNotice(), isFalse);
    });
  });

  group('端末AI状態キャッシュ（R-04）', () {
    test('updateOnDeviceStatusCache / clearOnDeviceStatusCache が動作する', () {
      final store = IdeaStore(secrets: FakeSecretStore());
      expect(store.cachedOnDeviceStatus, isNull);
      store.updateOnDeviceStatusCache(
        const OnDeviceCheck(OnDeviceStatus.unavailable, 'not supported'),
      );
      expect(store.cachedOnDeviceStatus?.status, OnDeviceStatus.unavailable);
      store.clearOnDeviceStatusCache();
      expect(store.cachedOnDeviceStatus, isNull);
    });
  });

  group('旧ChatGPT連携の終了', () {
    const legacyConsent = 'chatgpt_remote_consent_v1';
    const legacyKeys = [
      'chatgpt_access_token',
      'chatgpt_refresh_token',
      'chatgpt_id_token',
      'chatgpt_account_id',
      'chatgpt_expires_at',
    ];

    test('全ての旧キーと同意を消去し、企画メモとGeminiの設定を保持する', () async {
      final memo = PlanMemo(
        what: '旧版の企画メモ',
        who: '',
        why: '',
        how: '',
        nextStep: '',
        createdAt: DateTime(2026),
        version: 1,
        source: AnswerSource.chatGpt,
      );
      final idea = Idea(
        id: 'legacy-idea',
        title: '散歩',
        note: '保存済みの入力',
        createdAt: DateTime(2026),
        memos: [memo],
      );
      final snapshot = jsonEncode([idea.toJson()]);
      SharedPreferences.setMockInitialValues({
        legacyConsent: true,
        AppConfig.prefsRemoteConsentKey: true,
        AppConfig.prefsIdeasKey: snapshot,
      });
      final secrets = FakeSecretStore()
        ..values.addAll({
          for (final key in legacyKeys) key: 'old-fixture',
          AppConfig.secureApiKeyKey: 'gemini-fixture',
          'unrelated_key': 'unchanged',
        });
      final store = IdeaStore(secrets: secrets);
      await store.load();

      expect(store.loaded, isTrue);
      expect(store.legacyChatGptCleanupFailed, isFalse);
      expect(store.legacyChatGptNotice, contains('認証情報は残っていません'));
      expect(secrets.values, {
        AppConfig.secureApiKeyKey: 'gemini-fixture',
        'unrelated_key': 'unchanged',
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.containsKey(legacyConsent), isFalse);
      expect(prefs.getString(AppConfig.prefsIdeasKey), snapshot);
      expect(store.ideas.single.memos.single.source, AnswerSource.chatGpt);
      expect(store.ideas.single.memos.single.source?.label, 'ChatGPT');
      expect(store.remoteConsent, isTrue);
      expect(store.backend().isRemote, isTrue);

      final reloaded = IdeaStore(secrets: secrets);
      await reloaded.load();
      expect(reloaded.legacyChatGptNotice, isNull);
      expect(reloaded.ideas.single.memos.single.what, '旧版の企画メモ');
    });

    test('残ったキーを検知して再試行し、旧同意をGeminiに適用しない', () async {
      const stuckKey = 'chatgpt_refresh_token';
      SharedPreferences.setMockInitialValues({legacyConsent: true});
      final secrets = FakeSecretStore()
        ..ignoreDeletionFor = stuckKey
        ..values.addAll({
          for (final key in legacyKeys) key: 'old-fixture',
          AppConfig.secureApiKeyKey: 'gemini-fixture',
        });
      final store = IdeaStore(secrets: secrets);
      await store.load();

      expect(store.loaded, isTrue);
      expect(store.legacyChatGptCleanupFailed, isTrue);
      expect(store.legacyChatGptNotice, contains('削除を確認できませんでした'));
      expect(secrets.values.keys, unorderedEquals([stuckKey, AppConfig.secureApiKeyKey]));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(legacyConsent), isFalse);
      expect(store.backend().isRemote, isFalse);

      secrets.ignoreDeletionFor = null;
      await store.retryLegacyChatGptCleanup();
      expect(store.legacyChatGptCleanupFailed, isFalse);
      expect(store.legacyChatGptNotice, contains('認証情報は残っていません'));
      expect(secrets.values, {AppConfig.secureApiKeyKey: 'gemini-fixture'});
      expect(store.backend().isRemote, isFalse);
    });
  });
}
