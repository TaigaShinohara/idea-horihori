import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/dig_mode.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/screens/dig_screen.dart';
import 'package:horihori/screens/home_screen.dart';
import 'package:horihori/screens/settings_screen.dart';
import 'package:horihori/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Secrets implements SecretStore {
  final _values = <String, String>{};
  @override
  Future<void> delete(String key) async => _values.remove(key);
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _NoOnDevice implements OnDeviceTextClient {
  @override
  Future<OnDeviceCheck> checkStatus() async =>
      const OnDeviceCheck(OnDeviceStatus.unavailable);
  @override
  Future<void> downloadModel() async {}
  @override
  Future<String> generate(String prompt) async => '';
}

class _Store extends IdeaStore {
  _Store() : super(secrets: _Secrets());

  @override
  OnDeviceBackend onDeviceBackend({
    void Function(double?)? onDownloadProgress,
  }) => OnDeviceBackend(
    client: _NoOnDevice(),
    readCachedStatus: () => cachedOnDeviceStatus,
    writeCachedStatus: updateOnDeviceStatusCache,
    clearCachedStatus: clearOnDeviceStatusCache,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('用意した質問のときは設定の案内を出さない', () {
    expect(FallbackReason.noRemoteKey.shownOnQuestion, isFalse);
    expect(FallbackReason.onDeviceUnavailable.shownOnQuestion, isFalse);
    expect(FallbackReason.onDeviceNeedsDownload.shownOnQuestion, isTrue);
    expect(FallbackReason.remoteConsentOff.shownOnQuestion, isTrue);
    expect(FallbackReason.remoteFailed.shownOnQuestion, isTrue);
    expect(FallbackReason.manualTemplate.shownOnQuestion, isTrue);
  });

  testWidgets('最初の質問に設定のお願いが出ない', (tester) async {
    final store = _Store();
    await store.load();
    final idea = await store.addIdea('映画の感想を共有する', '');
    await tester.pumpWidget(
      MaterialApp(
        home: DigScreen(store: store, idea: idea),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('このアイデアを思いついたきっかけは？'), findsOneWidget);
    expect(find.text('設定を開く'), findsNothing);
    expect(find.textContaining('APIキー'), findsNothing);
    expect(find.textContaining('あと3問で企画メモにできます'), findsOneWidget);
  });

  testWidgets('企画メモがすでにあるときは次のメモだと伝える', (tester) async {
    final store = _Store();
    await store.load();
    final idea = await store.addIdea('映画の感想を共有する', '');
    final withMemo = Idea(
      id: idea.id,
      title: idea.title,
      note: idea.note,
      createdAt: idea.createdAt,
      memos: [
        PlanMemo(
          what: '映画SNS',
          who: '映画ファン',
          why: '感想が残る',
          how: '1行で残す',
          nextStep: '1件書く',
          createdAt: DateTime(2026),
          version: 1,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DigScreen(store: store, idea: withMemo),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('あと3問で、次の企画メモにできます'), findsOneWidget);
  });

  testWidgets('設定の最初の画面に英語の診断と質問を試すは出ない', (tester) async {
    final store = _Store();
    await store.load();
    store.updateOnDeviceStatusCache(
      const OnDeviceCheck(
        OnDeviceStatus.unavailable,
        'The browser reports that on-device AI is not supported.',
      ),
    );
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(store: store)));
    await tester.pumpAndSettle();

    expect(find.text('現在：設定なしで使えます'), findsOneWidget);
    expect(find.text('質問を試す'), findsNothing);
    expect(find.textContaining('The browser reports'), findsNothing);
    expect(find.text('Google Workspace'), findsNothing);

    await tester.dragUntilVisible(
      find.text('詳細・動作確認'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.text('詳細・動作確認'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('The browser reports', skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets('追加シートは閉じられて、大きな文字でもはみ出さない', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _Store();
    await store.load();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: MaterialApp(home: HomeScreen(store: store)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('アイデアを追加'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('閉じる'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField).first,
      'とても長いアイデアの名前を二行で読めるようにする',
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('閉じる'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('閉じる'), findsNothing);
    expect(store.visibleIdeas, isEmpty);
  });

  testWidgets('選択肢は読み上げ用の名前を二重に持たない', (tester) async {
    final store = _Store();
    await store.load();
    final idea = await store.addIdea('映画の感想を共有する', '');
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: DigScreen(store: store, idea: idea),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('このアイデアを思いついたきっかけは？'), findsOneWidget);
    expect(find.text('自分が実際に困ったことがあった'), findsOneWidget);
    expect(find.bySemanticsLabel('自分が実際に困ったことがあった'), findsOneWidget);
    semantics.dispose();
  });
}
