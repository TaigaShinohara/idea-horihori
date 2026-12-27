import 'package:flutter/material.dart';

import '../models.dart';
import 'glass.dart';

/// ここから下がAIの文だと示す見出し。欄ごとには印を付けず、1回だけ出す。
class OriginHeading extends StatelessWidget {
  final String label;
  const OriginHeading({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: muted.withValues(alpha: 0.3)),
        const SizedBox(height: 12),
        Semantics(
          header: true,
          child: Text(label, style: TextStyle(fontSize: 13, color: muted)),
        ),
      ],
    );
  }
}

/// 本人が話したきっかけと作りたい理由を、言い換えずに見せる。
/// どちらも企画メモの「なぜ」にそのまま入っているときは繰り返さない。
class OwnWords extends StatelessWidget {
  final Idea idea;
  final PlanMemo memo;
  final EdgeInsetsGeometry padding;
  const OwnWords({
    super.key,
    required this.idea,
    required this.memo,
    this.padding = EdgeInsets.zero,
  });

  static List<(String, String)> entriesFor(Idea idea, PlanMemo memo) {
    final written = memo.isSuggested('why') ? '' : memo.why;
    final entries = [
      ('きっかけ', idea.originWords),
      ('作りたい理由', idea.motiveWords),
    ].where((e) => e.$2.isNotEmpty).toList();
    return entries.every((e) => written.contains(e.$2)) ? const [] : entries;
  }

  @override
  Widget build(BuildContext context) {
    final entries = entriesFor(idea, memo);
    if (entries.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, (label, words)) in entries.indexed) ...[
            if (index > 0) const SizedBox(height: 12),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: accentTextColor(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '「$words」',
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                height: 1.65,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
