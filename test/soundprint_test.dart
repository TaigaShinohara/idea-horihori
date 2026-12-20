import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/models.dart';
import 'package:horihori/widgets/soundprint.dart';

void main() {
  testWidgets('音紋は名前を変えても同じで、回答とメモで変化する', (tester) async {
    final idea = Idea(id: 'rain', title: '散歩', createdAt: DateTime.utc(2026));
    Future<CustomPainter> render() async {
      await tester.pumpWidget(Center(child: Soundprint(idea: idea)));
      return tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!;
    }

    final seed = await render();
    idea.title = '雨の日の散歩';
    expect((await render()).shouldRepaint(seed), isFalse);
    idea.sessions.add(
      DigSession(
        id: 'first',
        startedAt: idea.createdAt,
        answers: [
          const QaEntry(questionId: 'q', question: '何を？', answer: '音を集める'),
        ],
      ),
    );
    final active = await render();
    expect(active.shouldRepaint(seed), isTrue);
    idea.sessions.first.answers[0] = const QaEntry(
      questionId: 'q',
      question: '何を？',
      answer: '景色を撮る',
    );
    final edited = await render();
    expect(edited.shouldRepaint(active), isTrue);
    expect((await render()).shouldRepaint(edited), isFalse);
    idea.memos.add(
      PlanMemo(
        what: '音の地図',
        who: '',
        why: '',
        how: '',
        nextStep: '',
        createdAt: idea.createdAt,
        version: 1,
      ),
    );
    expect((await render()).shouldRepaint(edited), isTrue);
  });

  testWidgets('メモ完成時は一度収束し、光が広がって等倍に戻る', (tester) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(),
        child: Center(child: Soundprint(animate: true, celebrate: true)),
      ),
    );
    double scale() =>
        tester.widget<Transform>(find.byType(Transform)).transform.entry(0, 0);
    expect(scale(), 1);
    await tester.pump(const Duration(milliseconds: 400));
    expect(scale(), lessThan(.7));
    await tester.pump(const Duration(milliseconds: 1600));
    expect(scale(), greaterThan(1));
    await tester.pumpAndSettle();
    expect(scale(), 1);
  });

  testWidgets('動きを減らす設定では静止し、通常も一度で停止する', (tester) async {
    for (final reduced in [true, false]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: const Center(child: Soundprint(animate: true)),
        ),
      );
      expect(tester.hasRunningAnimations, !reduced);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    }
  });
}
