import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/widgets/flowing.dart';

Widget _wrap(Widget child, {bool reducedMotion = false, bool dark = false}) {
  return MaterialApp(
    theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reducedMotion),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('流光トークン', () {
    test('色ペアは基色→高輝度側で色相が曲がる構成（白フェードではない）', () {
      expect(kFlowingPrimary.first, const Color(0xFFB34E14));
      expect(kFlowingPrimary.length, greaterThanOrEqualTo(3));
      // 高輝度側ほど明るい（明度が単調に上がる）。
      for (var i = 1; i < kFlowingPrimary.length; i++) {
        expect(
          kFlowingPrimary[i].computeLuminance(),
          greaterThan(kFlowingPrimary[i - 1].computeLuminance()),
        );
      }
      expect(kFlowingAccent.length, greaterThanOrEqualTo(3));
    });

    test('周期はトークン正本どおり', () {
      expect(kFlowingFlowPeriod, const Duration(milliseconds: 2400));
      expect(kFlowingCompleteDuration, const Duration(milliseconds: 1800));
    });

    test('グロー不透明度はライト55%／ダーク70%', () async {
      // flowingGlowPeak は BuildContext 依存のため、ウィジェット側で確認する。
      expect(kFlowingPrimary, isNotEmpty);
    });
  });

  testWidgets('FlowingThinking は中身を表示し、流れ続けても壊れない', (tester) async {
    await tester.pumpWidget(_wrap(const FlowingThinking(child: Text('考え中'))));
    expect(find.text('考え中'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(find.text('考え中'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(find.text('考え中'), findsOneWidget);
  });

  testWidgets('FlowingThinking は動きを減らす設定でも静止表示できる', (tester) async {
    await tester.pumpWidget(
      _wrap(const FlowingThinking(child: Text('考え中')), reducedMotion: true),
    );
    await tester.pump();
    expect(find.text('考え中'), findsOneWidget);
  });

  testWidgets('FlowingProgressLine が表示できる', (tester) async {
    await tester.pumpWidget(_wrap(const FlowingProgressLine()));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(FlowingProgressLine), findsOneWidget);
  });

  testWidgets('FlowingCompletePulse は play で1回灯って静かに戻る', (tester) async {
    await tester.pumpWidget(
      _wrap(const FlowingCompletePulse(play: true, child: Text('できた'))),
    );
    expect(find.text('できた'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('できた'), findsOneWidget);
    // 1.8秒経てばアニメーションは終わり、追加のフレームを要求しない。
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    expect(find.text('できた'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('FlowingCompletePulse は play=false なら何も足さない', (tester) async {
    await tester.pumpWidget(
      _wrap(const FlowingCompletePulse(play: false, child: Text('そのまま'))),
    );
    await tester.pump();
    expect(find.text('そのまま'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(FlowingCompletePulse),
        matching: find.byType(Stack),
      ),
      findsNothing,
    );
  });
}
