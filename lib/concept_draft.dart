import 'models.dart';

/// コンセプト＋コアピラーのローカル下書き生成（v0.6.0）。
/// AIが使えないときでも企画メモからたたき台を必ず返すための簡易ルール。
/// 品質は最低限でよい（本人が編集して確定する前提の下書き）。
class LocalConceptDraft {
  static ConceptSet generate({required PlanMemo memo, DateTime? now}) {
    String head(String text, int limit) {
      final firstSentence = text.split(RegExp(r'[。\n]')).first.trim();
      final source = firstSentence.isEmpty ? text.trim() : firstSentence;
      return String.fromCharCodes(source.runes.take(limit));
    }

    final concept = head(memo.what, 60);
    final rawPillars = <String>[
      head(memo.why, 24),
      head(memo.how, 24),
      head(memo.who, 24),
    ];
    // 空・重複を避けながら必ず3つにする。
    final pillars = <String>[];
    const fallbacks = ['困りごとを解く', '無理なく続けられる', '使う人が迷わない'];
    for (final candidate in [...rawPillars, ...fallbacks]) {
      if (pillars.length >= 3) break;
      if (candidate.isEmpty || pillars.contains(candidate)) continue;
      pillars.add(candidate);
    }
    return ConceptSet(
      concept: concept.isEmpty ? '企画メモをもとにしたコンセプト' : concept,
      pillars: pillars,
      updatedAt: now ?? DateTime.now(),
    );
  }
}
