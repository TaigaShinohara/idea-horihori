import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai_backend.dart';
import '../dig_mode.dart';
import '../first_dig.dart';
import '../models.dart';
import '../on_device_backend.dart';
import '../session_logic.dart';
import '../store.dart';
import '../widgets/flowing.dart';
import '../widgets/glass.dart';
import '../widgets/motion.dart';
import '../widgets/memo_review_pane.dart';
import 'detail_screen.dart';
import 'settings_screen.dart';

/// S3 深掘りセッション。質問は1画面に1つ、3択チップ＋自由入力。
/// 1セッション5問を目安に区切り、途中保存・再開できる。
class DigScreen extends StatefulWidget {
  final IdeaStore store;
  final Idea idea;

  /// 詳細画面から起動したか。true なら完了時は pop で詳細へ戻る。
  final bool fromDetail;
  const DigScreen({
    super.key,
    required this.store,
    required this.idea,
    this.fromDetail = false,
  });

  @override
  State<DigScreen> createState() => _DigScreenState();
}

class _DigScreenState extends State<DigScreen> with WidgetsBindingObserver {
  late final DigSession _session;
  late ResilientBackend _backend;
  DigQuestion? _question;
  PlanMemo? _reviewEdit;
  MemoDraft? _unsavedDraft;
  bool _loading = false;
  bool _summarizing = false;
  bool _saving = false;
  bool _leaving = false;
  bool _openingSettings = false;
  bool _optionsOpen = false;
  bool _backgrounded = false;
  bool _retrySummary = false;
  bool _returnedFromSettings = false;
  bool _guidePrompted = false;
  bool _changingQuestion = false;
  int _request = 0;
  AiPhase? _phase;

  /// 生成が完了した質問の id。この質問カードにだけ「できた」の灯りを1回灯す。
  String? _pulseQuestionId;
  String? _failure;
  String? _retryNotice;
  String? _selectedChoice;
  final _freeCtrl = TextEditingController();

  Idea get idea => widget.idea;
  bool get _busy => _loading || _summarizing || _saving;
  bool get _canAnswer =>
      _selectedChoice != null || _freeCtrl.text.trim().isNotEmpty;
  bool get _reviewing => _session.reviewOpen && _session.reviewDraft != null;
  bool get _openingTurn =>
      _session.guidedOpening && _session.answers.length < 2;

  /// v0.6.7: まとめられるのは最低3問答えてから。それまでは自動で次へ進み、
  /// 3問以降は毎回ここで「もう1問／まとめる」を選べる。上限はない。
  bool get _atCheckpoint =>
      _session.pendingQuestion == null &&
      _session.answers.length >= minAnswersToSummarize;
  bool get _canReplaceQuestion =>
      _openingTurn &&
      !_session.replacedPositions.contains(_session.answers.length);

  FirstDigContext? _firstDig({DigQuestion? excludedQuestion}) => _openingTurn
      ? FirstDigContext(
          firstAnswer: _session.answers.firstOrNull,
          excludedQuestion: excludedQuestion,
        )
      : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_onStoreChanged);
    _initBackend();
    _session =
        idea.resumableSession ??
        DigSession(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          startedAt: DateTime.now(),
          guidedOpening: !hasCompletedPriorRound(idea),
        );
    if (_reviewing) {
      _reviewEdit = _session.reviewDraft!.memo;
    } else if (!_atCheckpoint) {
      _loadQuestion();
    }
  }

  void _initBackend() {
    _backend = widget.store.backend()
      ..onPhase = (phase) {
        if (mounted && !_leaving) setState(() => _phase = phase);
      };
  }

  void _onStoreChanged() {
    if (!mounted || _leaving || !_reviewing) return;
    setState(() {
      _failure = null;
      _retrySummary = false;
      _saving = false;
      _summarizing = false;
      _reviewEdit ??= _session.reviewDraft?.memo;
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    WidgetsBinding.instance.removeObserver(this);
    _backend.dispose();
    _freeCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _backgrounded =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (_backgrounded && _reviewing) {
      unawaited(_flushReviewOnBlur());
    }
    if (_backgrounded && !_leaving && (_loading || _summarizing)) {
      _retrySummary = _summarizing;
      _stopGeneration();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _summarizing = false;
        _changingQuestion = false;
        if (_question != null && !_retrySummary) {
          _retryNotice = '生成を中止しました。元の質問から続けられます。';
        } else {
          _failure = '生成を中止しました。続きから再開できます。';
        }
      });
    }
  }

  void _stopGeneration() {
    _request++;
    _backend.cancelPending();
  }

  bool _current(int request) => mounted && !_leaving && request == _request;

  Future<void> _persist() async {
    final newSession = !idea.sessions.contains(_session);
    if (newSession) idea.sessions.add(_session);
    try {
      await widget.store.updateIdea(idea);
    } catch (_) {
      if (newSession) idea.sessions.remove(_session);
      rethrow;
    }
  }

  Future<void> _openSettings() async {
    if (_busy ||
        _leaving ||
        _openingSettings ||
        _optionsOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _openingSettings = true;
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => SettingsScreen(store: widget.store)),
      );
      if (!mounted || _leaving) return;
      _backend.dispose();
      _initBackend();
      setState(() {
        _returnedFromSettings = _question?.source == AnswerSource.local;
        _retryNotice = null;
      });
    } finally {
      _openingSettings = false;
    }
  }

  FallbackReason? _currentFallbackReason() {
    if (_busy || _question?.source != AnswerSource.local) return null;
    final fromBackend = _backend.fallbackReason(
      hasRemoteKey: widget.store.hasRemoteKey,
      remoteConsent: widget.store.remoteConsent,
    );
    if (fromBackend != null) return fromBackend;
    final cachedStatus = widget.store.cachedOnDeviceStatus?.status;
    return fallbackReasonFor(
      isLocalSource: true,
      hasRemoteKey: widget.store.hasRemoteKey,
      remoteConsent: widget.store.remoteConsent,
      lastRemoteFailed:
          _backend.lastRemoteError != null || _backend.lastChatGptError != null,
      onDeviceNeedsDownload: cachedStatus == OnDeviceStatus.needsDownload,
      manualTemplate: _backend.lastManualTemplate,
    );
  }

  bool _canRetryWithAi() {
    if (_busy || _question?.source != AnswerSource.local) return false;
    if (_returnedFromSettings) return true;
    if (_backend.lastRemoteError != null || _backend.lastChatGptError != null) {
      return true;
    }
    if (widget.store.chatGpt?.consent == true) return true;
    if (widget.store.hasRemoteKey && widget.store.remoteConsent) return true;
    if (widget.store.cachedOnDeviceStatus?.status == OnDeviceStatus.available) {
      return true;
    }
    return false;
  }

  void _maybeMarkKeyGuideShown(FallbackReason? reason) {
    if (_guidePrompted || reason == null || !reason.suggestsSettings) return;
    if (widget.store.keyGuideShown) return;
    _guidePrompted = true;
    widget.store.markKeyGuideShown();
  }

  Future<void> _loadQuestion({bool templateOnly = false}) async {
    if (_session.pendingQuestion case final question?) {
      setState(() {
        _question = question;
        _loading = false;
        _failure = null;
        _retryNotice = null;
        _restoreInput(question);
      });
      return;
    }
    final request = ++_request;
    setState(() {
      _loading = true;
      _summarizing = false;
      _retrySummary = false;
      _phase = null;
      _failure = null;
      _retryNotice = null;
    });
    final previousContrarian = _session.contrarianAsked;
    DigQuestion? generated;
    try {
      generated = await _backend.nextQuestion(
        idea: idea,
        history: [for (final s in idea.sessions) ...s.answers],
        templateHistory: [..._session.answers],
        style: widget.store.digStyle,
        viewpoint: _session.viewpoint,
        contrarianDue: contrarianDue(_session),
        templateOnly: templateOnly,
        firstDig: _firstDig(),
      );
      if (!_current(request)) return;
      if (generated.isContrarian) _session.contrarianAsked = true;
      _session.pendingQuestion = generated;
      setState(() {
        _saving = true;
        _loading = false;
      });
      await _persist();
      if (!_current(request)) return;
      setState(() {
        _question = generated;
        _pulseQuestionId = _pulseIdFor(generated);
        _returnedFromSettings = false;
        _restoreInput(generated);
      });
    } on AiCancelled {
      return;
    } catch (_) {
      if (generated != null && identical(_session.pendingQuestion, generated)) {
        _session.pendingQuestion = null;
        _session.contrarianAsked = previousContrarian;
      }
      if (_current(request)) {
        setState(() => _failure = '質問を保存できませんでした。もう一度お試しください。');
      }
    } finally {
      if (_current(request)) {
        setState(() {
          _loading = false;
          _saving = false;
        });
      }
    }
  }

  /// R-04: 未回答の定型フォールバック質問を、ユーザー操作でAIへ聞き直す。
  /// 成功時のみ pendingQuestion を上書き保存し、失敗・キャンセル時は元へロールバックする。
  Future<void> _retryQuestionWithAi() => _changeQuestion();

  Future<void> _changeQuestion({
    bool different = false,
    bool templateOnly = false,
  }) async {
    final previousQuestion = _question;
    if (_busy ||
        _leaving ||
        previousQuestion == null ||
        (different
            ? !_canReplaceQuestion
            : previousQuestion.source != AnswerSource.local)) {
      return;
    }
    final previousPending = _session.pendingQuestion;
    final previousContrarian = _session.contrarianAsked;
    final request = ++_request;
    final position = _session.answers.length;
    setState(() {
      _loading = true;
      _changingQuestion = different;
      _summarizing = false;
      _phase = null;
      _failure = null;
      _retryNotice = null;
    });
    DigQuestion? generated;
    try {
      generated = await _backend.nextQuestion(
        idea: idea,
        history: [for (final s in idea.sessions) ...s.answers],
        templateHistory: [..._session.answers],
        style: widget.store.digStyle,
        viewpoint: _session.viewpoint,
        contrarianDue: contrarianDue(_session),
        templateOnly: templateOnly,
        firstDig: _firstDig(
          excludedQuestion: different ? previousQuestion : null,
        ),
      );
      if (!_current(request)) return;
      if (!different && generated.source == AnswerSource.local) {
        final reason = _backend.fallbackReason(
          hasRemoteKey: widget.store.hasRemoteKey,
          remoteConsent: widget.store.remoteConsent,
        );
        setState(() {
          _question = previousQuestion;
          _retryNotice =
              _backend.lastChatGptError?.message ??
              _backend.lastRemoteError?.message ??
              reason?.message ??
              'AIでの聞き直しができませんでした。このまま定型で続けられます。';
        });
        return;
      }
      // v0.6.7: 固定質問は「別の質問」でも文面が同じで正しい。
      // 失敗扱いにするのは、文面も選択肢も丸ごと前と同じときだけ。
      if (different &&
          _sameQuestion(generated.text, previousQuestion.text) &&
          generated.choices.join() == previousQuestion.choices.join()) {
        setState(() => _retryNotice = '別の質問を用意できませんでした。');
        return;
      }
      _session.pendingQuestion = generated;
      _session.contrarianAsked = previousContrarian || generated.isContrarian;
      if (different) _session.replacedPositions.add(position);
      setState(() {
        _saving = true;
        _loading = false;
      });
      await _persist();
      if (!_current(request)) return;
      _freeCtrl.clear();
      setState(() {
        _question = generated;
        _pulseQuestionId = _pulseIdFor(generated);
        _selectedChoice = null;
        _returnedFromSettings = false;
        _retryNotice = null;
      });
    } on AiCancelled {
      return;
    } catch (_) {
      if (generated != null && identical(_session.pendingQuestion, generated)) {
        _session.pendingQuestion = previousPending;
        _session.contrarianAsked = previousContrarian;
        if (different) _session.replacedPositions.remove(position);
      }
      if (_current(request)) {
        setState(() {
          _question = previousQuestion;
          _retryNotice = different
              ? '別の質問を用意できませんでした。元の質問から続けられます。'
              : 'AIでの聞き直しに失敗しました。元の質問のまま続けられます。';
        });
      }
    } finally {
      if (_current(request)) {
        setState(() {
          _loading = false;
          _saving = false;
          _changingQuestion = false;
        });
      }
    }
  }

  /// 「できた」の灯りは AI が作った質問だけ。定型への切り替えでは灯さない。
  String? _pulseIdFor(DigQuestion? q) =>
      q == null || q.source == AnswerSource.local ? null : q.id;

  /// 未送信の回答。戻る操作で画面が閉じても、同じ質問なら入力を戻す。
  static final Expando<Map<String, ({String free, String? choice})>> _unsent =
      Expando();

  String _unsentKey(DigQuestion q) => '${idea.id}/${_session.id}/${q.id}';

  void _rememberInput() {
    final question = _question;
    if (question == null) return;
    (_unsent[widget.store] ??= {})[_unsentKey(question)] = (
      free: _freeCtrl.text,
      choice: _selectedChoice,
    );
  }

  void _forgetInput(DigQuestion question) =>
      _unsent[widget.store]?.remove(_unsentKey(question));

  void _restoreInput(DigQuestion? question) {
    if (question == null) return;
    final saved = _unsent[widget.store]?[_unsentKey(question)];
    if (saved == null) return;
    _freeCtrl.text = saved.free;
    _selectedChoice = saved.choice;
  }

  bool _sameQuestion(String a, String b) {
    return FirstDigContext.normalize(a) == FirstDigContext.normalize(b);
  }

  Future<void> _answer({bool undecided = false}) async {
    final question = _question;
    if (_busy || _leaving || question == null || (!undecided && !_canAnswer)) {
      return;
    }
    final free = _freeCtrl.text.trim();
    final answer = undecided
        ? 'まだ分からない'
        : (free.isNotEmpty
              ? free
              : _selectedChoice == null
              ? null
              // （推奨）は表示上の目印なので、回答としては保存しない。
              : stripRecommendedMark(_selectedChoice!));
    if (answer == null || answer.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final previousContrarian = _session.contrarianAsked;
    final previousDraft = _session.reviewDraft;
    final wasOpen = _session.reviewOpen;
    final entry = QaEntry(
      questionId: question.id,
      question: question.text,
      answer: answer,
      choices: question.choices,
      contrarian: question.isContrarian,
      source: question.source,
      axis: question.axis,
      undecided: undecided,
    );
    _session.answers.add(entry);
    _session.reviewDraft = null;
    _session.reviewOpen = false;
    if (entry.contrarian) _session.contrarianAsked = true;
    _session.pendingQuestion = null;
    try {
      await _persist();
    } catch (_) {
      _session.answers.remove(entry);
      _session.pendingQuestion = question;
      _session.contrarianAsked = previousContrarian;
      _session.reviewDraft = previousDraft;
      _session.reviewOpen = wasOpen;
      if (mounted && !_leaving) {
        setState(() => _saving = false);
        _showSaveError();
      }
      return;
    }
    if (!mounted || _leaving) return;
    HapticFeedback.lightImpact();
    _forgetInput(question);
    _unsavedDraft = null;
    _freeCtrl.clear();
    setState(() {
      _question = null;
      _selectedChoice = null;
      _saving = false;
      _retryNotice = null;
    });
    if (_backgrounded) {
      if (_atCheckpoint) return;
      setState(() => _failure = '回答を保存しました。続きから再開できます。');
      return;
    }
    if (!_atCheckpoint) {
      await _loadQuestion();
    }
  }

  Future<void> _summarize({bool templateOnly = false}) async {
    if (!canSummarizeSession(_session) || _saving || _leaving || _reviewing) {
      return;
    }
    final request = ++_request;
    final earlierDraft = _session.reviewDraft;
    final cachedDraft = earlierDraft ?? _unsavedDraft;
    final answers = List<QaEntry>.of(_session.answers);
    final input = MemoInput(
      title: idea.title,
      note: idea.note,
      sessionId: _session.id,
      answerCount: answers.length,
    );
    setState(() {
      _summarizing = cachedDraft == null;
      _saving = cachedDraft != null;
      _loading = false;
      _phase = null;
      _failure = null;
      _retryNotice = null;
      _retrySummary = false;
    });
    try {
      final generated =
          cachedDraft?.memo ??
          await _backend.summarize(
            idea: Idea(
              id: idea.id,
              title: input.title,
              note: input.note,
              createdAt: idea.createdAt,
              memos: List.of(idea.memos),
            ),
            history: answers,
            version: idea.memos.length + 1,
            style: widget.store.digStyle,
            templateOnly: templateOnly,
            reviewDraft: true,
          );
      if (!_current(request)) return;
      final draft =
          cachedDraft ??
          MemoDraft(
            revision: DateTime.now().microsecondsSinceEpoch.toString(),
            memo: generated.copyWith(
              input: input,
              openQuestions: generated.openQuestions ?? '',
            ),
          );
      _unsavedDraft = draft;
      setState(() {
        _summarizing = false;
        _saving = true;
      });
      await widget.store.saveMemoDraft(
        ideaId: idea.id,
        sessionId: _session.id,
        expectedRevision: earlierDraft?.revision,
        draft: draft,
        reviewOpen: true,
      );
      if (!_current(request)) {
        try {
          await widget.store.discardMemoDraft(
            ideaId: idea.id,
            sessionId: _session.id,
            revision: draft.revision,
          );
        } catch (_) {
          // すでに別の下書きへ置き換わっているときは、その版を残す。
        }
        _unsavedDraft = null;
        if (mounted) setState(() {});
        return;
      }
      _unsavedDraft = null;
      _reviewEdit = draft.memo;
      if (mounted) {
        setState(() {
          _failure = null;
          _retrySummary = false;
        });
      }
      final failureMessage =
          _backend.lastChatGptError?.message ??
          _backend.lastRemoteError?.message;
      if (failureMessage != null && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(failureMessage)));
      }
    } on AiCancelled {
      return;
    } catch (_) {
      if (_current(request)) {
        setState(() {
          _failure = '企画メモの下書きを保存できませんでした。もう一度お試しください。';
          _retrySummary = true;
        });
      }
    } finally {
      if (_current(request)) {
        setState(() {
          _summarizing = false;
          _saving = false;
        });
      }
    }
  }

  Future<void> _saveReviewEdits({
    bool reviewOpen = true,
    bool force = false,
  }) async {
    final draft = _session.reviewDraft;
    final edited = _reviewEdit;
    if (draft == null ||
        edited == null ||
        (!force &&
            identical(edited, draft.memo) &&
            _session.reviewOpen == reviewOpen)) {
      return;
    }
    await widget.store.saveMemoDraft(
      ideaId: idea.id,
      sessionId: _session.id,
      expectedRevision: draft.revision,
      draft: MemoDraft(revision: draft.revision, memo: edited),
      reviewOpen: reviewOpen,
    );
  }

  Future<void> _flushReviewOnBlur() async {
    if (_saving || _leaving || !_reviewing) return;
    try {
      await _saveReviewEdits();
    } catch (_) {
      if (mounted && _reviewing && !_leaving) _showSaveError();
    }
  }

  Future<void> _returnToQuestions({bool leave = false}) async {
    if (_saving || _leaving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await _saveReviewEdits(reviewOpen: leave, force: true);
      if (!mounted) return;
      if (leave) {
        _leaving = true;
        Navigator.pop(context);
      } else {
        setState(() => _question = _session.pendingQuestion);
      }
    } catch (_) {
      if (!mounted) return;
      if (!leave) {
        _showSaveError();
      } else if (await _confirmDiscardReview() && mounted) {
        _leaving = true;
        Navigator.pop(context);
      }
    } finally {
      if (mounted && !_leaving) setState(() => _saving = false);
    }
    // 確認画面から戻ったのに、出す質問がなくチェックポイントでもない
    // （最低問数に届いていない旧下書き等）場合は、次の質問を用意する。
    if (!leave &&
        mounted &&
        !_leaving &&
        _question == null &&
        !_atCheckpoint &&
        !_reviewing) {
      await _loadQuestion();
    }
  }

  /// 保存に失敗し続けても閉じ込めないための出口。
  Future<bool> _confirmDiscardReview() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('変更を保存できませんでした'),
        content: const Text('破棄して戻ると、直した内容は失われます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('編集を続ける'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('破棄して戻る'),
          ),
        ],
      ),
    );
    return discard ?? false;
  }

  Future<void> _confirmReview() async {
    final draft = _session.reviewDraft;
    final edited = _reviewEdit;
    if (_saving ||
        _leaving ||
        draft == null ||
        edited == null ||
        !edited.canConfirm(idea)) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await widget.store.confirmMemoDraft(
        ideaId: idea.id,
        sessionId: _session.id,
        revision: draft.revision,
        edited: edited,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _showSaveError();
      }
      return;
    }
    if (!mounted) return;
    HapticFeedback.lightImpact();
    _leaving = true;
    if (widget.fromDetail) {
      Navigator.pop(context, true);
    } else {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => DetailScreen(
            store: widget.store,
            idea: idea,
            highlightLatestMemo: true,
          ),
        ),
      );
    }
  }

  void _useTemplate() {
    final summary = _summarizing;
    final changingQuestion = _changingQuestion && _loading;
    _stopGeneration();
    if (summary) {
      _summarize(templateOnly: true);
    } else if (changingQuestion) {
      setState(() {
        _loading = false;
        _changingQuestion = false;
      });
      _changeQuestion(different: true, templateOnly: true);
    } else {
      _loadQuestion(templateOnly: true);
    }
  }

  void _retry() {
    if (_reviewing) {
      setState(() {
        _failure = null;
        _retrySummary = false;
        _saving = false;
        _summarizing = false;
      });
      return;
    }
    if (_retrySummary) {
      _summarize();
    } else {
      _loadQuestion();
    }
  }

  Future<void> _undo() async {
    if (_busy || _leaving) return;
    final previousPending = _session.pendingQuestion;
    final previousContrarian = _session.contrarianAsked;
    final previousDraft = _session.reviewDraft;
    final wasOpen = _session.reviewOpen;
    final removed = undoLastAnswer(_session);
    if (removed == null) return;
    _session.reviewDraft = null;
    _session.reviewOpen = false;
    setState(() => _saving = true);
    try {
      await _persist();
      if (!mounted || _leaving) return;
      _freeCtrl.clear();
      setState(() {
        _selectedChoice = null;
        _question = _session.pendingQuestion;
        _reviewEdit = null;
        _unsavedDraft = null;
        _retryNotice = null;
      });
    } catch (_) {
      _session.answers.add(removed);
      _session.pendingQuestion = previousPending;
      _session.contrarianAsked = previousContrarian;
      _session.reviewDraft = previousDraft;
      _session.reviewOpen = wasOpen;
      if (mounted && !_leaving) _showSaveError();
    } finally {
      if (mounted && !_leaving) setState(() => _saving = false);
    }
  }

  void _showSaveError() {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('変更を保存できませんでした。もう一度お試しください。')));
  }

  Future<bool> _setStyle(DigStyle style) async {
    if (widget.store.digStyle == style) return true;
    if (_busy) return false;
    setState(() => _saving = true);
    try {
      await widget.store.saveDigStyle(style);
      return true;
    } catch (_) {
      return false;
    } finally {
      if (mounted && !_leaving) setState(() => _saving = false);
    }
  }

  Future<bool> _setViewpoint(DigViewpoint viewpoint) async {
    if (_session.viewpoint == viewpoint) return true;
    if (_busy) return false;
    final previous = _session.viewpoint;
    setState(() {
      _session.viewpoint = viewpoint;
      _saving = true;
    });
    try {
      await _persist();
      return true;
    } catch (_) {
      _session.viewpoint = previous;
      return false;
    } finally {
      if (mounted && !_leaving) setState(() => _saving = false);
    }
  }

  Future<void> _openOptionsSheet() async {
    if (_busy ||
        _leaving ||
        _openingSettings ||
        _optionsOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _optionsOpen = true;
    try {
      FocusScope.of(context).unfocus();
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _DigOptionsSheet(
          initialStyle: widget.store.digStyle,
          initialViewpoint: _session.viewpoint,
          onStyleChanged: _setStyle,
          onViewpointChanged: _setViewpoint,
        ),
      );
      if (mounted) setState(() {});
    } finally {
      _optionsOpen = false;
    }
  }

  String _shortStyleLabel(DigStyle style) => switch (style) {
    DigStyle.friend => '友達',
    DigStyle.boss => '上司',
  };

  String _loadingLabel() {
    if (_saving) return '保存しています…';
    if (_summarizing) {
      return switch (_phase) {
        AiPhase.onDevice => '端末AIで企画メモにまとめています…',
        AiPhase.chatGpt => 'ChatGPTで企画メモにまとめています…',
        AiPhase.cloud => 'Geminiで企画メモにまとめています…',
        null => '企画メモにまとめています…',
      };
    }
    return switch (_phase) {
      AiPhase.onDevice => '端末AIで考えています…',
      AiPhase.chatGpt => 'ChatGPTで考えています…',
      AiPhase.cloud => 'Geminiで考えています…',
      null => 'つぎの質問を考えています…',
    };
  }

  Widget _buildReview() {
    final draft = _session.reviewDraft!;
    final edited = _reviewEdit ?? draft.memo;
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_returnToQuestions(leave: true));
      },
      child: GlassBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            leading: BackButton(
              onPressed: _saving ? null : () => _returnToQuestions(leave: true),
            ),
            title: const Text('企画メモを確認'),
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          body: SafeArea(
            top: false,
            child: MemoReviewPane(
              key: ValueKey(draft.revision),
              idea: idea,
              memo: edited,
              busy: _saving,
              canSave: edited.canConfirm(idea),
              onChanged: (memo) => setState(() => _reviewEdit = memo),
              onBlur: () => unawaited(_flushReviewOnBlur()),
              onSave: _confirmReview,
              // v0.6.7: セッションに上限がなくなったので、確認画面から
              // いつでも質問へ戻って深掘りを続けられる。
              onReturnToQuestions: _returnToQuestions,
              onEditLastAnswer: null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_reviewing) return _buildReview();
    final done = _session.answers.length;
    final canSummarize = canSummarizeSession(_session);
    final displaySource = _question?.source ?? _backend.lastSource;
    final fallbackReason = _currentFallbackReason();
    final showSettingsButton =
        (fallbackReason != null && fallbackReason.suggestsSettings) ||
        _backend.lastRemoteError == GeminiFailure.invalidKey ||
        _backend.lastChatGptError != null;
    final showOneTimeGuide =
        showSettingsButton && (!widget.store.keyGuideShown || _guidePrompted);
    if (showOneTimeGuide && !_guidePrompted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeMarkKeyGuideShown(fallbackReason);
      });
    }
    final canRetryAi = _canRetryWithAi();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final canInteract = !_busy && _failure == null;
    final VoidCallback? primaryAction;
    if (!canInteract) {
      primaryAction = null;
    } else if (_atCheckpoint) {
      primaryAction = _loadQuestion;
    } else {
      primaryAction = _question != null && _canAnswer ? _answer : null;
    }

    return PopScope<bool>(
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) return;
        _leaving = true;
        _stopGeneration();
      },
      child: GlassBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: Text(idea.title, overflow: TextOverflow.ellipsis),
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            actions: [
              IconButton(
                tooltip: 'AI設定',
                onPressed: _busy ? null : _openSettings,
                icon: const Icon(Icons.settings_outlined),
              ),
            ],
          ),
          body: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => FocusScope.of(context).unfocus(),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // キーボードや大きな文字で高さが足りないときは、下部操作も
                    // 本文と一緒にスクロールさせる。質問欄の木は変えない。
                    final textScale =
                        MediaQuery.textScalerOf(context).scale(14) / 14;
                    final tight =
                        constraints.maxHeight <
                        240 + 120 * math.max(1.0, textScale);
                    final actions = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 12),
                        // P1-1 #3: ロード中も下部操作枠を維持し、毎問の縦ジャンプを防ぐ。
                        if (_atCheckpoint) ...[
                          PressableScale(
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: kButtonFill,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                              ),
                              onPressed: primaryAction,
                              child: const Text(
                                'もう1問',
                                style: TextStyle(fontSize: 16),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              backgroundColor: accentTonalFill(context),
                              foregroundColor: accentTextColor(context),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                            ),
                            onPressed:
                                !_busy && _failure == null && canSummarize
                                ? () => _summarize()
                                : null,
                            child: const Text('ここまでをまとめる'),
                          ),
                          const SizedBox(height: 2),
                          Center(
                            child: TextButton(
                              onPressed:
                                  !_busy &&
                                      _failure == null &&
                                      canUndoLastAnswer(_session)
                                  ? _undo
                                  : null,
                              child: const Text('1問もどる'),
                            ),
                          ),
                        ] else ...[
                          PressableScale(
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: kButtonFill,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                              ),
                              onPressed: primaryAction,
                              child: const Text(
                                '答える',
                                style: TextStyle(fontSize: 16),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              Flexible(
                                child: TextButton(
                                  onPressed:
                                      !_busy &&
                                          _failure == null &&
                                          canUndoLastAnswer(_session)
                                      ? _undo
                                      : null,
                                  child: const Text('1問もどる'),
                                ),
                              ),
                              Flexible(
                                child: TextButton(
                                  onPressed:
                                      !_busy && _failure == null && canSummarize
                                      ? () => _summarize()
                                      : null,
                                  child: const Text('いったんまとめる'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    );
                    final header = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // R-03: 1行固定最小高さヘッダ（モード／現在値チップ／進捗）。
                        // 留意1・M-01: Flexible + ellipsis と minHeight で狭幅・文字拡大時の溢れを防ぐ。
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Row(
                            children: [
                              if (displaySource != null)
                                Flexible(
                                  child: _ModeBadge(source: displaySource),
                                )
                              else
                                const SizedBox(width: 4),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: _StyleViewpointChip(
                                    label:
                                        '${_shortStyleLabel(widget.store.digStyle)}・${_session.viewpoint.label}',
                                    enabled: !_busy,
                                    onTap: _openOptionsSheet,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              // v0.6.7: 進捗は「◯問」ではなく具体化率で見せる。
                              Text(
                                '具体化率 ${concretenessLabel(done)}',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: accentTextColor(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                        // v0.6.0: コンセプトが決まっているアイデアでは、掘りながら
                        // いつでも見返せるよう上部に小さく固定表示する。
                        if (idea.conceptSet != null) ...[
                          const SizedBox(height: 10),
                          _ConceptStrip(conceptSet: idea.conceptSet!),
                        ],
                        const SizedBox(height: 12),
                      ],
                    );
                    // 高さが足りる間は見出しと操作欄を固定し、足りないときだけ一緒に
                    // スクロールする。key は切り替え時に入力欄を作り直さないため。
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!tight) header,
                        Expanded(
                          key: const ValueKey('dig-body'),
                          child: CustomScrollView(
                            slivers: [
                              if (tight) SliverToBoxAdapter(child: header),
                              // v0.6.7: 具体化率のバーと状態文。固定ヘッダに
                              // 積むと狭い画面で質問欄が潰れるため、本文の
                              // 先頭に置いて一緒にスクロールさせる。
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _ConcretenessBar(
                                        percent: concretenessPercent(done),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        done < minAnswersToSummarize
                                            ? 'あと${minAnswersToSummarize - done}問で企画書にできます'
                                            : concretenessPercent(done) >= 100
                                            ? '具体化率100%。この先も深掘りできます'
                                            : '企画書にできるラインに到達しています',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              KeyedSubtree(
                                key: const ValueKey('dig-content'),
                                child: _contentSliver(
                                  reduceMotion: reduceMotion,
                                  fallbackReason: fallbackReason,
                                  showSettingsButton: showSettingsButton,
                                  canRetryAi: canRetryAi,
                                ),
                              ),
                              if (tight) SliverToBoxAdapter(child: actions),
                            ],
                          ),
                        ),
                        if (!tight) actions,
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _contentSliver({
    required bool reduceMotion,
    required FallbackReason? fallbackReason,
    required bool showSettingsButton,
    required bool canRetryAi,
  }) {
    Widget centered(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: Center(child: child));
    if (_busy) {
      return centered(
        FlowingThinking(
          child: GlassCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const FlowingReducedProgress(),
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    _loadingLabel(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
                if (!_saving && _phase != null) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _useTemplate,
                    child: const Text('定型で続ける'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    if (_failure != null) {
      return centered(
        GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _failure!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, height: 1.6),
              ),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: kButtonFill,
                  foregroundColor: Colors.white,
                ),
                onPressed: _retry,
                child: const Text('再開する'),
              ),
            ],
          ),
        ),
      );
    }
    final question = _question;
    if (question != null) {
      return SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedSwitcher(
              duration: reduceMotion ? Duration.zero : kMotionBase,
              reverseDuration: reduceMotion
                  ? Duration.zero
                  : motionExit(kMotionBase),
              // 意味：因果 ― 答えたから次の質問が来た、が追えるよう
              // 新しい質問は右から小さく滑って入り、前の質問は速く引く。
              transitionBuilder: (child, animation) {
                final curved = CurvedAnimation(
                  parent: animation,
                  curve: kEaseOut,
                );
                return FadeTransition(
                  opacity: curved,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.05, 0),
                      end: Offset.zero,
                    ).animate(curved),
                    child: child,
                  ),
                );
              },
              child: KeyedSubtree(
                key: ValueKey(question.id),
                child: FlowingCompletePulse(
                  play: _pulseQuestionId == question.id,
                  onStarted: () => _pulseQuestionId = null,
                  child: _questionCard(question),
                ),
              ),
            ),
            if (_retryNotice != null ||
                _backend.lastRemoteError != null ||
                _backend.lastChatGptError != null ||
                fallbackReason != null) ...[
              const SizedBox(height: 10),
              _FallbackBanner(
                message:
                    _retryNotice ??
                    _backend.lastChatGptError?.message ??
                    _backend.lastRemoteError?.message ??
                    fallbackReason!.message,
                showSettings: showSettingsButton,
                onOpenSettings: _openSettings,
                showRetryAi: canRetryAi,
                onRetryAi: _retryQuestionWithAi,
              ),
            ],
          ],
        ),
      );
    }
    if (_atCheckpoint) {
      return centered(_OpeningCheckpointCard(answers: _session.answers));
    }
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  Widget _questionCard(DigQuestion q) {
    final quoteEnd =
        q.axis != null &&
            FollowUpFocus.fromQuestionId(q.id) != null &&
            q.text.startsWith('「')
        ? q.text.indexOf('」\n')
        : -1;
    return GlassCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (quoteEnd >= 0) ...[
            Text(
              q.text.substring(0, quoteEnd + 1),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
          ],
          Text(
            quoteEnd >= 0 ? q.text.substring(quoteEnd + 2) : q.text,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final c in q.choices) ...[
                ChoiceRow(
                  label: c,
                  selected: _selectedChoice == c,
                  // 推奨の選択肢は枠をアクセント色にして目立たせる。
                  recommended: isRecommendedChoice(c),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _selectedChoice = _selectedChoice == c ? null : c;
                      if (_selectedChoice != null) _freeCtrl.clear();
                    });
                    _rememberInput();
                  },
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _freeCtrl,
            maxLines: 3,
            minLines: 1,
            style: const TextStyle(fontSize: 15),
            decoration: glassInputDecoration(
              context,
              hintText: '自分の言葉で書いても大丈夫です',
            ),
            onChanged: (_) {
              setState(() {
                if (_freeCtrl.text.trim().isNotEmpty) _selectedChoice = null;
              });
              _rememberInput();
            },
          ),
          if (_openingTurn) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => _answer(undecided: true),
                  child: const Text('まだ分からない'),
                ),
                if (_canReplaceQuestion)
                  TextButton(
                    onPressed: () => _changeQuestion(different: true),
                    child: const Text('別の質問'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 回答の選択肢（v0.6.9）。ChoiceChip は長い文を1行で見切ってしまうため、
/// 全文が折り返して全部読める行型にした。推奨はアクセント枠、選択中は
/// トーナル背景＋チェックで示す。
class ChoiceRow extends StatelessWidget {
  final String label;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  const ChoiceRow({
    super.key,
    required this.label,
    required this.selected,
    required this.recommended,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentTextColor(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? accentTonalFill(context) : barTrackColor(context),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              // 推奨は「（推奨）」の文字だけで示し、枠では目立たせない
              // （本人の指示 2026-12-07）。色枠は「選択中」だけに使う。
              border: Border.all(
                color: selected ? accent : Colors.transparent,
                width: 1.2,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      fontWeight: selected
                          ? FontWeight.w600
                          : FontWeight.normal,
                      color: selected ? accent : null,
                    ),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.check_circle, size: 20, color: accent),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// v0.6.0: 深掘り中にコンセプトとピラーを見返すための細い帯。
/// 圧迫しないよう、コンセプト1行＋ピラーは小さな文字で並べる。
class _ConceptStrip extends StatelessWidget {
  final ConceptSet conceptSet;
  const _ConceptStrip({required this.conceptSet});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.lightbulb_outline, size: 15),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  conceptSet.concept,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            conceptSet.pillars
                .asMap()
                .entries
                .map((e) => '${e.key + 1}. ${e.value}')
                .join('　'),
            style: TextStyle(fontSize: 12, height: 1.5, color: muted),
          ),
        ],
      ),
    );
  }
}

/// 具体化率の細いバー（v0.6.7）。増えるときだけ静かに伸びる。
class _ConcretenessBar extends StatelessWidget {
  final double percent;
  const _ConcretenessBar({required this.percent});

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: Container(
        height: 6,
        color: kAccent.withValues(alpha: 0.18),
        child: LayoutBuilder(
          builder: (context, constraints) => Align(
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: reduced ? Duration.zero : kMotionSlow,
              curve: kEaseOut,
              width: constraints.maxWidth * (percent.clamp(0, 100) / 100),
              height: 6,
              decoration: BoxDecoration(
                color: kAccent,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OpeningCheckpointCard extends StatelessWidget {
  final List<QaEntry> answers;
  const _OpeningCheckpointCard({required this.answers});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return GlassCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                size: 20,
                color: accentTextColor(context),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'ここまでの回答を保存しました',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          if (answers.isNotEmpty) ...[
            const SizedBox(height: 14),
            for (final a in answers)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Q: ${a.question}',
                      style: TextStyle(fontSize: 12, color: muted, height: 1.4),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'A: ${a.answer}',
                      style: const TextStyle(fontSize: 14, height: 1.5),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 4),
          Text(
            'もう1問続けるか、ここで企画メモにまとめられます。',
            style: TextStyle(fontSize: 13, color: muted, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _StyleViewpointChip extends StatelessWidget {
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  const _StyleViewpointChip({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accentText = accentTextColor(context);
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: '掘り方と視点を変更。現在：$label',
      child: ExcludeSemantics(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(99),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Center(
                widthFactor: 1,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: barTrackColor(context),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: enabled
                                ? accentText
                                : accentText.withValues(alpha: 0.45),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.arrow_drop_down,
                        size: 16,
                        color: enabled
                            ? accentText
                            : accentText.withValues(alpha: 0.45),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DigOptionsSheet extends StatefulWidget {
  final DigStyle initialStyle;
  final DigViewpoint initialViewpoint;
  final Future<bool> Function(DigStyle) onStyleChanged;
  final Future<bool> Function(DigViewpoint) onViewpointChanged;
  const _DigOptionsSheet({
    required this.initialStyle,
    required this.initialViewpoint,
    required this.onStyleChanged,
    required this.onViewpointChanged,
  });

  @override
  State<_DigOptionsSheet> createState() => _DigOptionsSheetState();
}

class _DigOptionsSheetState extends State<_DigOptionsSheet> {
  late DigStyle _style = widget.initialStyle;
  late DigViewpoint _viewpoint = widget.initialViewpoint;
  bool _saving = false;
  String? _error;

  Future<void> _selectStyle(DigStyle style) async {
    if (_saving || _style == style) return;
    final previous = _style;
    setState(() {
      _style = style;
      _saving = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await widget.onStyleChanged(style);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) {
        _style = previous;
        _error = '変更を保存できませんでした。もう一度お試しください。';
      }
    });
  }

  Future<void> _selectViewpoint(DigViewpoint viewpoint) async {
    if (_saving || _viewpoint == viewpoint) return;
    final previous = _viewpoint;
    setState(() {
      _viewpoint = viewpoint;
      _saving = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await widget.onViewpointChanged(viewpoint);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) {
        _viewpoint = previous;
        _error = '変更を保存できませんでした。もう一度お試しください。';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return PopScope(
      canPop: !_saving,
      child: GlassSheetSurface(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '掘り方・視点',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            const Text(
              '掘り方',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final s in DigStyle.values)
                  ChoiceChip(
                    label: Text(s.label),
                    selected: _style == s,
                    onSelected: _saving ? null : (_) => _selectStyle(s),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '視点',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final v in DigViewpoint.values)
                  ChoiceChip(
                    label: Text(v.label),
                    selected: _viewpoint == v,
                    selectedColor: kAccent.withValues(alpha: 0.35),
                    onSelected: _saving ? null : (_) => _selectViewpoint(v),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '変更は次の質問から反映されます。',
              style: TextStyle(fontSize: 13, color: muted),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FallbackBanner extends StatelessWidget {
  final String message;
  final bool showSettings;
  final VoidCallback onOpenSettings;
  final bool showRetryAi;
  final VoidCallback onRetryAi;
  const _FallbackBanner({
    required this.message,
    required this.showSettings,
    required this.onOpenSettings,
    required this.showRetryAi,
    required this.onRetryAi,
  });

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final accentText = accentTextColor(context);
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: TextStyle(fontSize: 13, color: muted, height: 1.5),
          ),
          if (showSettings || showRetryAi) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                if (showRetryAi)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundColor: accentText,
                    ),
                    onPressed: onRetryAi,
                    child: const Text('AIで聞き直す'),
                  ),
                if (showSettings)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundColor: accentText,
                    ),
                    onPressed: onOpenSettings,
                    child: const Text('設定を開く'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 現在のモードを示す小さなバッジ（K1）。常時表示する。
class _ModeBadge extends StatelessWidget {
  final AnswerSource source;
  const _ModeBadge({required this.source});

  @override
  Widget build(BuildContext context) {
    final isAi = source != AnswerSource.local;
    final fullLabel = source.label;
    final accentText = accentTextColor(context);
    return Semantics(
      container: true,
      label: '現在のモード: $fullLabel',
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isAi ? accentTonalFill(context) : barTrackColor(context),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isAi ? Icons.auto_awesome : Icons.list_alt_outlined,
                size: 14,
                color: accentText,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  fullLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: accentText,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
