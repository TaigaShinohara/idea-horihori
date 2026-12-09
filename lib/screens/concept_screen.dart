import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../ai_backend.dart';
import '../models.dart';
import '../store.dart';
import '../widgets/flowing.dart';
import '../widgets/glass.dart';

/// v0.6.0: コンセプト＋コアピラー3つの定義・編集画面。
///
/// 企画メモができたアイデアに対して、AIの下書きを土台に本人が直して確定する。
/// 保存したコンセプトは以降の深掘り（質問生成・まとめ）のプロンプトと
/// 深掘り画面の表示に使われ、アイデアがぶれないようにする。
class ConceptScreen extends StatefulWidget {
  final IdeaStore store;
  final Idea idea;
  const ConceptScreen({super.key, required this.store, required this.idea});

  @override
  State<ConceptScreen> createState() => _ConceptScreenState();
}

class _ConceptScreenState extends State<ConceptScreen>
    with WidgetsBindingObserver {
  late final ResilientBackend _backend;
  final _conceptController = TextEditingController();
  final _pillarControllers = List.generate(3, (_) => TextEditingController());
  AiPhase? _phase;
  bool _loading = false;
  bool _saving = false;
  String? _error;
  AnswerSource? _draftSource;

  /// 最後に保存済みの値か AI の下書きで埋めた内容。ここから変われば手修正あり。
  List<String> _baseline = const ['', '', '', ''];
  bool _confirming = false;

  List<String> get _fields => [
    _conceptController.text,
    for (final c in _pillarControllers) c.text,
  ];

  bool get _dirty => !listEquals(_fields, _baseline);

  Idea get idea => widget.idea;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _backend = widget.store.backend()
      ..onPhase = (phase) {
        if (mounted) setState(() => _phase = phase);
      };
    final existing = idea.conceptSet;
    if (existing != null) {
      _fill(existing);
    } else {
      // 企画メモができていれば、開いた直後にAIの下書きを作る（失敗時は定型に倒れる）。
      // メモ前はタイトルしか材料がなく下書きが貧弱になるので、空欄から自分の言葉で書く。
      if (idea.memos.isNotEmpty) unawaited(_generate());
    }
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
    _conceptController.dispose();
    for (final c in _pillarControllers) {
      c.dispose();
    }
    _backend.dispose();
    super.dispose();
  }

  void _fill(ConceptSet set) {
    _conceptController.text = set.concept;
    for (var i = 0; i < 3; i++) {
      _pillarControllers[i].text = i < set.pillars.length ? set.pillars[i] : '';
    }
    _draftSource = set.source;
    _baseline = _fields;
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    if (_confirming) return false;
    _confirming = true;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('編集を続ける'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        ),
      );
      return ok ?? false;
    } finally {
      _confirming = false;
    }
  }

  Future<void> _regenerate() async {
    if (_dirty) {
      final ok = await _confirm(
        title: '作り直しますか？',
        message: '直した内容は、新しい下書きに置き換わります。',
        action: '作り直す',
      );
      if (!ok || !mounted) return;
    }
    await _generate();
  }

  Future<void> _confirmLeave() async {
    if (_saving) return;
    final ok = await _confirm(
      title: '編集内容を破棄しますか？',
      message: '保存していない内容は失われます。',
      action: '破棄する',
    );
    if (ok && mounted) Navigator.pop(context);
  }

  Future<void> _generate() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _phase = null;
    });
    try {
      final draft = await _backend.draftConcept(idea: idea);
      if (!mounted) return;
      setState(() {
        _fill(draft);
        _error = _backend.lastChatGptError?.message;
      });
    } on AiCancelled {
      if (!mounted) return;
      setState(() => _error = '下書きづくりを中断しました。');
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '下書きを作れませんでした。通信状態を確認して、もう一度お試しください。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _loadingLabel() => switch (_phase) {
    AiPhase.onDevice => '端末AIでコンセプトを考えています…',
    AiPhase.chatGpt => 'ChatGPTでコンセプトを考えています…',
    AiPhase.cloud => 'Geminiでコンセプトを考えています…',
    null => 'コンセプトを考えています…',
  };

  bool get _canSave {
    if (_loading || _saving) return false;
    if (_conceptController.text.trim().isEmpty) return false;
    return _pillarControllers.every((c) => c.text.trim().isNotEmpty);
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() => _saving = true);
    final previous = idea.conceptSet;
    idea.conceptSet = ConceptSet(
      concept: _conceptController.text.trim(),
      pillars: [for (final c in _pillarControllers) c.text.trim()],
      updatedAt: DateTime.now(),
      source: _draftSource,
    );
    try {
      await widget.store.updateIdea(idea);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (_) {
      idea.conceptSet = previous;
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('保存できませんでした。もう一度お試しください。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<bool>(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmLeave());
      },
      child: GlassBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('コンセプト'),
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          body: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Text(
                  '「${idea.title}」の芯を決めます。保存したコンセプトとピラーは、これからの深掘りの質問とまとめに使われます。',
                  style: const TextStyle(fontSize: 14, height: 1.6),
                ),
                if (idea.memos.isEmpty && idea.conceptSet == null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '企画メモができる前なので、AIの下書きはありません。例：コンセプト「一人暮らしの夜でも、3分で作れる晩ごはんが決まる」／柱「材料は家にあるものだけ」。あとから直せます。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                if (_loading)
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
                        ],
                      ),
                    ),
                  )
                else ...[
                  // 失敗や中断でも、入力と保存はそのまま使えるようにする。
                  if (_error != null) ...[
                    GlassCard(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 14, height: 1.6),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            onPressed: _regenerate,
                            child: const Text('もう一度試す'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  const Text(
                    'コンセプト',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    label: 'コンセプト',
                    child: TextField(
                      controller: _conceptController,
                      maxLines: 3,
                      minLines: 1,
                      maxLength: 120,
                      decoration: const InputDecoration(
                        hintText: '誰に・何を届ける企画か、1文で',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < 3; i++) ...[
                    Text(
                      'コアピラー ${i + 1}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      label: 'コアピラー ${i + 1}',
                      child: TextField(
                        controller: _pillarControllers[i],
                        maxLines: 2,
                        minLines: 1,
                        maxLength: 60,
                        decoration: const InputDecoration(
                          hintText: 'コンセプトを支える柱を短く',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_draftSource != null) ...[
                    Text(
                      '下書き: ${_draftSource!.label}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  OutlinedButton.icon(
                    onPressed: _regenerate,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('AIに作り直してもらう'),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: kButtonFill,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    onPressed: _canSave ? _save : null,
                    child: Text(_saving ? '保存中…' : '保存する'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
