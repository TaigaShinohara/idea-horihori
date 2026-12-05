import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'glass.dart';

/// 流光（Flowing Light）のトークンと共通部品。
///
/// 色・周期の正本はこのファイルだけ。画面側はここにある意味名と
/// コンポーネントだけを使い、色値や周期を直書きしない。
/// 適用段階は「段階1：必要な瞬間だけ」——光るのは AI が考えている／
/// できたの合図だけ。待機・エラーでは光らない。
/// 設計の正本は docs/FLOWING_LIGHT.md。

/// 考えている合図の色ペア。アート方針の土色（kAccentDeep→kAccent）を
/// 基色に、明るくなるほどオレンジ→琥珀→淡い金へ色相を曲げる
/// （白へ薄めるだけのグラデーションにしない）。
const List<Color> kFlowingPrimary = [
  kAccentDeep, // #B34E14
  kAccent, // #D96C2C
  Color(0xFFF5A83D), // 琥珀
  Color(0xFFFFD98A), // 淡い金
];

/// できた合図の色ペア。成長の緑（#7FB069 系）を基色に若葉へ曲げる。
const List<Color> kFlowingAccent = [
  Color(0xFF5B8C4E),
  Color(0xFF7FB069),
  Color(0xFFC6E29A),
];

/// 考えている流れの周期（2.4秒でグラデーション位置が1周）。
const Duration kFlowingFlowPeriod = Duration(milliseconds: 2400);

/// できた灯りの長さ（0.6秒でピーク → 1.2秒で静かへ戻る。1回だけ）。
const Duration kFlowingCompleteDuration = Duration(milliseconds: 1800);

/// 活動中グローのピーク不透明度（ライト55%／ダーク70%）。
double flowingGlowPeak(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? 0.70 : 0.55;

LinearGradient _flowingGradient(
  List<Color> colors,
  double turns, {
  double alpha = 1,
}) {
  return LinearGradient(
    colors: [for (final c in colors) c.withValues(alpha: c.a * alpha)],
    transform: GradientRotation(turns * 2 * math.pi),
  );
}

/// 中身の外側にだけ柔らかいグローを描く。[GlassCard] は半透明なので、
/// 背後に面で塗ると本文の面まで色が付く。角丸の内側は切り抜く。
void _paintOuterGlow(Canvas canvas, RRect body, Gradient gradient) {
  final bounds = body.outerRect.inflate(48);
  canvas.save();
  canvas.clipPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds)
      ..addRRect(body),
  );
  canvas.drawRRect(
    body,
    Paint()
      ..shader = gradient.createShader(body.outerRect)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
  );
  canvas.restore();
}

/// 縁（[ring] 幅）と外側グローを描く。中身の上に重ねるが、内側は塗らない。
class _FlowingEdgePainter extends CustomPainter {
  const _FlowingEdgePainter({
    required this.borderRadius,
    required this.glow,
    this.edge,
    this.ring = 0,
  });

  final BorderRadius borderRadius;
  final Gradient glow;
  final Gradient? edge;
  final double ring;

  @override
  void paint(Canvas canvas, Size size) {
    final outer = borderRadius.toRRect(Offset.zero & size);
    _paintOuterGlow(canvas, outer, glow);
    if (edge case final edge?) {
      canvas.drawDRRect(
        outer,
        outer.deflate(ring),
        Paint()..shader = edge.createShader(outer.outerRect),
      );
    }
  }

  @override
  bool shouldRepaint(_FlowingEdgePainter old) =>
      old.glow != glow || old.edge != edge || old.borderRadius != borderRadius;
}

/// 「動きを減らす」設定では流れが止まり、静止した縁だけでは生成中と
/// 分からない。その場合に限り、標準の進行表示を添える。
class FlowingReducedProgress extends StatelessWidget {
  const FlowingReducedProgress({super.key});

  @override
  Widget build(BuildContext context) {
    if (!MediaQuery.of(context).disableAnimations) {
      return const SizedBox.shrink();
    }
    return const Padding(
      padding: EdgeInsets.only(bottom: 12),
      child: SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 3, color: kAccent),
      ),
    );
  }
}

/// 「考えている」合図：中身（カード）の縁をグラデーションがゆっくり流れ、
/// 外側に柔らかいグローが灯る。生成中だけマウントして使う。
/// 「動きを減らす」設定では流れを止め、静止グラデーションにする。
class FlowingThinking extends StatefulWidget {
  const FlowingThinking({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(22)),
  });

  final Widget child;
  final BorderRadius borderRadius;

  @override
  State<FlowingThinking> createState() => _FlowingThinkingState();
}

class _FlowingThinkingState extends State<FlowingThinking>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: kFlowingFlowPeriod,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.of(context).disableAnimations;
    final glowAlpha = flowingGlowPeak(context) * 0.55;
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final turns = reduced ? 0.3 : _controller.value;
        return CustomPaint(
          foregroundPainter: _FlowingEdgePainter(
            borderRadius: widget.borderRadius,
            glow: _flowingGradient(kFlowingPrimary, turns, alpha: glowAlpha),
            edge: _flowingGradient(kFlowingPrimary, turns),
            ring: 2,
          ),
          child: Padding(padding: const EdgeInsets.all(2), child: child),
        );
      },
    );
  }
}

class _FlowShift extends GradientTransform {
  const _FlowShift(this.t);
  final double t;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(-t * bounds.width, 0, 0);
}

/// 「考えている」合図の細い形：グラデーションが横へ流れるバー。
/// シート内の生成中など、カードの縁を使えない場所で使う。
class FlowingProgressLine extends StatefulWidget {
  const FlowingProgressLine({super.key, this.height = 4});

  final double height;

  @override
  State<FlowingProgressLine> createState() => _FlowingProgressLineState();
}

class _FlowingProgressLineState extends State<FlowingProgressLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: kFlowingFlowPeriod,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.of(context).disableAnimations;
    if (reduced) {
      return LinearProgressIndicator(
        minHeight: widget.height,
        color: kAccent,
        borderRadius: BorderRadius.circular(widget.height / 2),
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.height / 2),
          child: SizedBox(
            height: widget.height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [...kFlowingPrimary, ...kFlowingPrimary],
                  tileMode: TileMode.repeated,
                  transform: _FlowShift(t),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 「できた」合図：結果が現れた直後に1回だけ、外側のグローが
/// 緑のグラデーションで灯って静かへ戻る。灯りの有無で階層は変えない
/// （中の入力欄のフォーカスを保つ）。灯し始めたら [onStarted] を呼ぶので、
/// 呼び出し側はそこで [play] の条件を下ろし、作り直しで灯し直さない。
class FlowingCompletePulse extends StatefulWidget {
  const FlowingCompletePulse({
    super.key,
    required this.play,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.onStarted,
  });

  final bool play;
  final VoidCallback? onStarted;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  State<FlowingCompletePulse> createState() => _FlowingCompletePulseState();
}

class _FlowingCompletePulseState extends State<FlowingCompletePulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: kFlowingCompleteDuration,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeStart();
  }

  @override
  void didUpdateWidget(FlowingCompletePulse oldWidget) {
    super.didUpdateWidget(oldWidget);
    _maybeStart();
  }

  void _maybeStart() {
    if (_started || !widget.play) return;
    _started = true;
    widget.onStarted?.call();
    if (!MediaQuery.of(context).disableAnimations) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double get _factor {
    final v = _controller.value;
    if (v <= 0) return 0;
    if (v >= 1) return 0;
    const peakAt = 0.6 / 1.8;
    if (v < peakAt) return Curves.easeOut.transform(v / peakAt);
    return 1 - Curves.easeInOut.transform((v - peakAt) / (1 - peakAt));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final factor = _factor;
        return CustomPaint(
          foregroundPainter: factor <= 0
              ? null
              : _FlowingEdgePainter(
                  borderRadius: widget.borderRadius,
                  glow: _flowingGradient(
                    kFlowingAccent,
                    0.15,
                    alpha: flowingGlowPeak(context) * 0.8 * factor,
                  ),
                ),
          child: child,
        );
      },
    );
  }
}
