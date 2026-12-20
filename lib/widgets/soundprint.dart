import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models.dart';
import 'motion.dart';

/// 保存済みのIDだけで輪郭と色を固定する。タイトル変更や再起動でも同じ形。
class Soundprint extends StatelessWidget {
  const Soundprint({
    super.key,
    this.idea,
    this.height = 140,
    this.animate = false,
    this.digging = false,
  });

  final Idea? idea;
  final double height;
  final bool animate;
  final bool digging;

  @override
  Widget build(BuildContext context) {
    final seed = (idea?.id ?? 'sea').codeUnits.fold<int>(
      0,
      (value, unit) => (value * 31 + unit) & 0xffffff,
    );
    final answers = idea?.totalAnswers ?? 0;
    final complete = idea?.stage == GrowthStage.fruit;
    final active = digging || answers > 0;
    final count = complete
        ? 36
        : active
        ? 10 + math.min<int>(answers, 16)
        : 4;
    Widget paint(double progress) => CustomPaint(
      painter: _Contours(seed, count, complete, progress),
      child: SizedBox(height: height, width: double.infinity),
    );

    return RepaintBoundary(
      child: animate && !motionReduced(context)
          ? TweenAnimationBuilder<double>(
              key: ValueKey((seed, answers, complete)),
              tween: Tween(begin: 0, end: 1),
              duration: kSoundprintDuration,
              curve: Curves.easeOutCubic,
              builder: (_, value, _) => paint(value),
            )
          : paint(1),
    );
  }
}

class _Contours extends CustomPainter {
  const _Contours(this.seed, this.count, this.complete, this.progress);

  final int seed;
  final int count;
  final bool complete;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.min(size.width * .32, size.height * .45);
    if (radius <= 0) return;
    canvas.translate(size.width / 2, size.height / 2);
    final phase = (seed % 360) * math.pi / 180;
    final hue = 161.0 + (seed * 37) % 62;
    final light = HSLColor.fromAHSL(1, hue, .91, .72).toColor();
    final pulse = math.sin(progress * math.pi);
    // 粒子もIDから配置を再現する。ラベルに重ならないよう描画領域内に限定。
    if (radius > 40) {
      final dust = Paint();
      for (var i = 0; i < 84; i++) {
        final x = math.sin(i * i * 37 + phase) * size.width * .46;
        final y = math.cos(i * 81.7 + phase) * size.height * .43;
        dust.color = light.withValues(alpha: .09 + (i % 5) * .08);
        canvas.drawCircle(Offset(x, y), i % 9 == 0 ? 1.05 : .55, dust);
      }
    }
    final glow = radius * (.86 + pulse * .12);
    canvas.drawCircle(
      Offset.zero,
      glow,
      Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.white,
            light,
            light.withValues(alpha: .23),
            light.withValues(alpha: 0),
          ],
          stops: const [0, .06, .26, 1],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: glow)),
    );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85;
    final lobes = 3 + (seed ~/ 28080) % 3;
    // サムネイルでは線の間隔を確保する。
    final rings = math.min(count, math.max(4, radius ~/ 1.9));
    final steps = radius < 40 ? 64 : 128;
    for (var i = 1; i <= rings; i++) {
      final u = i / rings;
      final r =
          radius *
          (.1 + .88 * u) *
          (count == 4 ? .62 : 1) *
          (1 - (1 - progress) * .32 * u);
      final path = Path();
      for (var j = 0; j < steps; j++) {
        final t = j * 2 * math.pi / steps;
        final wave = lobes * t + phase + u * (complete ? 4 : 1.6);
        final s =
            r *
            (1 +
                .17 * math.cos(wave) +
                .085 * math.sin(2 * t + phase) +
                (complete ? .13 * math.sin(5 * t - 3 * u) : 0));
        final x = 1.28 * s * math.cos(t);
        final y = .78 * s * math.sin(t);
        if (j == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      line.color = HSLColor.fromAHSL(
        .88 - .44 * u + .1 * pulse,
        hue + (complete ? 35 : 12) * u,
        .88,
        .72,
      ).toColor();
      canvas.drawPath(path, line);
    }
    canvas.drawCircle(
      Offset.zero,
      radius * (.054 + pulse * .018),
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(_Contours old) =>
      seed != old.seed ||
      count != old.count ||
      complete != old.complete ||
      progress != old.progress;
}
