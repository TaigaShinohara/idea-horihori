import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai_backend.dart';
import '../google_workspace.dart';
import '../models.dart';
import '../store.dart';
import '../widgets/flowing.dart';
import '../widgets/glass.dart';
import '../widgets/soundprint.dart';
import '../widgets/motion.dart';
import '../widgets/memo_input_view.dart';
import '../widgets/own_words.dart';
import 'concept_screen.dart';
import 'dev_brief_screen.dart';
import 'dig_screen.dart';

/// S4 アイデア詳細＝企画メモ。メモは版として積まれ、古い版も見返せる。
///
/// v0.1.2 の変更:
/// - K5: 最新メモを主役に最初・最大で置き、深掘りCTAはメモの後へ降格
///   （トーンを落とす）。旧メモは折りたたみ（見出し「メモ vN」のみ）。
/// - K2: 深掘り完了直後は成長バーが伸び、「メモができたよ」を1行出す。
/// - K6: 成長段階ラベルを併記する。
class DetailScreen extends StatefulWidget {
  final IdeaStore store;
  final Idea idea;

  /// 深掘り完了直後の遷移かどうか（K2 の山場表示に使う）。
  final bool highlightLatestMemo;

  /// v0.5.0: Google Workspace 連携（テストではフェイクを差し替える）。
  final GoogleWorkspaceService? googleService;
  const DetailScreen({
    super.key,
    required this.store,
    required this.idea,
    this.highlightLatestMemo = false,
    this.googleService,
  });

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  late int _celebrateCount = widget.highlightLatestMemo ? 1 : 0;
  bool _editing = false;
  bool _archiving = false;
  bool _namesOpen = false;
  bool _openingDig = false;
  bool _openingBrief = false;
  bool _openingConcept = false;
  bool _sendingToDrive = false;

  late final GoogleWorkspaceService _google =
      widget.googleService ?? GoogleWorkspaceService();

  IdeaStore get store => widget.store;
  Idea get idea => widget.idea;

  Future<void> _editIdea(BuildContext context) async {
    if (_editing || _sendingToDrive) return;
    setState(() => _editing = true);
    try {
      final values = await showDialog<(String, String)>(
        context: context,
        builder: (_) => _EditIdeaDialog(title: idea.title, note: idea.note),
      );
      if (values == null || !mounted) return;
      final previous = (idea.title, idea.note);
      idea.title = values.$1;
      idea.note = values.$2;
      try {
        await store.updateIdea(idea);
      } catch (_) {
        idea.title = previous.$1;
        idea.note = previous.$2;
        if (mounted) _showSaveError();
      }
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _showNameCandidates(BuildContext context) async {
    if (_namesOpen ||
        _archiving ||
        _editing ||
        _openingDig ||
        _openingBrief ||
        _sendingToDrive ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _namesOpen = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _NameCandidatesSheet(store: store, idea: idea),
      );
    } finally {
      _namesOpen = false;
    }
  }

  Future<void> _openBrief({PlanMemo? memo}) async {
    if (_openingBrief ||
        _archiving ||
        _editing ||
        _namesOpen ||
        _openingDig ||
        _sendingToDrive ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _openingBrief = true;
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => DevBriefScreen(idea: idea, memo: memo),
        ),
      );
    } finally {
      _openingBrief = false;
    }
  }

  /// 最新メモに、本人のワクワク度（1〜3、null で外す）を保存する。
  Future<void> _rateExcitement(PlanMemo memo, int? level) async {
    final index = idea.memos.indexOf(memo);
    if (index < 0) return;
    idea.memos[index] = memo.copyWith(
      excitement: level,
      clearExcitement: level == null,
    );
    setState(() {});
    try {
      await store.updateIdea(idea);
    } catch (_) {
      idea.memos[index] = memo;
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('保存できませんでした。もう一度お試しください。')));
    }
  }

  /// v0.6.0: コンセプト＋コアピラーの定義・編集画面を開く。
  Future<void> _openConcept() async {
    if (_openingConcept ||
        _archiving ||
        _editing ||
        _namesOpen ||
        _openingDig ||
        _openingBrief ||
        _sendingToDrive ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _openingConcept = true;
    try {
      await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ConceptScreen(store: store, idea: idea),
        ),
      );
      if (mounted) setState(() {});
    } finally {
      _openingConcept = false;
    }
  }

  Future<void> _openDig() async {
    if (_openingDig ||
        _archiving ||
        _editing ||
        _namesOpen ||
        _openingBrief ||
        _openingConcept ||
        _sendingToDrive ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _openingDig = true;
    try {
      final completed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => DigScreen(store: store, idea: idea, fromDetail: true),
        ),
      );
      if (completed == true && mounted) {
        setState(() => _celebrateCount++);
      }
    } finally {
      _openingDig = false;
    }
  }

  /// v0.5.0: 完成した企画メモを Google ドキュメントとしてドライブへ送る。
  /// 未サインインなら、その場でサインイン→認可まで進める（サービスの責務）。
  Future<void> _sendToDrive(PlanMemo memo) async {
    if (_sendingToDrive || _editing || _archiving) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!_google.isConfigured) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Google連携は未設定（セットアップ待ち）です。')),
      );
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (!await _confirmDriveSend(memo) || !mounted || _sendingToDrive) return;
    setState(() => _sendingToDrive = true);
    try {
      final doc = await _google.sendPlanToDrive(idea, memo: memo);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('Googleドキュメントを作成しました'),
          content: Text('「${doc.name}」をドライブに保存しました。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('閉じる'),
            ),
            if (doc.webViewLink != null)
              TextButton(
                onPressed: () async {
                  Navigator.pop(dialogCtx);
                  final uri = Uri.tryParse(doc.webViewLink!);
                  if (uri == null ||
                      !GoogleWorkspaceService.isAllowedExternalUrl(uri)) {
                    if (mounted) {
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('安全に開けないURLのため、表示を中止しました。'),
                        ),
                      );
                    }
                    return;
                  }
                  final problem =
                      await GoogleWorkspaceService.openExternalDocument(uri);
                  if (problem != null && mounted) {
                    messenger.showSnackBar(SnackBar(content: Text(problem)));
                  }
                },
                child: const Text('開く'),
              ),
          ],
        ),
      );
    } on GoogleWorkspaceException catch (e) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('ドライブへ送れませんでした。通信状態を確認して、もう一度お試しください。')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingToDrive = false);
    }
  }

  /// 端末の外へ出る内容を示して、本人の了承を取る。
  /// 項目は buildPlanDocument が書き出すものと揃える。
  Future<bool> _confirmDriveSend(PlanMemo memo) async {
    final input = memo.input;
    final answers =
        input?.answersFor(idea) ??
        [for (final s in idea.sessions) ...s.answers];
    final items = [
      'タイトル「${input?.title ?? idea.title}」',
      '企画メモ v${memo.version}',
      if (idea.conceptSet != null) 'コンセプトと柱',
      if (input != null && input.note.isNotEmpty) '元メモ',
      if (idea.originWords.isNotEmpty || idea.motiveWords.isNotEmpty)
        'きっかけと作りたい理由',
      if (answers.isNotEmpty) '深掘りの質問と回答（${answers.length}件）',
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Google ドライブに送りますか？'),
        scrollable: true,
        content: Text(
          '次の内容で Google ドキュメントを作ります。\n\n'
          '${items.map((item) => '・$item').join('\n')}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('送る'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  void _showSaveError() => ScaffoldMessenger.of(
    context,
  ).showSnackBar(const SnackBar(content: Text('変更を保存できませんでした。もう一度お試しください。')));

  Future<void> _confirmArchive(BuildContext context) async {
    if (_archiving || _editing || _sendingToDrive) return;
    setState(() => _archiving = true);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('アーカイブしますか？'),
          content: const Text('一覧からは隠れますが、あとで戻せます。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('キャンセル'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('アーカイブする'),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      await store.archiveIdea(idea);
      if (!context.mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(
        SnackBar(
          content: const Text('アーカイブしました'),
          action: SnackBarAction(
            label: '元に戻す',
            onPressed: () async {
              try {
                await store.unarchiveIdea(idea);
              } catch (_) {
                if (messenger.mounted) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('アイデアを一覧に戻せませんでした。')),
                  );
                }
              }
            },
          ),
        ),
      );
    } catch (_) {
      if (mounted) _showSaveError();
    } finally {
      if (mounted) setState(() => _archiving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accentText = accentTextColor(context);
    return PopScope(
      canPop: !(_editing || _archiving),
      child: GlassBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('企画メモ'),
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            actions: [
              IconButton(
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'タイトルとメモを編集',
                onPressed: _editing || _archiving || _sendingToDrive
                    ? null
                    : () => _editIdea(context),
              ),
              IconButton(
                icon: const Icon(Icons.archive_outlined),
                tooltip: 'アーカイブ',
                onPressed: _editing || _archiving || _sendingToDrive
                    ? null
                    : () => _confirmArchive(context),
              ),
            ],
          ),
          body: AnimatedBuilder(
            animation: store,
            builder: (context, _) {
              final memos = idea.memos.reversed.toList();
              final latest = memos.isEmpty ? null : memos.first;
              final older = memos.length <= 1 ? <PlanMemo>[] : memos.sublist(1);
              final hasAnswers = idea.sessions.any((s) => s.answers.isNotEmpty);
              final resumable = idea.resumableSession;
              final hasResumable = resumable != null;
              final isReviewPending =
                  resumable?.reviewOpen == true &&
                  resumable?.reviewDraft != null;
              final extraSessions = latest == null
                  ? [
                      for (final s in idea.sessions)
                        if (s.answers.isNotEmpty) s,
                    ]
                  : [
                      for (final s in idea.sessions)
                        if (s.answers.isNotEmpty &&
                            (latest.input == null ||
                                s.id != latest.input!.sessionId ||
                                s.answers.length != latest.input!.answerCount))
                          s,
                    ];
              final compact = MediaQuery.sizeOf(context).height < 650;
              final mark = Soundprint(
                idea: idea,
                height: compact ? 34 : 158,
                key: ValueKey('sound-$_celebrateCount'),
                celebrate: _celebrateCount > 0,
                animate: true,
              );
              final title = Text(
                idea.title,
                style: TextStyle(
                  fontSize: compact ? 19 : 23,
                  fontWeight: FontWeight.bold,
                  height: 1.5,
                ),
              );
              return ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  if (compact)
                    Row(
                      children: [
                        SizedBox(width: 48, child: mark),
                        const SizedBox(width: 8),
                        Expanded(child: title),
                      ],
                    )
                  else ...[
                    mark,
                    title,
                  ],
                  if (idea.note.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      idea.note,
                      style: const TextStyle(fontSize: 14, height: 1.6),
                    ),
                  ],
                  const SizedBox(height: 12),
                  GrowthBar(
                    key: ValueKey('growth-$_celebrateCount'),
                    value: idea.growthValue,
                    stage: idea.stage,
                    animate: _celebrateCount > 0,
                  ),
                  const SizedBox(height: 16),
                  if (latest == null) ...[
                    Text(
                      isReviewPending
                          ? '下書きができました'
                          : hasAnswers && hasResumable
                          ? '続きに答えると企画メモができます'
                          : '質問に答えると企画メモができます',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.6,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: kButtonFill,
                        foregroundColor: kButtonInk,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: _openDig,
                      icon: Icon(
                        isReviewPending
                            ? Icons.fact_check_outlined
                            : Icons.chat_bubble_outline,
                        size: 19,
                      ),
                      label: Text(
                        isReviewPending
                            ? '下書きを確認'
                            : hasResumable
                            ? 'つづきを掘る'
                            : '深掘りする',
                      ),
                    ),
                    // 回答が出てきたら、企画メモの前でもコンセプトを決められる。
                    if (hasAnswers && idea.conceptSet == null)
                      Align(
                        alignment: Alignment.center,
                        child: TextButton.icon(
                          style: _quietActionStyle(context),
                          onPressed: _openConcept,
                          icon: const Icon(Icons.lightbulb_outline, size: 18),
                          label: const Text('コンセプトを決める'),
                        ),
                      ),
                    if (hasAnswers) ...[
                      const SizedBox(height: 20),
                      const Text(
                        '深掘りの記録',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final session in extraSessions) ...[
                        _SessionHistoryTile(session: session),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ] else ...[
                    // K5: 最新メモが主役（最初・最大）。S-01: 完了直後は静かなフェードイン。
                    _CelebratedFadeIn(
                      key: ValueKey('memo-$_celebrateCount-${latest.version}'),
                      animate: _celebrateCount > 0,
                      child: _MemoView(
                        memo: latest,
                        idea: idea,
                        onRateExcitement: (level) =>
                            _rateExcitement(latest, level),
                      ),
                    ),
                    const SizedBox(height: 14),
                    // K5: CTAはメモの後へ降格し、トーンも落とす。
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: accentTonalFill(context),
                        foregroundColor: accentText,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: _openDig,
                      icon: Icon(
                        isReviewPending
                            ? Icons.fact_check_outlined
                            : Icons.chat_bubble_outline,
                        size: 19,
                      ),
                      label: Text(
                        isReviewPending
                            ? '下書きを確認'
                            : hasResumable
                            ? 'つづきを掘る'
                            : 'もっと深掘り',
                      ),
                    ),
                    const SizedBox(height: 10),
                    // 次の一手は「もっと深掘り」1つ。ほかは静かな文字ボタンの1行に畳む。
                    const SizedBox(height: 6),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 4,
                      children: [
                        TextButton.icon(
                          style: _quietActionStyle(context),
                          onPressed: _openBrief,
                          icon: const Icon(
                            Icons.description_outlined,
                            size: 18,
                          ),
                          label: const Text('AIに渡す指示文'),
                        ),
                        TextButton.icon(
                          style: _quietActionStyle(context),
                          onPressed: () => _showNameCandidates(context),
                          icon: const Icon(Icons.badge_outlined, size: 18),
                          label: const Text('名前候補'),
                        ),
                        if (idea.conceptSet == null)
                          TextButton.icon(
                            style: _quietActionStyle(context),
                            onPressed: _openConcept,
                            icon: const Icon(Icons.lightbulb_outline, size: 18),
                            label: const Text('コンセプトを決める'),
                          ),
                        // Google連携が入っていないビルドでは出さない。
                        if (_google.isConfigured)
                          TextButton.icon(
                            style: _quietActionStyle(context),
                            onPressed: _sendingToDrive
                                ? null
                                : () => _sendToDrive(latest),
                            icon: const Icon(
                              Icons.cloud_upload_outlined,
                              size: 18,
                            ),
                            label: Text(
                              _sendingToDrive ? '送信中…' : 'Googleドキュメントで開く',
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (idea.conceptSet != null)
                      _ConceptView(
                        conceptSet: idea.conceptSet!,
                        onEdit: _openConcept,
                      ),
                    if (extraSessions.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      const Text(
                        '深掘りの記録',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final session in extraSessions) ...[
                        _SessionHistoryTile(session: session),
                        const SizedBox(height: 10),
                      ],
                    ],
                    if (older.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      const Text(
                        'これまでのメモ',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final memo in older) ...[
                        _OldMemoTile(
                          memo: memo,
                          idea: idea,
                          onOpenBrief: () => _openBrief(memo: memo),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

ButtonStyle _quietActionStyle(BuildContext context) => TextButton.styleFrom(
  foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
);

/// 完了直後の静かな出現アニメーション（kMotionBase フェード。disableAnimationsOf を尊重）。
class _CelebratedFadeIn extends StatelessWidget {
  final bool animate;
  final Widget child;
  const _CelebratedFadeIn({
    super.key,
    required this.animate,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: kMotionBase,
      curve: kEaseOut,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: child,
    );
  }
}

/// v0.6.0: 定義済みコンセプト＋コアピラーの表示。タップで編集画面へ。
class _ConceptView extends StatelessWidget {
  final ConceptSet conceptSet;
  final VoidCallback onEdit;
  const _ConceptView({required this.conceptSet, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return GlassCard(
      onTap: onEdit,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.lightbulb_outline, size: 17),
              const SizedBox(width: 6),
              const Text(
                'コンセプト',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              Icon(Icons.edit_outlined, size: 16, color: muted),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            conceptSet.concept,
            style: const TextStyle(fontSize: 15, height: 1.6),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < conceptSet.pillars.length; i++) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${i + 1}.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: accentTextColor(context),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    conceptSet.pillars[i],
                    style: const TextStyle(fontSize: 13, height: 1.5),
                  ),
                ),
              ],
            ),
            if (i < conceptSet.pillars.length - 1) const SizedBox(height: 4),
          ],
        ],
      ),
    );
  }
}

/// メモの中身（企画書の各章）。最新メモ・旧メモ共通。
class _MemoBody extends StatelessWidget {
  final PlanMemo memo;
  const _MemoBody({required this.memo});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelColor = theme.colorScheme.onSurfaceVariant;
    final accent = accentTextColor(context);
    final openQuestions = memo.openQuestions;
    final catchText = memo.catchCopy.trim();
    if (openQuestions != null) {
      if (!memo.hasReviewContent && catchText.isEmpty) {
        return Text(
          'まだ整理中のメモです。「元メモと回答」に記録が残っています。',
          style: TextStyle(fontSize: 14, height: 1.6, color: labelColor),
        );
      }
      final decided = [
        for (final (field, label, subtitle) in const [
          ('what', '何を作る', '企画の概要'),
          ('why', 'なぜ', '背景と解きたい困りごと'),
          ('who', '誰に', '使う人と場面'),
          ('how', 'どうやって', '解決の仕組みと工夫'),
          ('features', '主な機能と使い方', '体験の流れ'),
          ('scope', 'こだわりとやらないこと', '最初の版の範囲'),
        ])
          if (memo.fieldText(field).trim() case final text when text.isNotEmpty)
            (label, subtitle, text, memo.originTag(field)),
      ];
      final hasOpen = openQuestions.trim().isNotEmpty;
      final hasNext = memo.nextStep.trim().isNotEmpty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (catchText.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'キャッチコピー',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.1,
                    color: accent,
                  ),
                ),
                if (memo.originTag('catch') case final tag?)
                  SuggestionTag(label: tag),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              catchText,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                height: 1.5,
                color: accent,
              ),
            ),
            if (decided.isNotEmpty || hasNext || hasOpen)
              const SizedBox(height: 16),
          ],
          for (var i = 0; i < decided.length; i++)
            Padding(
              padding: EdgeInsets.only(
                bottom: (i < decided.length - 1 || hasNext || hasOpen) ? 16 : 0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        decided[i].$1,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.8,
                          color: accent,
                        ),
                      ),
                      if (decided[i].$4 case final tag?)
                        SuggestionTag(label: tag)
                      else
                        Text(
                          decided[i].$2,
                          style: TextStyle(fontSize: 12, color: labelColor),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    decided[i].$3,
                    style: TextStyle(
                      fontSize: i == 0 && decided[i].$1 == '何を作る' ? 16 : 15,
                      fontWeight: i == 0 && decided[i].$1 == '何を作る'
                          ? FontWeight.w500
                          : FontWeight.normal,
                      color: decided[i].$4 == memo.suggestionLabel
                          ? labelColor
                          : null,
                      height: 1.7,
                    ),
                  ),
                ],
              ),
            ),
          if (hasNext)
            Padding(
              padding: EdgeInsets.only(bottom: hasOpen ? 16 : 0),
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: accentTonalFill(context),
                  borderRadius: BorderRadius.circular(14),
                ),
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '次に試すこと',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.0,
                            color: accent,
                          ),
                        ),
                        if (memo.originTag('nextStep') case final tag?)
                          SuggestionTag(label: tag),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      memo.nextStep.trim(),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.65,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (hasOpen) ...[
            Divider(color: labelColor.withValues(alpha: 0.25)),
            const SizedBox(height: 8),
            _row('未確認のこと', openQuestions.trim(), labelColor, last: true),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (catchText.isNotEmpty) _row('キャッチコピー', catchText, accent),
        _row('何を作る', memo.what, labelColor),
        _row('誰に', memo.who, labelColor),
        _row('なぜ', memo.why, labelColor),
        _row('どうやって', memo.how, labelColor),
        if (memo.features.trim().isNotEmpty)
          _row('主な機能と使い方', memo.features.trim(), labelColor),
        if (memo.scope.trim().isNotEmpty)
          _row('こだわりとやらないこと', memo.scope.trim(), labelColor),
        _row('次の一歩', memo.nextStep, labelColor, last: true),
      ],
    );
  }

  Widget _row(
    String label,
    String value,
    Color labelColor, {
    bool last = false,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: labelColor,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value.isEmpty ? '—' : value,
            style: const TextStyle(fontSize: 15, height: 1.6),
          ),
        ],
      ),
    );
  }
}

/// 企画メモのうち中身が入った欄の名前を並べる1行（例「書けた欄 何を作る・誰に」）。
/// 点数や空きは示さない。事実だけを静かに添える。
class _FilledFieldsLine extends StatelessWidget {
  final PlanMemo memo;
  final Color color;
  const _FilledFieldsLine({required this.memo, required this.color});

  @override
  Widget build(BuildContext context) {
    final labels = memo.filledFieldLabels;
    return Semantics(
      container: true,
      label: '書けた欄 ${labels.join('、')}',
      child: ExcludeSemantics(
        child: Text(
          '書けた欄  ${labels.join('・')}',
          style: TextStyle(fontSize: 13, height: 1.5, color: color),
        ),
      ),
    );
  }
}

/// 最新メモの表示（読み物ガラスで大きく）。
class _MemoView extends StatelessWidget {
  final PlanMemo memo;
  final Idea idea;
  final ValueChanged<int?> onRateExcitement;
  const _MemoView({
    required this.memo,
    required this.idea,
    required this.onRateExcitement,
  });

  @override
  Widget build(BuildContext context) {
    final accentText = accentTextColor(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    return ReadingGlass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'メモ v${memo.version}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: accentText,
                ),
              ),
              const SizedBox(width: 8),
              if (memo.source case final source?)
                Flexible(
                  child: Text(
                    source.label,
                    textAlign: TextAlign.end,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: muted),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          OwnWords(
            idea: idea,
            memo: memo,
            padding: const EdgeInsets.only(bottom: 18),
          ),
          _MemoBody(memo: memo),
          if (memo.input case final input?) ...[
            const SizedBox(height: 8),
            MemoInputView(input: input, idea: idea),
          ],
          // 書けた欄（事実だけを静かに1行。空いた欄は示さない）。
          if (memo.filledFieldLabels.isNotEmpty) ...[
            const SizedBox(height: 14),
            _FilledFieldsLine(memo: memo, color: accentText),
          ],
          const SizedBox(height: 6),
          _ExcitementRow(value: memo.excitement, onChanged: onRateExcitement),
        ],
      ),
    );
  }
}

/// 本人がタップで付けるワクワク度（任意・3段階）。同じ星をもう一度押すと外れる。
/// AIや算出ではなく、本人の実感だけを置く。付けなくても何も促さない。
class _ExcitementRow extends StatelessWidget {
  final int? value;
  final ValueChanged<int?> onChanged;
  const _ExcitementRow({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final accent = accentTextColor(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final current = value ?? 0;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        // 値の有無で文言を変えると炎の位置がずれ、外すつもりの
        // タップが別の炎に当たるため、ラベルは常に同じにする。
        Text('ワクワク', style: TextStyle(fontSize: 13, color: muted)),
        for (var level = 1; level <= 3; level++)
          Semantics(
            button: true,
            selected: level <= current,
            label: 'ワクワク度 $levelつ目',
            hint: current == level ? 'もう一度押すと外れます' : 'タップで3段階中$levelにします',
            child: ExcludeSemantics(
              child: IconButton(
                key: ValueKey('excitement-$level'),
                visualDensity: VisualDensity.compact,
                onPressed: () => onChanged(current == level ? null : level),
                icon: Icon(
                  level <= current
                      ? Icons.local_fire_department
                      : Icons.local_fire_department_outlined,
                  size: 22,
                  color: level <= current ? accent : muted,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 深掘りの記録（項目7）: セッションごとの折りたたみ。開始日＋Q→A を時系列で出す。
class _SessionHistoryTile extends StatefulWidget {
  final DigSession session;
  const _SessionHistoryTile({required this.session});

  @override
  State<_SessionHistoryTile> createState() => _SessionHistoryTileState();
}

class _SessionHistoryTileState extends State<_SessionHistoryTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final d = s.startedAt;
    final accentText = accentTextColor(context);
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${d.year}/${d.month}/${d.day} の深掘り（${s.answers.length}問）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: accentText,
                          ),
                        ),
                      ),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final a in s.answers)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Q: ${a.askedText}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              height: 1.5,
                            ),
                          ),
                          Text(
                            'A: ${a.answer}',
                            style: const TextStyle(fontSize: 14, height: 1.6),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 旧メモの折りたたみ（K5）。閉じた見出しは「メモ vN」だけ、展開内ヘッダ右端に生成元。
class _OldMemoTile extends StatefulWidget {
  final PlanMemo memo;
  final Idea idea;
  final VoidCallback onOpenBrief;
  const _OldMemoTile({
    required this.memo,
    required this.idea,
    required this.onOpenBrief,
  });

  @override
  State<_OldMemoTile> createState() => _OldMemoTileState();
}

class _OldMemoTileState extends State<_OldMemoTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final accentText = accentTextColor(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'メモ v${widget.memo.version}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: accentText,
                          ),
                        ),
                      ),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.memo.source case final source?) ...[
                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        source.label,
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  _MemoBody(memo: widget.memo),
                  if (widget.memo.filledFieldLabels.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _FilledFieldsLine(memo: widget.memo, color: muted),
                  ],
                  if (widget.memo.input case final input?) ...[
                    MemoInputView(input: input, idea: widget.idea),
                    TextButton(
                      onPressed: widget.onOpenBrief,
                      child: const Text('この版の指示文'),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _EditIdeaDialog extends StatefulWidget {
  final String title;
  final String note;
  const _EditIdeaDialog({required this.title, required this.note});

  @override
  State<_EditIdeaDialog> createState() => _EditIdeaDialogState();
}

class _EditIdeaDialogState extends State<_EditIdeaDialog> {
  late final _title = TextEditingController(text: widget.title);
  late final _note = TextEditingController(text: widget.note);

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('タイトルとメモを編集'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _title,
          autofocus: true,
          textInputAction: TextInputAction.next,
          decoration: glassInputDecoration(context, labelText: 'タイトル'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _note,
          maxLines: 3,
          decoration: glassInputDecoration(context, labelText: 'メモ'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('キャンセル'),
      ),
      TextButton(
        onPressed: _title.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, (
                _title.text.trim(),
                _note.text.trim(),
              )),
        child: const Text('保存'),
      ),
    ],
  );
}

class _NameCandidatesSheet extends StatefulWidget {
  final IdeaStore store;
  final Idea idea;
  const _NameCandidatesSheet({required this.store, required this.idea});

  @override
  State<_NameCandidatesSheet> createState() => _NameCandidatesSheetState();
}

class _NameCandidatesSheetState extends State<_NameCandidatesSheet>
    with WidgetsBindingObserver {
  late final ResilientBackend _backend;
  late Future<List<String>> _names;
  AiPhase? _phase;
  String? _copyNotice;
  Timer? _copyNoticeTimer;
  bool _applying = false;

  /// 次に出る候補一覧で「できた」を灯すか。灯し始めたら下ろす。
  bool _pulsePending = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _backend = widget.store.backend()
      ..onPhase = (phase) {
        if (mounted) setState(() => _phase = phase);
      };
    _names = _backend.nameCandidates(idea: widget.idea);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _backend.cancelPending();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _copyNoticeTimer?.cancel();
    _backend.dispose();
    super.dispose();
  }

  void _generate({bool templateOnly = false}) {
    _backend.cancelPending();
    final names = _backend.nameCandidates(
      idea: widget.idea,
      templateOnly: templateOnly,
    );
    setState(() {
      _phase = null;
      _copyNotice = null;
      _names = names;
      _pulsePending = true;
    });
  }

  String _loadingLabel() => switch (_phase) {
    AiPhase.onDevice => '端末AIで名前の候補を考えています…',
    AiPhase.chatGpt => 'ChatGPTで名前の候補を考えています…',
    AiPhase.cloud => 'Geminiで名前の候補を考えています…',
    null => '名前の候補を考えています…',
  };

  String? _fallbackNotice(AnswerSource? source) {
    if (_backend.lastChatGptError case final failure?) return failure.message;
    if (_backend.lastRemoteError case final failure?) {
      return failure.message;
    }
    if (source != AnswerSource.local) return null;
    if (_backend.lastOnDeviceFailed || _backend.lastOnDeviceError != null) {
      return '端末のAIでは作れなかったので、用意した候補を出しました。';
    }
    return null;
  }

  Future<void> _copyName(String name) async {
    var message = '「$name」をコピーしました';
    try {
      await Clipboard.setData(ClipboardData(text: name));
      HapticFeedback.selectionClick();
    } catch (_) {
      message = 'コピーできませんでした。';
    }
    if (!mounted) return;
    _copyNoticeTimer?.cancel();
    setState(() => _copyNotice = message);
    _copyNoticeTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _copyNotice = null);
    });
  }

  Future<void> _confirmApplyTitle(String name) async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('タイトルを変更しますか？'),
          content: Text('「$name」をアイデアのタイトルに設定します。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('キャンセル'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('変更する'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final previous = widget.idea.title;
      widget.idea.title = name;
      final messenger = ScaffoldMessenger.of(context);
      try {
        await widget.store.updateIdea(widget.idea);
        if (mounted) {
          Navigator.pop(context);
          messenger.showSnackBar(
            SnackBar(content: Text('タイトルを「$name」に変更しました')),
          );
        }
      } catch (_) {
        widget.idea.title = previous;
        if (mounted) {
          messenger.showSnackBar(
            const SnackBar(content: Text('タイトルを変更できませんでした。')),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final accentText = accentTextColor(context);
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _backend.cancelPending();
      },
      child: GlassSheetSurface(
        child: FutureBuilder<List<String>>(
          future: _names,
          builder: (context, snapshot) {
            final waiting = snapshot.connectionState != ConnectionState.done;
            final names = snapshot.data ?? const [];
            final source = _backend.lastSource;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Text(
                      '名前の候補',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!waiting && source != null)
                      Expanded(
                        child: Text(
                          source.label,
                          textAlign: TextAlign.end,
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (waiting) ...[
                  const FlowingProgressLine(),
                  const SizedBox(height: 10),
                  Semantics(
                    container: true,
                    liveRegion: true,
                    child: Text(_loadingLabel()),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => _generate(templateOnly: true),
                      child: const Text('待たずに続ける'),
                    ),
                  ),
                ] else if (snapshot.error is AiCancelled) ...[
                  const Text('生成を中断しました。再開できます。'),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _generate,
                      child: const Text('再開する'),
                    ),
                  ),
                ] else if (snapshot.hasError || names.isEmpty) ...[
                  const Text('名前の候補をつくれませんでした。'),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _generate,
                      child: const Text('もう一度試す'),
                    ),
                  ),
                ] else ...[
                  if (_fallbackNotice(source) case final notice?) ...[
                    Text(notice, style: TextStyle(fontSize: 13, color: muted)),
                    const SizedBox(height: 8),
                  ],
                  if (_copyNotice case final copyNotice?) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        copyNotice,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: accentText,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FlowingCompletePulse(
                    // 定型や失敗後の代替では灯さない。
                    play:
                        _pulsePending &&
                        source != null &&
                        source != AnswerSource.local,
                    onStarted: () => _pulsePending = false,
                    borderRadius: BorderRadius.circular(14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final name in names)
                          Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              onTap: () => _copyName(name),
                              borderRadius: BorderRadius.circular(12),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 6,
                                  ),
                                  // 幅が足りなければ操作を次の行へ送り、
                                  // 名前の表示幅を保つ。
                                  child: Wrap(
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        name,
                                        style: const TextStyle(fontSize: 16),
                                      ),
                                      Wrap(
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          IconButton(
                                            tooltip: '$nameをコピー',
                                            onPressed: () => _copyName(name),
                                            icon: Icon(
                                              Icons.copy,
                                              size: 18,
                                              color: muted,
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: _applying
                                                ? null
                                                : () =>
                                                      _confirmApplyTitle(name),
                                            child: Text(
                                              'タイトルにする',
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: accentText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
