import 'models.dart';

/// 深掘りセッションの純ロジック（v0.2 項目3・7）。UIから分離してテスト可能に保つ。

/// 逆張り質問を出すべきタイミングか（項目3）。
/// 5問セッションの4問目＝回答が3件のとき、かつ未出の場合だけ true。
bool contrarianDue(DigSession session) =>
    !session.contrarianAsked && session.answers.length == 3;

/// 企画メモにまとめられる最低の回答数（v0.6.7・本人の指定）。
/// 1〜2問で「まとめる」が出るのは早すぎるので、3問までは必ず続ける。
const int minAnswersToSummarize = 3;

/// 今セッションを企画メモにまとめられるか（S-02）。
/// v0.6.7: 最低3問答えてから。2周目0問目での誤爆防止も兼ねる。
bool canSummarizeSession(DigSession session) =>
    session.answers.length >= minAnswersToSummarize &&
    session.answers.any((a) => !a.undecided);

/// 具体化率（v0.6.7・本人の指定した階段）。
/// 3問で50%＝企画書にできる最低ライン。以後は逓減しながら100%へ。
/// 100%を超えても深掘りは続けられる（率は100のまま）。
double concretenessPercent(int answeredCount) {
  const steps = <double>[
    0,
    15,
    30,
    50,
    75,
    85,
    90,
    92,
    94,
    95,
    96,
    97,
    98,
    99,
    99.5,
    99.7,
    99.8,
    99.9,
    100,
  ];
  if (answeredCount < 0) return 0;
  if (answeredCount >= steps.length) return 100;
  return steps[answeredCount];
}

/// 具体化率の表示文字列。整数は小数なし、小数は1桁まで。
String concretenessLabel(int answeredCount) {
  final value = concretenessPercent(answeredCount);
  return value == value.truncateToDouble()
      ? '${value.toInt()}%'
      : '${value.toStringAsFixed(1)}%';
}

/// アイデアがすでに1周目（確定メモまたは完了済み回答）を終えているか（R-01）。
bool hasCompletedPriorRound(Idea idea) =>
    idea.memos.isNotEmpty ||
    idea.sessions.any((s) => s.finished && s.answers.isNotEmpty);

/// 「1問もどる」が使えるか（項目7）。
/// 回答が1件以上あり、最新の回答に選択肢の記録がある場合だけ可。
/// 旧データの回答（choices 無し）は復元できないので対象外。
bool canUndoLastAnswer(DigSession session) =>
    session.answers.isNotEmpty && session.answers.last.choices != null;

/// 最後の回答を取り消し、その質問を pendingQuestion に復元する（項目7）。
/// 取り消せた場合は取り消した回答を返し、取り消せない場合は null を返す。
/// 逆張り質問の回答を取り消した場合は contrarianAsked も false に戻す。
QaEntry? undoLastAnswer(DigSession session) {
  if (!canUndoLastAnswer(session)) return null;
  final last = session.answers.removeLast();
  session.pendingQuestion = DigQuestion(
    id: last.questionId,
    text: last.question,
    choices: last.choices!,
    isContrarian: last.contrarian,
    source: last.source,
    axis: last.axis,
  );
  session.contrarianAsked = session.answers.any((answer) => answer.contrarian);
  return last;
}
