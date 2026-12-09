import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai_backend.dart';
import '../app_config.dart';
import '../chatgpt_connection.dart';
import '../google_workspace.dart';
import '../models.dart';
import '../on_device_backend.dart';
import '../store.dart';
import '../widgets/glass.dart';

class SettingsScreen extends StatefulWidget {
  final IdeaStore store;

  /// v0.5.0: Google Workspace 連携（テストではフェイクを差し替える）。
  final GoogleWorkspaceService? googleService;

  const SettingsScreen({super.key, required this.store, this.googleService});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late final _key = TextEditingController(text: widget.store.apiKey);
  late final _model = TextEditingController(text: widget.store.model);
  late final OnDeviceBackend _nano = widget.store.onDeviceBackend(
    onDownloadProgress: _downloadProgress,
  );
  bool _obscure = true;
  bool _editing = false;
  bool _cleaningLegacyChatGpt = false;
  // クラウドAIカードの開閉。初回利用者には畳み、設定済み・保存エラー・同意ONなら
  // 状態が隠れないよう開く。親の子の増減で初期化されないよう State で持つ。
  late bool _cloudOpen =
      widget.store.hasRemoteKey ||
      widget.store.keyStorageError != null ||
      widget.store.remoteConsent;

  bool _checking = false;
  bool _preparingNano = false;
  bool _testingNano = false;
  double? _progress;
  int _nanoAttempt = 0;
  OnDeviceCheck? _diagnosis;
  DigQuestion? _sampleQuestion;
  GeminiBackend? _connection;
  String? _apiMessage;
  String? _modelMessage;
  String? _connectionMessage;
  String? _nanoMessage;

  // v0.5.0: Google Workspace 連携。
  late final GoogleWorkspaceService _google =
      widget.googleService ?? GoogleWorkspaceService();
  bool _gBusy = false;
  bool _gChecked = false;
  GoogleAccountInfo? _gAccount;
  String? _gMessage;

  bool get _iosGooglePreparing =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.iOS &&
      _google.config.iosClientId.isEmpty;

  Future<void> _refreshGoogleAccount() async {
    final account = await _google.currentAccount();
    if (!mounted) return;
    setState(() {
      _gAccount = account;
      _gChecked = true;
    });
  }

  Future<void> _googleSignIn() async {
    setState(() {
      _gBusy = true;
      _gMessage = null;
    });
    try {
      final account = await _google.signIn();
      if (!mounted) return;
      setState(() {
        _gAccount = account;
        _gChecked = true;
        _gMessage = 'サインインしました';
      });
    } on GoogleWorkspaceException catch (e) {
      if (!mounted) return;
      setState(() => _gMessage = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _gMessage = 'Google サインインに失敗しました。通信状態を確認して、もう一度お試しください。');
    } finally {
      if (mounted) setState(() => _gBusy = false);
    }
  }

  Future<void> _googleSignOut() async {
    setState(() => _gBusy = true);
    try {
      await _google.signOut();
    } catch (_) {
      // サインアウト失敗でも表示は未サインイン側へ倒す。
    }
    if (!mounted) return;
    setState(() {
      _gBusy = false;
      _gAccount = null;
      _gChecked = true;
      _gMessage = 'サインアウトしました';
    });
  }

  Future<void> _retryLegacyChatGptCleanup() async {
    setState(() => _cleaningLegacyChatGpt = true);
    try {
      await widget.store.retryLegacyChatGptCleanup();
    } finally {
      if (mounted) setState(() => _cleaningLegacyChatGpt = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final cached = widget.store.cachedOnDeviceStatus;
    if (cached != null) {
      _diagnosis = cached;
    } else {
      _runDiagnosis(auto: true);
    }
    // 未設定ビルドではプラグインに触れない（currentAccount が即 null を返す）。
    if (_google.isConfigured) {
      _refreshGoogleAccount();
    } else {
      _gChecked = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      var changed = false;
      if (!_obscure) {
        _obscure = true;
        changed = true;
      }
      if (_connection != null) {
        _connection?.dispose();
        _connection = null;
        _connectionMessage = 'バックグラウンドへ移動したため接続確認を中断しました。';
        changed = true;
      }
      if (_testingNano) {
        _nanoAttempt++;
        _nano.cancelPending();
        _testingNano = false;
        _nanoMessage = 'バックグラウンドへ移動したためテストを中断しました。';
        changed = true;
      }
      if (changed && mounted) setState(() {});
    }
  }

  Future<void> _edit(
    Future<void> Function() change,
    String Function() success,
  ) async {
    if (_editing) return;
    setState(() {
      _editing = true;
      _apiMessage = null;
    });
    try {
      await change();
      if (mounted) setState(() => _apiMessage = success());
    } on StoreFailure catch (failure) {
      if (mounted) setState(() => _apiMessage = failure.message);
    } catch (_) {
      if (mounted) setState(() => _apiMessage = '設定を保存できませんでした。');
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _save() async {
    final trimmedKey = _key.text.trim();
    final keyChanged = trimmedKey != widget.store.apiKey;
    await _edit(
      () async {
        final model = AppConfig.geminiModel(_model.text);
        if (!AppConfig.validGeminiModel(model)) {
          throw const StoreFailure('モデル名の形式を確認してください。');
        }
        if (keyChanged) {
          await widget.store.saveApiKey(_key.text);
        }
        await widget.store.saveModel(model);
        if (mounted) {
          _model.text = widget.store.model;
          _key.text = widget.store.apiKey;
        }
      },
      () => widget.store.hasRemoteKey && !widget.store.remoteConsent
          ? '設定を保存しました。クラウドAIを使うには下のスイッチをONにしてください。'
          : '設定を保存しました。',
    );
  }

  Future<void> _saveModel() async {
    if (_editing) return;
    setState(() {
      _editing = true;
      _modelMessage = null;
    });
    try {
      final model = AppConfig.geminiModel(_model.text);
      if (!AppConfig.validGeminiModel(model)) {
        throw const StoreFailure('モデル名の形式を確認してください。');
      }
      await widget.store.saveModel(model);
      if (mounted) {
        _model.text = widget.store.model;
        setState(() => _modelMessage = 'モデル名を保存しました。');
      }
    } on StoreFailure catch (failure) {
      if (mounted) setState(() => _modelMessage = failure.message);
    } catch (_) {
      if (mounted) setState(() => _modelMessage = 'モデル名を保存できませんでした。');
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _deleteKey() => _edit(() async {
    await widget.store.deleteApiKey();
    if (mounted) _key.clear();
  }, () => 'APIキーを削除しました。');

  Future<void> _verifyConnection() async {
    if (_connection != null || _editing) return;
    final connection = GeminiBackend(apiKey: _key.text, model: _model.text);
    setState(() {
      _connection = connection;
      _connectionMessage = null;
    });
    try {
      await connection.verifyConnection();
      if (mounted && identical(_connection, connection)) {
        setState(() => _connectionMessage = 'キーとモデルへのアクセスを確認できました。');
      }
    } on GeminiFailure catch (failure) {
      if (mounted && identical(_connection, connection)) {
        setState(() => _connectionMessage = failure.message);
      }
    } catch (_) {
      if (mounted && identical(_connection, connection)) {
        setState(() => _connectionMessage = '接続を確認できませんでした。');
      }
    } finally {
      connection.dispose();
      if (mounted && identical(_connection, connection)) {
        setState(() => _connection = null);
      }
    }
  }

  Future<void> _runDiagnosis({bool auto = false}) async {
    final attempt = ++_nanoAttempt;
    setState(() {
      _checking = true;
      if (!auto) {
        _sampleQuestion = null;
        _nanoMessage = null;
      }
    });
    try {
      final result = await _nano.diagnose();
      if (!mounted || attempt != _nanoAttempt) return;
      setState(() => _diagnosis = result);
    } catch (_) {
      if (mounted && attempt == _nanoAttempt) {
        setState(() {
          _diagnosis = const OnDeviceCheck(OnDeviceStatus.checkFailed);
        });
      }
    } finally {
      if (mounted && attempt == _nanoAttempt) {
        setState(() => _checking = false);
      }
    }
  }

  void _downloadProgress(double? value) {
    if (mounted && (_preparingNano || _testingNano)) {
      setState(() => _progress = value);
    }
  }

  Future<void> _prepareNano() async {
    final attempt = ++_nanoAttempt;
    setState(() {
      _preparingNano = true;
      _nanoMessage = null;
      _progress = null;
    });
    try {
      final result = await _nano.prepareModel();
      if (!mounted || attempt != _nanoAttempt) return;
      setState(() {
        _diagnosis = result;
        _nanoMessage = result.status == OnDeviceStatus.available
            ? '端末AIの準備が完了しました。'
            : null;
      });
    } on OnDeviceException catch (error) {
      if (mounted && attempt == _nanoAttempt) {
        setState(() => _nanoMessage = 'モデルの準備ができませんでした。${error.message}');
      }
    } on AiCancelled {
      // 画面を閉じた場合やユーザー中止時。
    } finally {
      if (mounted && attempt == _nanoAttempt) {
        setState(() => _preparingNano = false);
      }
    }
  }

  Future<void> _verifyNano() async {
    final attempt = ++_nanoAttempt;
    setState(() {
      _testingNano = true;
      _sampleQuestion = null;
      _nanoMessage = null;
      _progress = null;
    });
    try {
      final question = await _nano.verifyGeneration();
      if (!mounted || attempt != _nanoAttempt) return;
      setState(() {
        _diagnosis = const OnDeviceCheck(OnDeviceStatus.available);
        _sampleQuestion = question;
      });
    } on OnDeviceException catch (error) {
      if (mounted && attempt == _nanoAttempt) {
        setState(
          () => _nanoMessage = '$onDeviceModelNameで生成できませんでした。${error.message}',
        );
      }
    } on AiCancelled {
      // 画面を閉じた場合もキャンセルする。
    } finally {
      if (mounted && attempt == _nanoAttempt) {
        setState(() => _testingNano = false);
      }
    }
  }

  void _cancelNano() {
    _nanoAttempt++;
    _nano.cancelPending();
    setState(() {
      _preparingNano = false;
      _testingNano = false;
      _nanoMessage = '端末AIの処理を中止しました。';
    });
  }

  String get _diagnosisSummary => switch (_diagnosis?.status) {
    OnDeviceStatus.available => '利用できます（オフラインで動作します）',
    OnDeviceStatus.needsDownload => 'モデルの準備が必要です。',
    OnDeviceStatus.unavailable => 'この端末では利用できません。',
    OnDeviceStatus.checkFailed =>
      '$onDeviceServiceNameの状態を確認できませんでした（使えないと確定ではありません）。下の「質問を試す」で、実際に生成できるか確かめられます。',
    null => _checking ? '対応状況を確認しています…' : '未確認',
  };

  String _currentAiSummary() {
    if (_diagnosis?.status == OnDeviceStatus.available) {
      return '現在：端末AIが利用できます';
    }
    if (widget.store.chatGpt?.consent == true) {
      return '現在：ChatGPTプランが利用できます';
    }
    if (widget.store.hasRemoteKey && widget.store.remoteConsent) {
      return '現在：Gemini APIが利用できます';
    }
    return '現在：定型モード（設定なしでも使えます）';
  }

  /// 要約の直下に出す「次にすること」。優先順は [_currentAiSummary] と揃える。
  /// 診断中・設定済みで促す必要がないときは null。
  String? _nextStepHint() {
    final status = _diagnosis?.status;
    if (status == OnDeviceStatus.available) return '設定は不要です。';
    if (widget.store.chatGpt?.consent == true) return null;
    if (widget.store.hasRemoteKey && widget.store.remoteConsent) return null;
    return switch (status) {
      OnDeviceStatus.needsDownload => '下の「モデルを準備する」で端末AIを使えます。',
      OnDeviceStatus.checkFailed => '下の「質問を試す」で、端末AIが動くか確かめられます。',
      OnDeviceStatus.unavailable ||
      null when !_checking => 'AIなしでも使えます。クラウドAIを設定すると、より自然な質問になります（任意）。',
      _ => null,
    };
  }

  /// クラウドAIカードの見出しに出す状態語（文字で示す）。
  String get _cloudStatus {
    if (widget.store.keyStorageError != null) return '保存エラー';
    final hasKey = widget.store.hasRemoteKey;
    final consent = widget.store.remoteConsent;
    if (hasKey && consent) return '端末AIが使えないときに使います';
    if (hasKey) return 'キー保存済み・送信オフ';
    if (consent) return '要確認：送信がONでキーがありません';
    return '任意・未設定';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.chatGpt?.cancelSignIn();
    _connection?.dispose();
    _nano.cancelPending();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  Widget _aiSummaryBlock(Color muted) {
    final hint = _nextStepHint();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _currentAiSummary(),
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
        ),
        if (hint != null) ...[
          const SizedBox(height: 2),
          Text(hint, style: TextStyle(fontSize: 13, color: muted, height: 1.5)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final apiBusy = _editing || _connection != null;
    final nanoBusy = _checking || _preparingNano || _testingNano;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final accentText = accentTextColor(context);
    final canToggleConsent =
        widget.store.hasRemoteKey || widget.store.remoteConsent;
    return PopScope(
      canPop: !(_editing || _preparingNano),
      child: GlassBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('設定'),
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          body: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => FocusScope.of(context).unfocus(),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                24 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                GlassCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.auto_awesome,
                          size: 18,
                          color: accentText,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: widget.store.chatGpt == null
                            ? _aiSummaryBlock(muted)
                            : ListenableBuilder(
                                listenable: widget.store.chatGpt!,
                                builder: (_, _) => _aiSummaryBlock(muted),
                              ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (widget.store.legacyChatGptNotice case final notice?) ...[
                  GlassCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(notice, style: const TextStyle(height: 1.5)),
                        if (widget.store.legacyChatGptCleanupFailed)
                          TextButton(
                            onPressed: _cleaningLegacyChatGpt
                                ? null
                                : _retryLegacyChatGptCleanup,
                            child: Text(
                              _cleaningLegacyChatGpt
                                  ? '削除を確認中…'
                                  : '認証情報の削除を再試行',
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                // 1. 端末AI（通常面は状態1行＋未取得時は「モデルを準備する」＋確認失敗時は「質問を試す」）
                GlassCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '端末AI',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              _diagnosisSummary,
                              style: const TextStyle(fontSize: 14, height: 1.5),
                            ),
                          ),
                          // 診断の表示と再確認はこのカードが正本（詳細タイルと
                          // 二重表示しない）。再確認はアイコンだけの小さな導線。
                          IconButton(
                            tooltip: '状態を再確認',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.refresh, size: 20),
                            onPressed: nanoBusy ? null : () => _runDiagnosis(),
                          ),
                        ],
                      ),
                      // 利用できるときは要約の一文で足りる。端末側の英語の
                      // 状態文（"... are ready." 等）はそのまま出さない。
                      if (_diagnosis != null &&
                          _diagnosis!.status != OnDeviceStatus.available &&
                          _diagnosis!.message.isNotEmpty) ...[
                        Text(
                          _diagnosis!.message,
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                      ],
                      if (_preparingNano) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(value: _progress),
                        const SizedBox(height: 8),
                        Text(
                          _progress == null
                              ? 'モデルを準備しています…'
                              : 'モデル取得中 ${(_progress! * 100).round()}%',
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _cancelNano,
                            child: const Text('中止する'),
                          ),
                        ),
                      ] else if (_testingNano) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(value: _progress),
                        const SizedBox(height: 8),
                        Text(
                          _progress == null
                              ? 'モデルの準備状況を確認し、サンプル質問を生成しています。'
                              : 'モデル取得中 ${(_progress! * 100).round()}%',
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _cancelNano,
                            child: const Text('中止する'),
                          ),
                        ),
                      ] else if (_diagnosis?.status ==
                          OnDeviceStatus.needsDownload) ...[
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            backgroundColor: accentTonalFill(context),
                            foregroundColor: accentText,
                          ),
                          onPressed: nanoBusy ? null : _prepareNano,
                          child: const Text('モデルを準備する'),
                        ),
                      ] else if (_diagnosis?.status ==
                          OnDeviceStatus.checkFailed) ...[
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            backgroundColor: accentTonalFill(context),
                            foregroundColor: accentText,
                          ),
                          onPressed: nanoBusy ? null : _verifyNano,
                          child: const Text('質問を試す'),
                        ),
                      ] else if (_diagnosis != null) ...[
                        // 診断・テストの正本はこのカード（詳細タイルと二重表示しない）。
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: nanoBusy ? null : _verifyNano,
                            child: const Text('質問を試す'),
                          ),
                        ),
                      ],
                      if (_nanoMessage case final message?) ...[
                        const SizedBox(height: 8),
                        Text(
                          message,
                          style: TextStyle(
                            fontSize: 13,
                            color: muted,
                            height: 1.5,
                          ),
                        ),
                      ],
                      if (_sampleQuestion case final question?) ...[
                        const SizedBox(height: 10),
                        Text(
                          '$onDeviceModelNameで生成できました',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(question.text),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (widget.store.chatGpt case final connection?) ...[
                  _ChatGptSettings(
                    connection: connection,
                    privacyUrl: AppConfig.chatGptPrivacyUrl!,
                  ),
                  const SizedBox(height: 16),
                ],
                // 2. クラウドAI（キー入力＋取得先1行 → 保存 → クラウド送信スイッチ＋必須開示2要素）
                GlassCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: Material(
                      type: MaterialType.transparency,
                      child: ExpansionTile(
                        key: const ValueKey('cloud-ai-tile'),
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(bottom: 12),
                        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                        initiallyExpanded: _cloudOpen,
                        onExpansionChanged: (open) => _cloudOpen = open,
                        title: const Text(
                          'クラウドAI（Gemini API）',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          _cloudStatus,
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                        children: [
                          const SizedBox(height: 4),
                          TextField(
                            controller: _key,
                            enabled: !apiBusy,
                            obscureText: _obscure,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) {
                              if (!apiBusy) _save();
                            },
                            decoration: glassInputDecoration(
                              context,
                              labelText: 'APIキー',
                              suffixIcon: IconButton(
                                tooltip: _obscure ? 'APIキーを表示' : 'APIキーを隠す',
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: kButtonFill,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                            ),
                            onPressed: apiBusy ? null : _save,
                            child: const Text('保存する'),
                          ),
                          if (widget.store.hasRemoteKey ||
                              widget.store.keyStorageError != null) ...[
                            const SizedBox(height: 6),
                            TextButton(
                              onPressed: apiBusy ? null : _deleteKey,
                              child: const Text('キーを削除する'),
                            ),
                          ],
                          if ((_apiMessage ?? widget.store.keyStorageError)
                              case final message?) ...[
                            const SizedBox(height: 8),
                            Text(
                              message,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.5,
                                color:
                                    widget.store.hasRemoteKey &&
                                        !widget.store.remoteConsent &&
                                        message.contains('スイッチをON')
                                    ? accentText
                                    : null,
                              ),
                            ),
                          ],
                          const SizedBox(height: 14),
                          const Divider(height: 1),
                          const SizedBox(height: 8),
                          Material(
                            type: MaterialType.transparency,
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('端末AIが使えないときにGemini APIを使う'),
                              subtitle: !canToggleConsent
                                  ? Text(
                                      'APIキーを保存するとONにできます。',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: muted,
                                      ),
                                    )
                                  : null,
                              value: widget.store.remoteConsent,
                              onChanged: apiBusy || !canToggleConsent
                                  ? null
                                  : (value) => _edit(
                                      () =>
                                          widget.store.saveRemoteConsent(value),
                                      () => value
                                          ? 'クラウド送信を有効にしました。'
                                          : 'クラウド送信を停止しました。',
                                    ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          // R-04 必須開示下限（常時表示）: ①送信対象 ②無料枠注意
                          Text(
                            '送信内容：タイトル・メモ・深掘りの回答をGoogleのGemini APIへ送信します。\n'
                            '注意点：無料枠では入力がGoogleのモデル改善等に使われる場合があります。個人情報や機密情報は入力しないでください。',
                            style: TextStyle(
                              fontSize: 13,
                              color: muted,
                              height: 1.5,
                            ),
                          ),
                          // 開示の詳細は常時表示せず、必要なときだけ開く（Bランク）。
                          Theme(
                            data: Theme.of(context)
                                .copyWith(dividerColor: Colors.transparent),
                            child: Material(
                              type: MaterialType.transparency,
                              child: ExpansionTile(
                                tilePadding: EdgeInsets.zero,
                                childrenPadding: EdgeInsets.zero,
                                title: const Text(
                                  '送信内容の詳細',
                                  style: TextStyle(fontSize: 13),
                                ),
                                children: [
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      'Gemini APIの送信内容の詳細：生成の内容に応じて、元メモ・質問と回答（過去の回を含む）・'
                                      '過去の企画メモ・コンセプトとコアピラーも送ります。',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: muted,
                                        height: 1.5,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // 3. Google Workspace（v0.5.0: 企画メモを Google ドキュメント化）
                // 未設定・準備中の間は説明文を出さず状態1行だけにする（ノイズ削減）。
                // 説明・開示・操作は、使える状態になって初めて出す。
                if (_iosGooglePreparing || !_google.isConfigured)
                  GlassCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.description_outlined,
                          size: 18,
                          color: accentText,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Google Workspace',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Text(
                          _iosGooglePreparing ? '準備中' : '未設定（セットアップ待ち）',
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                      ],
                    ),
                  )
                else
                  GlassCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Google Workspace',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (_gAccount case final account?)
                          Text(
                            'サインイン済み（${account.email}）。企画メモの画面から Google ドキュメント化できます。アクセスは、このアプリが作ったファイルだけに限られます。',
                            style: const TextStyle(fontSize: 13, height: 1.6),
                          )
                        else
                          const Text(
                            'サインインすると、完成した企画メモを Google ドキュメントとしてドライブへ送れます。アクセスは、このアプリが作ったファイルだけ（drive.file）に限られます。',
                            style: TextStyle(fontSize: 13, height: 1.6),
                          ),
                        const SizedBox(height: 6),
                        Text(
                          'ドライブへ送る内容：タイトル・企画メモ・元メモ・質問と回答・コンセプトとコアピラー。'
                          '企画メモの画面で送信を操作したときだけ、あなたのGoogleドライブに保存します。',
                          style: TextStyle(
                            fontSize: 13,
                            color: muted,
                            height: 1.5,
                          ),
                        ),
                        if (_google.isConfigured && !_iosGooglePreparing) ...[
                          const SizedBox(height: 12),
                          if (_gAccount != null)
                            OutlinedButton(
                              onPressed: _gBusy ? null : _googleSignOut,
                              child: const Text('サインアウト'),
                            )
                          else
                            FilledButton.tonal(
                              onPressed: _gBusy || !_gChecked
                                  ? null
                                  : _googleSignIn,
                              style: FilledButton.styleFrom(
                                backgroundColor: accentTonalFill(context),
                                foregroundColor: accentText,
                              ),
                              child: Text(
                                _gBusy
                                    ? 'サインイン中…'
                                    : !_gChecked
                                    ? '確認中…'
                                    : 'Googleでサインイン',
                              ),
                            ),
                        ],
                        if (_gMessage != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _gMessage!,
                            style: const TextStyle(fontSize: 13, height: 1.6),
                          ),
                        ],
                      ],
                    ),
                  ),
                const SizedBox(height: 16),
                // 5. 詳細・動作確認（開発者向け診断・テスト・モデル名を折りたたみへ隔離）
                GlassCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: Material(
                      type: MaterialType.transparency,
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text(
                          '詳細・動作確認',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        children: [
                          const SizedBox(height: 8),
                          TextField(
                            controller: _model,
                            enabled: !apiBusy,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: glassInputDecoration(
                              context,
                              labelText: 'モデル名',
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton(
                            onPressed: apiBusy ? null : _saveModel,
                            child: const Text('モデル名を保存'),
                          ),
                          if (_modelMessage case final message?) ...[
                            const SizedBox(height: 6),
                            Text(
                              message,
                              style: const TextStyle(fontSize: 13, height: 1.5),
                            ),
                          ],
                          const SizedBox(height: 10),
                          OutlinedButton(
                            onPressed: apiBusy ? null : _verifyConnection,
                            child: Text(
                              _connection == null ? 'キーとモデルの接続を確認' : '接続を確認中…',
                            ),
                          ),
                          if (_connectionMessage case final message?) ...[
                            const SizedBox(height: 6),
                            Text(
                              message,
                              style: const TextStyle(fontSize: 13, height: 1.5),
                            ),
                          ],
                          // 診断結果・質問テスト・サンプル文の表示は端末AIカードが
                          // 正本（ここでは二重表示しない）。ここに残すのは
                          // モデル名／接続確認／エラー詳細だけ。
                          // v0.5.2: 生成が失敗したとき、ネイティブ例外の理由を
                          // 診断で追えるよう保全した詳細をここにだけ出す
                          // （ユーザー向け文面には生メッセージを出さない）。
                          if (_nano.lastGenerationErrorDetail
                              case final detail?) ...[
                            const SizedBox(height: 10),
                            const Text(
                              '最後の生成エラーの詳細',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              detail,
                              style: TextStyle(fontSize: 12, color: muted),
                            ),
                          ],
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatGptSettings extends StatelessWidget {
  const _ChatGptSettings({required this.connection, required this.privacyUrl});
  final ChatGptConnection connection;
  final Uri privacyUrl;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connection,
    builder: (context, _) {
      final account = connection.account;
      final registrations = connection.registrations;
      return GlassCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'ChatGPT',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            const Text(
              'ChatGPTと任意で接続できます。接続時にアカウントを確認し、'
              'OpenAIの画面でプラン利用を選べます。'
              '接続情報と確認済みのメールアドレスはこの端末の保護領域に保存します。',
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    launchUrl(privacyUrl, mode: LaunchMode.externalApplication),
                child: const Text('プライバシーポリシー'),
              ),
            ),
            if (registrations.length > 1)
              DropdownButton<String>(
                isExpanded: true,
                value: account?.clientId,
                onChanged: connection.busy
                    ? null
                    : (id) {
                        if (id != null) unawaited(connection.selectAccount(id));
                      },
                items: [
                  for (final (index, registration) in registrations.indexed)
                    DropdownMenuItem(
                      value: registration.clientId,
                      child: Text(
                        '${registration.email ?? 'ChatGPT'}（接続 ${index + 1}）',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              )
            else if (account != null)
              Text(account.email ?? 'ChatGPTアカウントを登録済み'),
            if (connection.signingIn)
              TextButton(
                onPressed: connection.cancelSignIn,
                child: const Text('接続をキャンセル'),
              )
            else if (connection.canUsePlan)
              OutlinedButton(
                onPressed: connection.busy ? null : connection.signOut,
                child: const Text('この接続からサインアウト'),
              )
            else
              FilledButton.tonal(
                onPressed: connection.busy
                    ? null
                    : () => connection.signIn(
                        registration: account,
                        requestConsent: account != null,
                      ),
                child: Text(account == null ? 'ChatGPTで続ける' : 'ChatGPTに再接続する'),
              ),
            if (account != null &&
                !connection.canUsePlan &&
                !connection.signingIn)
              TextButton(
                onPressed: connection.busy ? null : connection.forgetAccount,
                child: const Text('この端末の接続情報を消去'),
              ),
            if (account != null && !connection.signingIn)
              TextButton(
                onPressed: connection.busy ? null : () => connection.signIn(),
                child: const Text('別のChatGPTアカウントを接続'),
              ),
            if (connection.message case final message?)
              Text(message, style: const TextStyle(height: 1.5)),
            const Divider(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('端末AIが使えないときにChatGPTプランを使う'),
              subtitle: const Text(
                '質問、企画メモ、名前候補、コンセプトの生成に必要な'
                'タイトル・元メモ・質問と回答・企画メモ・コンセプトをOpenAIへ送信します。'
                '子どもの個人情報や機密情報を含む場合はオフにしてください。'
                '利用上限はChatGPTの設定に従います。アプリ再起動時はオフに戻ります。',
              ),
              value: connection.consent,
              onChanged: connection.canUsePlan && !connection.busy
                  ? connection.setConsent
                  : null,
            ),
            if (account != null)
              TextButton(
                onPressed: () => launchUrl(
                  Uri.parse('https://chatgpt.com/settings/usage'),
                  mode: LaunchMode.externalApplication,
                ),
                child: const Text('ChatGPTで利用状況を管理'),
              ),
          ],
        ),
      );
    },
  );
}
