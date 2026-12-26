import 'models.dart';

/// 企画書の整形（v0.5.0）。完成した企画メモを、Google ドキュメント化や
/// 外部共有に使うプレーンテキストへ変換する純関数。
///
/// 既存の書き出し整形である開発指示書（buildDevBrief）と欄構成
/// （5欄＋元メモ＋Q&A）を揃えて正とするが、指示書末尾の
/// 「この企画でアプリを作ってください」等の指示文は企画書には不要なため
/// 含めない。メモが無い場合は呼び出し側で弾くこと（ここでは
/// buildDevBrief と同様に「（まだ企画メモがない）」として組み立てる）。
String buildPlanDocument(Idea idea, {PlanMemo? memo}) {
  memo ??= idea.memos.isEmpty ? null : idea.memos.last;
  final input = memo?.input;
  final reviewed = memo?.openQuestions != null;
  final buf = StringBuffer();
  buf.writeln('企画書: ${input?.title ?? idea.title}');
  if (memo != null) {
    final d = memo.createdAt;
    buf.writeln('（メモ v${memo.version}／${d.year}/${d.month}/${d.day}）');
  }
  buf.writeln();

  // v0.6.0: コンセプト＋コアピラーがあれば冒頭に置く（企画の芯）。
  final conceptSet = idea.conceptSet;
  if (conceptSet != null) {
    buf.writeln('## コンセプト');
    buf.writeln(conceptSet.concept);
    buf.writeln();
    buf.writeln('## コアピラー');
    for (var i = 0; i < conceptSet.pillars.length; i++) {
      buf.writeln('${i + 1}. ${conceptSet.pillars[i]}');
    }
    buf.writeln();
  }

  if (memo == null) {
    buf.writeln('（まだ企画メモがない）');
    return buf.toString();
  }

  // v0.7.0: キャッチコピーがあれば、決めたことより前に置く（企画の顔）。
  if (memo.catchCopy.isNotEmpty) {
    buf.writeln('## キャッチコピー');
    buf.writeln(memo.catchCopy);
    buf.writeln();
  }

  if (reviewed) {
    buf.writeln('## 決めたこと');
    var wroteSection = false;
    for (final (label, value) in [
      ('何を作る（企画の概要）', memo.what),
      ('なぜ（背景と解きたい困りごと）', memo.why),
      ('誰に（使う人と場面）', memo.who),
      ('どうやって（解決の仕組みと工夫）', memo.how),
      ('主な機能と使い方', memo.features),
      ('こだわりとやらないこと', memo.scope),
    ]) {
      final text = value.trim();
      if (text.isEmpty) continue;
      buf.writeln();
      buf.writeln('### $label');
      buf.writeln(text);
      wroteSection = true;
    }
    if (!wroteSection) buf.writeln('（確認中）');
    if (memo.nextStep.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln('## 次に試すこと');
      buf.writeln(memo.nextStep.trim());
    }
    if (memo.openQuestions!.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln('## 未確認のこと');
      buf.writeln(memo.openQuestions!.trim());
    }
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
    buf.writeln(input == null ? '## 深掘りQ&A' : '## この版の質問と回答');
    for (final a in answers) {
      buf.writeln('- Q: ${a.question} → A: ${a.answer}');
    }
  }
  return buf.toString();
}

/// ドライブ上に作る Google ドキュメントの名前。
String planDocumentName(Idea idea, {PlanMemo? memo}) {
  memo ??= idea.memos.isEmpty ? null : idea.memos.last;
  final title = memo?.input?.title ?? idea.title;
  return memo == null ? '$title 企画書' : '$title 企画書 v${memo.version}';
}
