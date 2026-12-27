import 'package:flutter/material.dart';

import '../models.dart';
import 'glass.dart';

/// 本人の言葉と見分けるための目印（「AIの提案」「AIが整えた文」）。
class SuggestionTag extends StatelessWidget {
  final String label;
  const SuggestionTag({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: muted.withValues(alpha: 0.6)),
      ),
      child: Text(label, style: TextStyle(fontSize: 12, color: muted)),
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
