import 'dart:math' as math;
import 'dart:ui' as ui;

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

/// 「考えている」合図：中身（カード）の縁をグラデーションがゆっくり流れ、
/// 背後に柔らかいグローが灯る。生成中だけマウントして使う。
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
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: widget.borderRadius,
                    gradient: _flowingGradient(
                      kFlowingPrimary,
                      turns,
                      alpha: glowAlpha,
                    ),
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                borderRadius: widget.borderRadius,
                gradient: _flowingGradient(kFlowingPrimary, turns),
              ),
              child: child,
            ),
          ],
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
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = reduced ? 0.0 : _controller.value;
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.height / 2),
          child: SizedBox(
            height: widget.height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: reduced
                      ? kFlowingPrimary
                      : [...kFlowingPrimary, ...kFlowingPrimary],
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

/// 「できた」合図：結果が現れた直後に1回だけ、背後のグローが
/// 緑のグラデーションで灯って静かへ戻る。[play] が false の間は
/// 何も足さない（中身だけを描く）。
class FlowingCompletePulse extends StatefulWidget {
  const FlowingCompletePulse({
    super.key,
    required this.play,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(22)),
  });

  final bool play;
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
        if (factor <= 0) return child!;
        final alpha = flowingGlowPeak(context) * 0.8 * factor;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: widget.borderRadius,
                    gradient: _flowingGradient(
                      kFlowingAccent,
                      0.15,
                      alpha: alpha,
                    ),
                  ),
                ),
              ),
            ),
            child!,
          ],
        );
      },
    );
  }
}
