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

  final origin = idea.originWords;
  final motive = idea.motiveWords;
  if (origin.isNotEmpty || motive.isNotEmpty) {
    buf.writeln('## 作りたい理由（本人の言葉）');
    if (origin.isNotEmpty) buf.writeln('- きっかけ: $origin');
    if (motive.isNotEmpty) buf.writeln('- 自分で作りたい理由: $motive');
    buf.writeln();
  }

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
    buf.writeln(
      memo.isSuggested('catch')
          ? '## キャッチコピー（${memo.suggestionLabel}）'
          : '## キャッチコピー',
    );
    buf.writeln(memo.catchCopy);
    buf.writeln();
  }

  if (reviewed) {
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
    buf.writeln(input == null ? '## 深掘りQ&A' : '## この版の質問と回答');
    for (final a in answers) {
      buf.writeln('- Q: ${a.askedText} → A: ${a.answer}');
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

/// 確認を通った企画メモの本文。本人が決めたことと、補った提案を分けて書く。
/// 企画書と指示文で同じ分け方を使う。
void writeReviewedSections(StringBuffer buf, PlanMemo memo) {
  final sections = [
    ('value', 'アイデアの価値'),
    ('experience', '目指す体験'),
    ('what', '何を作る（企画の概要）'),
    ('why', 'なぜ（背景と解きたい困りごと）'),
    ('who', '誰に（使う人と場面）'),
    ('how', 'どうやって（解決の仕組みと工夫）'),
    ('features', '主な機能と使い方'),
    ('scope', 'こだわりとやらないこと'),
  ];
  bool write(Iterable<(String, String)> items) {
    var wrote = false;
    for (final (field, label) in items) {
      final text = memo.fieldText(field).trim();
      if (text.isEmpty) continue;
      buf.writeln();
      final tag = memo.reworded.contains(field)
          ? '（${memo.originTag(field)}）'
          : '';
      buf.writeln('### $label$tag');
      buf.writeln(text);
      wrote = true;
    }
    return wrote;
  }

  final proposals = [
    for (final section in sections)
      if (memo.isSuggested(section.$1) &&
          memo.fieldText(section.$1).trim().isNotEmpty)
        section,
  ];
  final next = memo.nextStep.trim();
  final nextSuggested = memo.isSuggested('nextStep');

  buf.writeln('## 決めたこと');
  if (memo.suggestionsUnknown) {
    buf.writeln('（AIがまとめた文です。本人が決めたこと以外も含みます）');
  }
  if (!write(sections.where((s) => !memo.isSuggested(s.$1)))) {
    buf.writeln('（確認中）');
  }
  if (next.isNotEmpty && !nextSuggested) {
    buf.writeln();
    final tag = memo.originTag('nextStep');
    buf.writeln(tag == null ? '## 次に試すこと' : '## 次に試すこと（$tag）');
    buf.writeln(next);
  }
  if (proposals.isNotEmpty || (next.isNotEmpty && nextSuggested)) {
    buf.writeln();
    buf.writeln('## ${memo.suggestionLabel}（本人はまだ決めていない）');
    write(proposals);
    if (next.isNotEmpty && nextSuggested) {
      buf.writeln();
      buf.writeln('### 次に試すこと');
      buf.writeln(next);
    }
  }
  final open = memo.openQuestions?.trim() ?? '';
  if (open.isNotEmpty) {
    buf.writeln();
    buf.writeln('## 未確認のこと');
    buf.writeln(open);
  }
}
