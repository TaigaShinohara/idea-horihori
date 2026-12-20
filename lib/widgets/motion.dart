import 'package:flutter/material.dart';

/// アプリ全体のモーショントークン（pleasant-motion 正本は docs/MOTION.md）。
///
/// 時間系トークンと曲線はここだけに置き、画面側に数値を直書きしない。
/// 意味のない動きは付けない／同時に動かすのは1つの意味だけ／
/// OS の「動きを減らす」設定では移動を消し、短いフェードだけ残す。
const Duration kMotionFast = Duration(milliseconds: 150);
const Duration kMotionBase = Duration(milliseconds: 250);
const Duration kMotionSlow = Duration(milliseconds: 350);
const Duration kSoundprintDuration = Duration(milliseconds: 3200);

/// 退場は入場の 0.7 倍（最短 100ms 目安）。
Duration motionExit(Duration enter) =>
    Duration(milliseconds: (enter.inMilliseconds * 0.7).round());

/// 既定の曲線：速く出て、柔らかく止まる（行き過ぎなし）。
const Curve kEaseOut = Cubic(0.22, 1.0, 0.36, 1.0);

bool motionReduced(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context);

/// 全画面共通のページ遷移（Android）。
///
/// 意味：空間の連続 ―「このカードがこの画面になった」が追える。
/// 前画面は薄く退き、新画面はわずかに浮き上がってフェードインする。
/// reduced-motion 時は移動・拡縮を消し、短いフェードだけにする。
class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (motionReduced(context)) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.linear),
        child: child,
      );
    }
    final curved = CurvedAnimation(parent: animation, curve: kEaseOut);
    final secondaryCurved = CurvedAnimation(
      parent: secondaryAnimation,
      curve: kEaseOut,
    );
    return FadeTransition(
      // 次の画面に覆われるとき、前画面は少しだけ薄くなる（主役を譲る）。
      opacity: Tween<double>(begin: 1, end: 0.75).animate(secondaryCurved),
      child: FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.03),
            end: Offset.zero,
          ).animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.98, end: 1).animate(curved),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 主要ボタン専用の押下フィードバック。
///
/// 意味：フィードバック ― 押した瞬間にほんの少し沈み、「受け付けた」が
/// 触覚で伝わる。日常部品なので行き過ぎなし・150ms・中断可能
/// （AnimatedScale は現在値から次の目標へ向かう）。
class PressableScale extends StatefulWidget {
  final Widget child;
  const PressableScale({super.key, required this.child});

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down && !reduced ? 0.98 : 1.0,
        duration: kMotionFast,
        curve: kEaseOut,
        child: widget.child,
      ),
    );
  }
}
