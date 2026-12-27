import 'models.dart';
import 'plan_document.dart';

/// 開発指示書の書き出し（v0.2 項目5）。
/// 育った企画メモを「アプリを作って」と他のAI／開発者へ渡せる指示文に変換する純関数。
/// メモが無いアイデアでは呼び出し側でボタンを無効化すること（ここでは
/// メモ欄を「（まだ企画メモがない）」として組み立てる）。
String buildDevBrief(Idea idea, {PlanMemo? memo}) {
  memo ??= idea.memos.isEmpty ? null : idea.memos.last;
  final input = memo?.input;
  final reviewed = memo?.openQuestions != null;
  final buf = StringBuffer();
  buf.writeln('アプリ開発の指示書: ${input?.title ?? idea.title}');
  buf.writeln();

  final origin = idea.originWords;
  final motive = idea.motiveWords;
  if (origin.isNotEmpty || motive.isNotEmpty) {
    buf.writeln('## 作りたい理由（本人の言葉）');
    if (origin.isNotEmpty) buf.writeln('- きっかけ: $origin');
    if (motive.isNotEmpty) buf.writeln('- 自分で作りたい理由: $motive');
    buf.writeln();
  }

  // v0.6.0: コンセプト＋コアピラーがあれば冒頭に置く（開発の物差し）。
  final conceptSet = idea.conceptSet;
  if (conceptSet != null) {
    buf.writeln('## コンセプト');
    buf.writeln(conceptSet.concept);
    buf.writeln();
    buf.writeln('## コアピラー（守るべき柱）');
    for (var i = 0; i < conceptSet.pillars.length; i++) {
      buf.writeln('${i + 1}. ${conceptSet.pillars[i]}');
    }
    buf.writeln();
  }

  if (memo != null && memo.catchCopy.trim().isNotEmpty) {
    buf.writeln(
      memo.isSuggested('catch')
          ? '## キャッチコピー（${memo.suggestionLabel}）'
          : '## キャッチコピー',
    );
    buf.writeln(memo.catchCopy.trim());
    buf.writeln();
  }

  if (memo == null) {
    buf.writeln('（まだ企画メモがない）');
  } else if (reviewed) {
    writeReviewedSections(buf, memo);
  } else {
    buf.writeln('## 企画メモ');
    buf.writeln('- 何を作る: ${memo.what}');
    buf.writeln('- 誰に: ${memo.who}');
    buf.writeln('- なぜ: ${memo.why}');
    buf.writeln('- どうやって: ${memo.how}');
    if (memo.features.trim().isNotEmpty) {
      buf.writeln('- 主な機能と使い方: ${memo.features.trim()}');
    }
    if (memo.scope.trim().isNotEmpty) {
      buf.writeln('- こだわりとやらないこと: ${memo.scope.trim()}');
    }
    buf.writeln('- 次の一歩: ${memo.nextStep}');
  }

  if (input != null && input.note.isNotEmpty) {
    buf.writeln();
    buf.writeln('## 元メモ');
    buf.writeln(input.note);
  }

  final answers =
      input?.answersFor(idea) ?? [for (final s in idea.sessions) ...s.answers];
  if (answers.isNotEmpty) {
    buf.writeln();
    buf.writeln(input == null ? '## 深掘りQ&Aの要点' : '## この版の質問と回答');
    for (final a in answers) {
      buf.writeln('- Q: ${a.askedText} → A: ${a.answer}');
    }
  }

  buf.writeln();
  if (input != null) {
    buf.writeln('元メモの制約を守り、矛盾や未確認の要件は実装前に本人へ確認してください。');
  }
  if (origin.isNotEmpty || motive.isNotEmpty) {
    buf.writeln('迷ったときは「作りたい理由（本人の言葉）」に合うほうを選んでください。');
  }
  if (memo != null &&
      ((memo.suggested?.isNotEmpty ?? false) || memo.suggestionsUnknown)) {
    buf.writeln('提案は本人が決めたことではありません。採用する前に、使うかどうかを本人に確かめてください。');
  }
  if (memo != null && memo.reworded.isNotEmpty) {
    buf.writeln('「AIが整えた文」は、本人の回答をもとにAIが書いた文です。回答と食い違うときは、回答を優先してください。');
  }
  if (reviewed) {
    if (memo!.what.trim().isEmpty && memo.features.trim().isEmpty) {
      buf.write('元メモと回答を読み、先に作るものと検証する仮説を本人に確認してください。');
    } else {
      buf.write(
        '決めたこと（主な機能と使い方・こだわりとやらないことを含む）をもとに最小構成の設計案と画面一覧を作り、未確認のことは検証項目として扱ってください。',
      );
    }
  } else {
    buf.write('この企画でアプリを作ってください。まず設計案と画面一覧を出し、最小構成で動くところまで作ってください。');
  }
  return buf.toString();
}
