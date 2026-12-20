import 'package:flutter/material.dart';

import '../models.dart';
import 'motion.dart';

const kOcean = Color(0xFF04131E);
const kPanel = Color(0xFF0C2834);
const kAccent = Color(0xFF8CEDD6);
const kAccentDeep = Color(0xFF07665F);
const kButtonFill = kAccent;
const kButtonInk = Color(0xFF04242D);
const kAccentOnDark = kAccent;

/// テーマに応じたアクセント文字・アイコン色（明暗とも4.5:1以上）。
Color accentTextColor(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return dark ? kAccentOnDark : kAccentDeep;
}

/// テーマに応じたトナルボタン背景色。
Color accentTonalFill(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return kAccent.withValues(alpha: dark ? 0.22 : 0.16);
}

/// テーマに応じたバー・バッジの控えめな背景色。
Color barTrackColor(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return dark
      ? Colors.white.withValues(alpha: 0.16)
      : Colors.black.withValues(alpha: 0.08);
}

Color glassInputFill(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF143543)
    : Colors.white;

/// 全画面共通の入力ガラス装飾。
InputDecoration glassInputDecoration(
  BuildContext context, {
  String? hintText,
  String? labelText,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    hintText: hintText,
    labelText: labelText,
    suffixIcon: suffixIcon,
    filled: true,
    fillColor: glassInputFill(context),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: accentTextColor(context), width: 2),
    ),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    ),
  );
}

/// ボトムシート用の共通ガラス面。
class GlassSheetSurface extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const GlassSheetSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: ReadingGlass(padding: padding, child: child),
      ),
    );
  }
}

/// 一覧と設定では、個別の面を重ねず境界だけを示す。
class OceanRow extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const OceanRow({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(vertical: 12),
  });

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
    ),
    child: child,
  );
}

class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(20);
    return Material(
      color: Theme.of(context).brightness == Brightness.dark
          ? kPanel
          : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class ReadingGlass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const ReadingGlass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(padding: padding, child: child);
  }
}

class GlassBackground extends StatelessWidget {
  final Widget child;
  const GlassBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF082431), kOcean]
              : const [Color(0xFFE6F6F6), Colors.white],
        ),
      ),
      child: child,
    );
  }
}

/// 成長バー（アイコン＋細いバーだけ。％は出さない）。
///
/// K6: [stage] を渡すと段階名と成長度を Semantics で読み上げ可能にする。
/// K2: [animate] が true の時だけ 0 から現在値まで伸びるアニメーションを
/// 付ける（メモ完成の瞬間専用。常時は静止させ、装飾過剰にしない）。
/// S-01: OS の「アニメーションを減らす」設定を尊重する。
class GrowthBar extends StatelessWidget {
  final double value;
  final GrowthStage? stage;
  final bool animate;
  const GrowthBar({
    super.key,
    required this.value,
    this.stage,
    this.animate = false,
  });

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final trackColor = barTrackColor(context);
    final Widget bar;
    if (animate && !reduceMotion) {
      bar = TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: v),
        duration: kMotionSlow,
        curve: kEaseOut,
        builder: (context, animatedValue, _) => _bar(animatedValue, trackColor),
      );
    } else {
      bar = _bar(v, trackColor);
    }
    return Semantics(
      container: true,
      label: stage != null
          ? growthSemanticsLabel(stage!, v)
          : '成長度は${(v * 100).round()}パーセント',
      child: ExcludeSemantics(child: bar),
    );
  }

  Widget _bar(double v, Color trackColor) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: LinearProgressIndicator(
        value: v,
        minHeight: 3,
        backgroundColor: trackColor,
        valueColor: const AlwaysStoppedAnimation<Color>(kAccent),
      ),
    );
  }
}
