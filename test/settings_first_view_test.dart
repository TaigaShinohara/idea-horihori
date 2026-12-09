import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/screens/settings_screen.dart';
import 'package:horihori/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Secrets implements SecretStore {
  final Map<String, String> values = {};
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// v0.7.2: 設定画面の最初の画面。今のAIと次の行動が分かり、
/// クラウドAIは初回だけ畳まれ、同意と開示は同じ展開内に残る。
void main() {
  Future<IdeaStore> store({
    OnDeviceStatus status = OnDeviceStatus.unavailable,
    bool key = false,
    bool consent = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final s = IdeaStore(secrets: _Secrets());
    await s.load();
    s.updateOnDeviceStatusCache(OnDeviceCheck(status));
    if (key) await s.saveApiKey('test-api-key-123');
    if (consent) await s.saveRemoteConsent(true);
    return s;
  }

  Future<void> open(WidgetTester tester, IdeaStore s) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(store: s)));
    await tester.pumpAndSettle();
  }

  const cloud = 'クラウドAI（Gemini API）';

  testWidgets('初回: 端末AIが使えないなら定型で使えると伝え、クラウドAIは畳まれる', (t) async {
    await open(t, await store());
    expect(find.text('現在：定型モード（設定なしでも使えます）'), findsOneWidget);
    expect(find.textContaining('AIなしでも使えます'), findsOneWidget);
    expect(find.text('任意・未設定'), findsOneWidget);
    expect(find.text('APIキー'), findsNothing);
    expect(find.textContaining('送信内容：'), findsNothing);
  });

  testWidgets('端末AIが使えるなら設定は不要と伝える', (t) async {
    await open(t, await store(status: OnDeviceStatus.available));
    expect(find.text('設定は不要です。'), findsOneWidget);
  });

  testWidgets('要ダウンロードなら準備を促す', (t) async {
    await open(t, await store(status: OnDeviceStatus.needsDownload));
    expect(find.textContaining('「モデルを準備する」'), findsWidgets);
    expect(find.text('モデルを準備する'), findsOneWidget);
  });

  testWidgets('確認失敗なら「質問を試す」を促し、クラウドの設定は促さない', (t) async {
    await open(t, await store(status: OnDeviceStatus.checkFailed));
    expect(find.textContaining('下の「質問を試す」で、端末AIが動くか'), findsOneWidget);
    expect(find.textContaining('クラウドAIを設定すると'), findsNothing);
  });

  testWidgets('クラウド設定済みなら設定を促さず、開いた状態で同意と開示が見える', (t) async {
    await open(t, await store(key: true, consent: true));
    expect(find.text('現在：Gemini APIが利用できます'), findsOneWidget);
    expect(find.textContaining('クラウドAIを設定すると'), findsNothing);
    expect(find.text('端末AIが使えないときに使います'), findsOneWidget);
    expect(find.textContaining('送信内容：'), findsOneWidget);
    expect(find.textContaining('注意点：'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
  });

  testWidgets('キー保存済みで同意OFFなら開いて「送信オフ」と表示し、同意は変わらない', (t) async {
    final s = await store(key: true);
    await open(t, s);
    expect(find.text('キー保存済み・送信オフ'), findsOneWidget);
    expect(find.text('APIキー'), findsOneWidget);
    expect(s.remoteConsent, isFalse);
  });

  testWidgets('手で開いた状態は、旧ChatGPTお知らせが消えても保たれ、畳んでも入力は残る', (t) async {
    final s = await store();
    await open(t, s);
    await t.tap(find.text(cloud));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'typed-key');
    await t.pump();
    // 再構築（状態語の更新など）しても閉じない。
    await s.saveRemoteConsent(false);
    await t.pumpAndSettle();
    expect(find.text('APIキー'), findsOneWidget);
    await t.tap(find.text(cloud));
    await t.pumpAndSettle();
    expect(find.text('APIキー'), findsNothing);
    await t.tap(find.text(cloud));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      'typed-key',
    );
  });
}
