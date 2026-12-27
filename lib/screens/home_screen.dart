import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_config.dart';
import '../models.dart';
import '../store.dart';
import '../widgets/glass.dart';
import '../widgets/soundprint.dart';
import '../widgets/motion.dart';
import 'archive_screen.dart';
import 'detail_screen.dart';
import 'dig_screen.dart';
import 'recovery_screen.dart';
import 'settings_screen.dart';

/// S1 ストック一覧（ホーム）。アイデアごとの音紋を表示。
class HomeScreen extends StatelessWidget {
  final IdeaStore store;
  const HomeScreen({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return GlassBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              AppConfig.appName,
              maxLines: 1,
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
            ),
          ),
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          actions: [
            AnimatedBuilder(
              animation: store,
              builder: (context, _) {
                final count = store.archivedIdeas.length;
                final label = count == 0 ? 'アーカイブ' : 'アーカイブ $count件';
                void openArchive() {
                  if (!store.loaded ||
                      ModalRoute.of(context)?.isCurrent != true) {
                    return;
                  }
                  Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ArchiveScreen(store: store),
                    ),
                  );
                }

                return Semantics(
                  label: label,
                  button: true,
                  onTap: store.loaded ? openArchive : null,
                  excludeSemantics: true,
                  child: IconButton(
                    tooltip: label,
                    onPressed: store.loaded ? openArchive : null,
                    icon: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const Icon(Icons.archive_outlined),
                        if (count > 0)
                          Positioned(
                            right: -10,
                            top: -6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: kButtonFill,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                '$count',
                                style: const TextStyle(
                                  color: kButtonInk,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            AnimatedBuilder(
              animation: store,
              builder: (context, _) => IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: '設定',
                onPressed: store.loaded
                    ? () {
                        if (ModalRoute.of(context)?.isCurrent != true) return;
                        Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => SettingsScreen(store: store),
                          ),
                        );
                      }
                    : null,
              ),
            ),
          ],
        ),
        body: AnimatedBuilder(
          animation: store,
          builder: (context, _) {
            if (!store.loaded) {
              if (store.loadError case final error?) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: GlassCard(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            error,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: store.load,
                            child: const Text('再読み込み'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              return const Center(child: CircularProgressIndicator());
            }
            final ideas = store.visibleIdeas;
            if (ideas.isEmpty) {
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 32, 24, 100),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Soundprint(height: 120, animate: true),
                      const SizedBox(height: 12),
                      Text(
                        'アイデアを1行で',
                        style: Theme.of(context).textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      const _EmptyFlowHint(),
                      if (store.ideasRecoveryNotice case final notice?) ...[
                        const SizedBox(height: 16),
                        _RecoveryNoticeBanner(
                          notice: notice,
                          onRestore: _restoreAction(context),
                          onDismiss: _dismissAction(),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            }
            final recovery = store.ideasRecoveryNotice;
            return ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              itemCount: ideas.length + (recovery == null ? 0 : 1),
              itemBuilder: (context, i) {
                if (recovery != null && i == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _RecoveryNoticeBanner(
                      notice: recovery,
                      onRestore: _restoreAction(context),
                      onDismiss: _dismissAction(),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _IdeaCard(
                    store: store,
                    idea: ideas[i - (recovery == null ? 0 : 1)],
                  ),
                );
              },
            );
          },
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        floatingActionButton: AnimatedBuilder(
          animation: store,
          builder: (context, _) => PressableScale(
            child: SizedBox(
              width: (MediaQuery.sizeOf(context).width - 48).clamp(
                240.0,
                440.0,
              ),
              child: FloatingActionButton.extended(
                elevation: 0,
                shape: const StadiumBorder(),
                backgroundColor: kButtonFill,
                foregroundColor: kButtonInk,
                onPressed: store.loaded ? () => _showQuickAdd(context) : null,
                icon: const Icon(Icons.add),
                label: const Text('アイデアを追加'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  VoidCallback? _restoreAction(BuildContext context) {
    if (!store.recoveryPending || !store.ideasWritable) return null;
    return () {
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => RecoveryScreen(store: store)),
      );
    };
  }

  VoidCallback? _dismissAction() {
    if (store.recoveryPending || !store.ideasWritable) return null;
    return store.dismissRecoveryNotice;
  }

  Future<void> _showQuickAdd(BuildContext context) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      // 下フリックは PopScope を通らず保存中でも閉じてしまうため使わない。
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => _QuickAddSheet(store: store),
    );
  }
}

class _RecoveryNoticeBanner extends StatelessWidget {
  final String notice;
  final VoidCallback? onDismiss;
  final VoidCallback? onRestore;
  const _RecoveryNoticeBanner({
    required this.notice,
    this.onDismiss,
    this.onRestore,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline,
            size: 18,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(notice, style: const TextStyle(fontSize: 13, height: 1.5)),
                if (onRestore != null)
                  TextButton(
                    onPressed: onRestore,
                    child: const Text('退避した内容を戻す'),
                  ),
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              tooltip: '通知を閉じる',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: onDismiss,
              icon: const Icon(Icons.close, size: 18),
            ),
        ],
      ),
    );
  }
}

class _QuickAddSheet extends StatefulWidget {
  final IdeaStore store;
  const _QuickAddSheet({required this.store});

  @override
  State<_QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<_QuickAddSheet> {
  /// 保存前に閉じた入力。次にシートを開いたとき戻す。
  static final Expando<(String, String)> _unsent = Expando();

  late final _title = TextEditingController(text: _unsent[widget.store]?.$1);
  late final _note = TextEditingController(text: _unsent[widget.store]?.$2);
  bool _stored = false;
  bool _saving = false;
  bool _savingDig = false;
  String? _error;

  Future<void> _save({bool dig = false}) async {
    if (_saving || _title.text.trim().isEmpty) return;
    setState(() {
      _saving = true;
      _savingDig = dig;
      _error = null;
    });
    try {
      final idea = await widget.store.addIdea(_title.text, _note.text);
      _stored = true;
      _unsent[widget.store] = null;
      HapticFeedback.lightImpact();
      if (!mounted) return;
      final navigator = Navigator.of(context);
      // シートの入力欄のフォーカスを外してから閉じる。残っていると
      // 深掘り画面でキーボードが開いたままになり、最初の質問が隠れる。
      FocusManager.instance.primaryFocus?.unfocus();
      if (ModalRoute.of(context)?.isCurrent == true) {
        navigator.pop();
      }
      if (dig) {
        // いちばん大事なのはホリホリ。保存してそのまま深掘りへ進む。
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => DigScreen(store: widget.store, idea: idea),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存できませんでした。入力内容を残しています。';
        });
      }
    }
  }

  @override
  void dispose() {
    if (!_stored) _unsent[widget.store] = (_title.text, _note.text);
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_saving,
    child: GlassSheetSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              tooltip: '閉じる',
              onPressed: _saving ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ),
          TextField(
            controller: _title,
            autofocus: true,
            enabled: !_saving,
            maxLines: 2,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            style: const TextStyle(fontSize: 17),
            decoration: glassInputDecoration(
              context,
              hintText: '例：散歩中の発見を残すアプリ',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _note,
            enabled: !_saving,
            maxLines: 4,
            minLines: 1,
            style: const TextStyle(fontSize: 14),
            decoration: glassInputDecoration(context, hintText: 'メモ（任意）'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              // ストックは静かに。主役は右の「深掘りする」。
              Expanded(
                flex: 2,
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    backgroundColor: accentTonalFill(context),
                    foregroundColor: accentTextColor(context),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  onPressed: _saving || _title.text.trim().isEmpty
                      ? null
                      : () => _save(),
                  child: Text(_saving && !_savingDig ? '保存中…' : '保存する'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 3,
                child: PressableScale(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: kButtonFill,
                      foregroundColor: kButtonInk,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    onPressed: _saving || _title.text.trim().isEmpty
                        ? null
                        : () => _save(dig: true),
                    child: Text(_saving && _savingDig ? '保存中…' : '深掘りする'),
                  ),
                ),
              ),
            ],
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 8),
            Text(
              error,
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

class _IdeaCard extends StatelessWidget {
  final IdeaStore store;
  final Idea idea;
  const _IdeaCard({required this.store, required this.idea});

  void _open(BuildContext context, Widget screen) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.push<void>(context, MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final stage = idea.stage;
    final resumable = idea.resumableSession;
    final isReviewPending =
        resumable?.reviewOpen == true && resumable?.reviewDraft != null;
    final digLabel = isReviewPending
        ? '下書きを確認'
        : resumable != null
        ? 'つづきを掘る'
        : idea.memos.isNotEmpty
        ? 'もっと深掘り'
        : '深掘り';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _open(context, DetailScreen(store: store, idea: idea)),
        child: OceanRow(
          child: Row(
            children: [
              SizedBox(
                width:
                    MediaQuery.sizeOf(context).width < 400 ||
                        MediaQuery.textScalerOf(context).scale(17) > 20
                    ? 70
                    : 98,
                child: Soundprint(idea: idea, height: 90),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            idea.title,
                            style: const TextStyle(
                              fontSize: 17,
                              height: 1.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const Icon(Icons.chevron_right, size: 18),
                      ],
                    ),
                    // 題名の奥にある「なぜ」を、本人の言葉のまま添える。
                    if (idea.originWords.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '「${idea.originWords}」',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    GrowthBar(value: idea.growthValue, stage: stage),
                    const SizedBox(height: 6),
                    OverflowBar(
                      alignment: MainAxisAlignment.spaceBetween,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 8,
                      children: [
                        Text(
                          isReviewPending
                              ? '下書き'
                              : resumable != null
                              ? '深掘り中'
                              : idea.memos.isNotEmpty
                              ? '企画メモ'
                              : 'ひとこと',
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            backgroundColor: accentTonalFill(context),
                            foregroundColor: accentTextColor(context),
                          ),
                          onPressed: () => _open(
                            context,
                            DigScreen(store: store, idea: idea),
                          ),
                          icon: Icon(
                            isReviewPending
                                ? Icons.fact_check_outlined
                                : Icons.chat_bubble_outline,
                            size: 18,
                          ),
                          label: Text(digLabel),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyFlowHint extends StatelessWidget {
  const _EmptyFlowHint();

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final vertical =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(13) > 13;
    Widget step(IconData icon, String text) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: muted),
        const SizedBox(width: 4),
        Flexible(
          child: Text(text, style: TextStyle(fontSize: 13, color: muted)),
        ),
      ],
    );
    final arrow = ExcludeSemantics(
      child: Icon(
        vertical ? Icons.arrow_downward : Icons.arrow_forward,
        size: 14,
        color: muted,
      ),
    );
    return Flex(
      direction: vertical ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        step(Icons.edit_note_outlined, '1行メモ'),
        arrow,
        step(Icons.chat_bubble_outline, '質問に答える'),
        arrow,
        step(Icons.description_outlined, '企画メモ'),
      ],
    );
  }
}
