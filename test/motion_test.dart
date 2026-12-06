import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/widgets/motion.dart';

/// v0.6.6: 全体モーションのトークンと部品の回帰テスト（docs/MOTION.md）。
void main() {
  group('モーショントークン', () {
    test('時間トークンと退場 0.7 倍が正本どおり', () {
      expect(kMotionFast, const Duration(milliseconds: 150));
      expect(kMotionBase, const Duration(milliseconds: 250));
      expect(kMotionSlow, const Duration(milliseconds: 350));
      expect(motionExit(kMotionBase), const Duration(milliseconds: 175));
      expect(motionExit(kMotionSlow), const Duration(milliseconds: 245));
    });

    test('既定曲線は ease-out（単調・行き過ぎなし）', () {
      expect(kEaseOut.transform(0), 0);
      expect(kEaseOut.transform(1), 1);
      var prev = 0.0;
      for (var i = 1; i <= 20; i++) {
        final v = kEaseOut.transform(i / 20);
        expect(v, greaterThanOrEqualTo(prev));
        expect(v, lessThanOrEqualTo(1));
        prev = v;
      }
      // 速く出る：中間地点ですでに半分を超えている。
      expect(kEaseOut.transform(0.5), greaterThan(0.5));
    });
  });

  group('PressableScale', () {
    testWidgets('押下で 0.98 に沈み、離すと戻る', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PressableScale(
              child: FilledButton(onPressed: () {}, child: const Text('押す')),
            ),
          ),
        ),
      );
      double scale() =>
          tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;

      expect(scale(), 1.0);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('押す')),
      );
      await tester.pump();
      expect(scale(), 0.98);
      await gesture.up();
      await tester.pump();
      expect(scale(), 1.0);
    });

    testWidgets('動きを減らす設定では沈まない', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: PressableScale(
                child: FilledButton(onPressed: () {}, child: const Text('押す')),
              ),
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('押す')),
      );
      await tester.pump();
      expect(
        tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale,
        1.0,
      );
      await gesture.up();
    });
  });

  group('AppPageTransitionsBuilder', () {
    testWidgets('遷移中はフェード＋スライド＋スケールが付く', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const Scaffold(body: Text('次の画面')),
                  ),
                ),
                child: const Text('進む'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('進む'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(FadeTransition), findsWidgets);
      expect(find.byType(SlideTransition), findsWidgets);
      expect(find.byType(ScaleTransition), findsWidgets);
      await tester.pumpAndSettle();
      expect(find.text('次の画面'), findsOneWidget);
    });
  });
}
