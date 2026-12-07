/// アプリ全体の定数。アプリ名・IDを変えるときはここだけ直す。
class AppConfig {
  static const String appName =
      'アイデアホリホリ'; // 2026-11-20 本人が確定（旧称ホリホリ）。IDは引き継ぎのため horihori のまま
  static const bool _chatGptOssEnabled = bool.fromEnvironment(
    'HORIHORI_CHATGPT_OSS',
  );
  static const String _chatGptPrivacyUrl = String.fromEnvironment(
    'HORIHORI_CHATGPT_PRIVACY_URL',
  );
  static Uri? get chatGptPrivacyUrl {
    if (!_chatGptOssEnabled) return null;
    final url = Uri.tryParse(_chatGptPrivacyUrl);
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty) {
      return null;
    }
    return url;
  }

  static const String appId = 'com.taigashinohara.horihori';

  /// Gemini の既定モデル。設定で差し替え可能な定数として一元管理。
  static const String defaultGeminiModel = 'gemini-3.5-flash-lite';
  static const String geminiEndpoint =
      'https://generativelanguage.googleapis.com/v1beta/models';

  static String geminiModel(String? value) {
    var id = value?.trim() ?? '';
    if (id.startsWith('models/')) id = id.substring('models/'.length);
    const retired = {
      'gemini-2.0-flash',
      'gemini-2.0-flash-001',
      'gemini-2.0-flash-lite',
      'gemini-2.0-flash-lite-001',
    };
    return id.isEmpty || retired.contains(id) ? defaultGeminiModel : id;
  }

  static bool validGeminiModel(String model) =>
      RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,99}$').hasMatch(model);

  /// 1セッションの質問数に上限は設けない（v0.6.7）。
  /// まとめられる最低数だけ session_logic の minAnswersToSummarize で管理する。

  // SharedPreferences keys
  static const String prefsIdeasKey = 'ideas_v1';
  static const String prefsIdeasBackupKey = 'ideas_v1_backup';
  static const String prefsIdeasRecoveryPendingKey =
      'ideas_recovery_pending_v1';
  static const String prefsOnDeviceStatusKey = 'on_device_status_v1';
  static const String prefsApiKeyKey = 'gemini_api_key';
  static const String secureApiKeyKey = 'gemini_api_key_secure';
  static const String prefsRemoteConsentKey = 'gemini_remote_consent_v1';
  static const String prefsModelKey = 'gemini_model';
  static const String prefsKeyGuideShownKey = 'key_guide_shown_v1';

  /// 掘り方スタイル（友達／上司）の保存キー（v0.2 項目1）。
  static const String prefsDigStyleKey = 'dig_style_v1';
}
