// 画面層の不具合の回帰テスト（入力が消える／操作できなくなる系）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/ai_backend.dart';
import 'package:horihori/models.dart';
import 'package:horihori/on_device_backend.dart';
import 'package:horihori/screens/concept_screen.dart';
import 'package:horihori/screens/detail_screen.dart';
import 'package:horihori/screens/dig_screen.dart';
import 'package:horihori/screens/home_screen.dart';
import 'package:horihori/store.dart';
import 'package:horihori/widgets/flowing.dart';
import 'package:horihori/widgets/memo_review_pane.dart';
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

class _FakeBackend extends ResilientBackend {
  _FakeBackend() : super(null);
  Object? failure;
  Completer<void>? gate;
  AnswerSource source = AnswerSource.local;
  int drafts = 0;

  @override
  Future<ConceptSet> draftConcept({
    required Idea idea,
    bool templateOnly = false,
  }) async {
    drafts++;
    if (gate != null) await gate!.future;
    if (failure != null) throw failure!;
    return ConceptSet(
      concept: 'AI案$drafts',
      pillars: const ['柱a', '柱b', '柱c'],
      updatedAt: DateTime(2026),
    );
  }

  @override
  Future<List<String>> nameCandidates({
    required Idea idea,
    bool templateOnly = false,
  }) async {
    lastSource = source;
    return ['ほりほりノート', 'ひらめき貯金箱'];
  }
}

class _Store extends IdeaStore {
  _Store() : super(secrets: _Secrets());
  _FakeBackend? fake;
  Completer<void>? addGate;
  bool failDraft = false;

  @override
  ResilientBackend backend() => fake ?? super.backend();

  @override
  OnDeviceBackend onDeviceBackend({
    void Function(double?)? onDownloadProgress,
  }) => OnDeviceBackend(client: _NoOnDevice());

  @override
  Future<Idea> addIdea(String title, String note) async {
    if (addGate != null) await addGate!.future;
    return super.addIdea(title, note);
  }

  @override
  Future<void> saveMemoDraft({
    required String ideaId,
    required String sessionId,
    required String? expectedRevision,
    required MemoDraft draft,
    required bool reviewOpen,
  }) async {
    if (failDraft) throw const StoreFailure('x');
    return super.saveMemoDraft(
      ideaId: ideaId,
      sessionId: sessionId,
      expectedRevision: expectedRevision,
      draft: draft,
      reviewOpen: reviewOpen,
    );
  }
}

Widget _host(Widget Function() screen) => MaterialApp(
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => screen()),
        ),
        child: const Text('open'),
      ),
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<(_Store, Idea)> _setup({bool concept = false, bool memo = false}) async {
  final store = _Store();
  await store.load();
  final idea = await store.addIdea('習慣を続けるアプリ', '');
  if (concept) {
    idea.conceptSet = ConceptSet(
      concept: '忙しい人が一日一分で振り返りを続けられるようにする',
      pillars: const ['一分で終わること', '責めないこと', '見返す楽しさがあること'],
      updatedAt: DateTime(2026),
    );
  }
  if (memo) {
    idea.memos.add(
      PlanMemo(
        what: '習慣アプリ',
        who: '自分',
        why: '続かない',
        how: '一分',
        nextStep: '試す',
        createdAt: DateTime(2026),
        version: 1,
      ),
    );
  }
  await store.updateIdea(idea);
  return (store, idea);
}

void _view(
  WidgetTester tester,
  double width,
  double height, {
  double textScale = 1,
  double keyboard = 0,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
}

String _fieldText(WidgetTester tester, [int index = 0]) =>
    tester.widget<TextField>(find.byType(TextField).at(index)).controller!.text;

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    150,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('深掘り画面の配置', () {
    for (final (width, height, scale, keyboard) in [
      (320.0, 568.0, 1.0, 260.0),
      (375.0, 667.0, 1.0, 300.0),
      (390.0, 844.0, 1.0, 336.0),
      (320.0, 568.0, 1.5, 0.0),
      (390.0, 844.0, 2.0, 0.0),
      (320.0, 568.0, 2.0, 260.0),
    ]) {
      testWidgets('質問欄が潰れずはみ出さない '
          '$width×$height 文字$scale キーボード$keyboard', (tester) async {
        final (store, idea) = await _setup(concept: true);
        _view(tester, width, height, textScale: scale, keyboard: keyboard);
        await tester.pumpWidget(
          MaterialApp(
            home: DigScreen(store: store, idea: idea),
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);

        final scrollable = find.byType(Scrollable).first;
        expect(tester.getSize(scrollable).height, greaterThanOrEqualTo(80));
        await _scrollTo(tester, find.byType(TextField));
        await tester.enterText(find.byType(TextField), '回答');
        await _settle(tester);
        await _scrollTo(tester, find.text('答える'));
        expect(find.text('答える').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('深掘り: キーボードの開閉で配置が切り替わっても入力欄を作り直さない', (tester) async {
    final (store, idea) = await _setup(concept: true);
    _view(tester, 375, 667);
    await tester.pumpWidget(
      MaterialApp(
        home: DigScreen(store: store, idea: idea),
      ),
    );
    await _settle(tester);
    await _tapVisible(tester, find.byType(TextField));
    final before = tester.state<EditableTextState>(find.byType(EditableText));

    for (final keyboard in [300.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await _settle(tester);
      final after = tester.state<EditableTextState>(find.byType(EditableText));
      expect(identical(before, after), isTrue, reason: 'keyboard $keyboard');
      expect(after.widget.focusNode.hasFocus, isTrue);
    }
  });

  testWidgets('小型画面で文字を拡大してもホームの名前を省略しない', (tester) async {
    _view(tester, 320, 568, textScale: 2);
    final (store, _) = await _setup();
    await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
    await _settle(tester);
    final title = find.text('アイデアホリホリ');
    final rich = find.descendant(of: title, matching: find.byType(RichText));
    expect(
      tester.renderObject<RenderParagraph>(rich).didExceedMaxLines,
      isFalse,
    );
    expect(
      tester.getTopRight(title).dx,
      lessThanOrEqualTo(
        tester.getTopLeft(find.byIcon(Icons.archive_outlined)).dx,
      ),
    );
  });

  testWidgets('書きかけを選択解除で取り戻し、選択中は選んだ回答を送る', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '入力中');
    final row = find.byType(ChoiceRow).first;
    final label = tester.widget<ChoiceRow>(row).label;
    await _tapVisible(tester, row);
    await _tapVisible(tester, row);
    expect(_fieldText(tester), '入力中');
    expect(idea.sessions.last.answers, isEmpty);
    await _tapVisible(tester, row);
    await _tapVisible(tester, find.text('選択肢で答える'));
    expect(idea.sessions.last.answers.single.answer, label);
  });

  testWidgets('深掘り: 戻っても自由入力が残る', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), 'じっくり書いた回答');
    await tester.pageBack();
    await _settle(tester);
    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(_fieldText(tester), 'じっくり書いた回答');
  });

  testWidgets('深掘り: 選択肢を押すだけで答えになり、次の質問へ進む', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(find.textContaining('あと3問で企画メモにできます'), findsOneWidget);
    await _tapVisible(tester, find.byType(ChoiceRow).first);
    await _settle(tester);
    // 「答える」を押さなくても1問ぶん進む。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await tester.pump();
    expect(find.textContaining('あと2問で企画メモにできます'), findsOneWidget);
  });

  testWidgets('2問未定でも3問目に答えたらまとめられる', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    await _tapVisible(tester, find.text('まだ分からない'));
    await _tapVisible(tester, find.text('まだ分からない'));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await _settle(tester);
    expect(find.textContaining('あと1問、選択肢か自分の言葉'), findsOneWidget);
    await _tapVisible(tester, find.byType(ChoiceRow).first);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await _settle(tester);
    expect(find.textContaining('企画メモにできるライン'), findsOneWidget);
    await _tapVisible(tester, find.text('ここまでをまとめる'));
    expect(find.text('企画メモを保存'), findsOneWidget);
  });

  testWidgets('深掘り: 「まだ分からない」は最初の2問を過ぎても出る', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    for (var i = 0; i < 3; i++) {
      await _tapVisible(tester, find.text('まだ分からない'));
      await _settle(tester);
    }
    // 3問目まで答えたあとの質問（またはチェックポイント）でも出口が残る。
    // 全問未定なら、具体的な回答があと1件必要。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await tester.pump();
    expect(find.textContaining('あと1問、選択肢か自分の言葉'), findsOneWidget);
    expect(find.textContaining('ここで企画メモにまとめられます'), findsNothing);
  });

  testWidgets('選択肢は長い文でも見切れず全文が表示される', (tester) async {
    const longChoice = '映画鑑賞後のリアルタイムな感想・考察をその場で共有し合う体験';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: ChoiceRow(
              label: longChoice,
              selected: false,
              recommended: false,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    final text = tester.widget<Text>(find.text(longChoice));
    expect(text.maxLines, isNull);
    expect(text.overflow, isNot(TextOverflow.ellipsis));
    expect(tester.getSize(find.byType(ChoiceRow)).height, greaterThan(60));
  });

  testWidgets('深掘り: 定型の質問には「できた」を灯さない', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(
      MaterialApp(
        home: DigScreen(store: store, idea: idea),
      ),
    );
    await _settle(tester);
    final pulse = tester.widget<FlowingCompletePulse>(
      find.byType(FlowingCompletePulse),
    );
    expect(pulse.play, isFalse);
  });

  group('名前候補シート', () {
    Future<void> openSheet(WidgetTester tester, _Store store, Idea idea) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(store: store, idea: idea),
        ),
      );
      await _settle(tester);
      await _scrollTo(tester, find.text('名前候補'));
      await tester.tap(find.text('名前候補'));
      await _settle(tester);
    }

    testWidgets('定型の候補には「できた」を灯さない', (tester) async {
      final (store, idea) = await _setup(memo: true);
      store.fake = _FakeBackend();
      await openSheet(tester, store, idea);
      expect(
        tester
            .widget<FlowingCompletePulse>(find.byType(FlowingCompletePulse))
            .play,
        isFalse,
      );
    });

    testWidgets('AIの候補は1回だけ灯る', (tester) async {
      final (store, idea) = await _setup(memo: true);
      store.fake = _FakeBackend()..source = AnswerSource.onDevice;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      await openSheet(tester, store, idea);
      // 灯り始めたら、作り直しで再び灯らないよう play は下りる。
      await tester.tap(find.byIcon(Icons.copy).first);
      await _settle(tester);
      expect(
        tester
            .widget<FlowingCompletePulse>(find.byType(FlowingCompletePulse))
            .play,
        isFalse,
      );
      await tester.pump(const Duration(seconds: 4));
    });

    for (final (width, height, scale) in [
      (320.0, 568.0, 1.0),
      (390.0, 844.0, 1.6),
      (320.0, 568.0, 2.0),
    ]) {
      testWidgets('名前が読める幅を保つ $width×$height 文字$scale', (tester) async {
        final (store, idea) = await _setup(memo: true);
        store.fake = _FakeBackend();
        _view(tester, width, height, textScale: scale);
        await openSheet(tester, store, idea);
        expect(
          tester.getSize(find.text('ほりほりノート')).width,
          greaterThanOrEqualTo(100),
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('コンセプトの手修正', () {
    Future<_Store> open(WidgetTester tester) async {
      final (store, idea) = await _setup(concept: true);
      store.fake = _FakeBackend();
      await tester.pumpWidget(
        _host(() => ConceptScreen(store: store, idea: idea)),
      );
      await tester.tap(find.text('open'));
      await _settle(tester);
      return store;
    }

    testWidgets('直してから戻ると確認し、続ければ残る', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField).first, '手で直した');
      await tester.pump();
      await tester.pageBack();
      await _settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('編集を続ける'));
      await _settle(tester);
      expect(_fieldText(tester), '手で直した');
      await tester.pageBack();
      await _settle(tester);
      await tester.tap(find.text('破棄する'));
      await _settle(tester);
      expect(find.byType(ConceptScreen), findsNothing);
    });

    testWidgets('直していなければ確認なしで戻る', (tester) async {
      await open(tester);
      await tester.pageBack();
      await _settle(tester);
      expect(find.byType(ConceptScreen), findsNothing);
    });

    testWidgets('作り直しの前に確認する', (tester) async {
      final store = await open(tester);
      await tester.enterText(find.byType(TextField).first, '手で直した');
      await tester.pump();
      await _scrollTo(tester, find.text('AIに作り直してもらう'));
      await tester.tap(find.text('AIに作り直してもらう'));
      await _settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(store.fake!.drafts, 0);
      await tester.tap(find.text('編集を続ける'));
      await _settle(tester);
      expect(store.fake!.drafts, 0);
      await _scrollTo(tester, find.text('AIに作り直してもらう'));
      await tester.tap(find.text('AIに作り直してもらう'));
      await _settle(tester);
      await tester.tap(find.text('作り直す'));
      await _settle(tester);
      expect(store.fake!.drafts, 1);
    });

    testWidgets('作り直しが中断・失敗しても入力と保存ボタンが残る', (tester) async {
      final store = await open(tester);
      store.fake!.failure = const AiCancelled();
      await _scrollTo(tester, find.text('AIに作り直してもらう'));
      await tester.tap(find.text('AIに作り直してもらう'));
      await _settle(tester);
      expect(find.textContaining('中断しました'), findsOneWidget);
      await _scrollTo(tester, find.text('保存する'));
      expect(find.text('保存する'), findsOneWidget);
    });

    testWidgets('代替の下書きがある失敗でもフォームを出す', (tester) async {
      final (store, idea) = await _setup(memo: true);
      store.fake = _FakeBackend()..lastChatGptError = ChatGptFailure.quota;
      await tester.pumpWidget(
        MaterialApp(
          home: ConceptScreen(store: store, idea: idea),
        ),
      );
      await _settle(tester);
      expect(find.text(ChatGptFailure.quota.message), findsOneWidget);
      expect(find.text('もう一度試す'), findsOneWidget);
      expect(_fieldText(tester), 'AI案1');
    });

    testWidgets('入力欄に読み上げ用の名前がある', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      for (final (index, name) in [(0, 'コンセプト'), (1, '柱 1')]) {
        expect(
          tester.getSemantics(find.byType(EditableText).at(index)).label,
          contains(name),
        );
      }
      semantics.dispose();
    });
  });

  group('企画メモ前のコンセプト', () {
    testWidgets('AIを呼ばず空欄から書け、例文つきの案内が出る', (tester) async {
      final (store, idea) = await _setup();
      store.fake = _FakeBackend();
      await tester.pumpWidget(
        MaterialApp(home: ConceptScreen(store: store, idea: idea)),
      );
      await _settle(tester);
      expect(find.textContaining('企画メモができる前'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_fieldText(tester), '');
    });
  });

  group('生成中の表示', () {
    testWidgets('動きを減らす設定でも進行表示と読み上げがある', (tester) async {
      final semantics = tester.ensureSemantics();
      final (store, idea) = await _setup(memo: true);
      store.fake = _FakeBackend()..gate = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConceptScreen(store: store, idea: idea),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        tester
            .getSemantics(find.text('コンセプトを考えています…'))
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      store.fake!.gate!.complete();
      await _settle(tester);
      semantics.dispose();
    });
  });

  group('アイデア追加シート', () {
    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.text('アイデアを追加'));
      await _settle(tester);
    }

    testWidgets('外側をタップして閉じても入力が残る', (tester) async {
      final store = _Store();
      await store.load();
      await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
      await _settle(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).first, '消さない1行');
      await tester.enterText(find.byType(TextField).last, '消さないメモ');
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      await open(tester);
      expect(_fieldText(tester, 0), '消さない1行');
      expect(_fieldText(tester, 1), '消さないメモ');
      await tester.tap(find.text('保存する'));
      await _settle(tester);
      await open(tester);
      expect(_fieldText(tester, 0), isEmpty);
    });

    testWidgets('「深掘りする」で保存してそのまま深掘り画面へ進む', (tester) async {
      final store = _Store();
      await store.load();
      await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
      await _settle(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).first, 'いますぐ掘る');
      await tester.pump();
      await tester.tap(find.text('深掘りする'));
      await _settle(tester);
      expect(find.byType(DigScreen), findsOneWidget);
      expect(store.ideas.map((i) => i.title), contains('いますぐ掘る'));
    });

    testWidgets('保存中は下フリックで閉じない', (tester) async {
      final store = _Store();
      await store.load();
      await tester.pumpWidget(MaterialApp(home: HomeScreen(store: store)));
      await _settle(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).first, '保存中');
      await tester.pump();
      store.addGate = Completer<void>();
      await tester.tap(find.text('保存する'));
      await tester.pump();
      await tester.fling(find.text('保存中…'), const Offset(0, 500), 2000);
      await _settle(tester);
      expect(find.text('保存中…'), findsOneWidget);
      store.addGate!.complete();
      await _settle(tester);
    });
  });

  testWidgets('下書き確認: 保存に失敗しても破棄して戻れる', (tester) async {
    final (store, idea) = await _setup();
    await tester.pumpWidget(_host(() => DigScreen(store: store, idea: idea)));
    await tester.tap(find.text('open'));
    await _settle(tester);
    // v0.6.7: 最低3問答えてからチェックポイントでまとめる。
    for (var i = 0; i < 3; i++) {
      await tester.enterText(find.byType(TextField), '回答$i');
      await tester.pump();
      await tester.tap(find.text('答える'));
      await _settle(tester);
    }
    await tester.tap(find.text('ここまでをまとめる'));
    await _settle(tester);
    expect(find.byType(MemoReviewPane), findsOneWidget);
    store.failDraft = true;
    await tester.pageBack();
    await _settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('編集を続ける'));
    await _settle(tester);
    expect(find.byType(MemoReviewPane), findsOneWidget);
    await tester.pageBack();
    await _settle(tester);
    await tester.tap(find.text('破棄して戻る'));
    await _settle(tester);
    expect(find.byType(DigScreen), findsNothing);
  });
}
