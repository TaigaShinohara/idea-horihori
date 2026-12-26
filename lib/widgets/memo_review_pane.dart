import 'package:flutter/material.dart';

import '../models.dart';
import 'glass.dart';
import 'memo_input_view.dart';

typedef _ReviewField = ({TextEditingController controller, FocusNode focus});

/// 保存前の確認画面（v0.7.0で「企画書」レイアウトへ作り替え）。
///
/// 役割は編集フォームではなく、企画を読むための文書。キャッチコピー
/// （またはコンセプト）を特大・太字・色付きの見出しにし、「何を作る」を
/// リード文、誰に／なぜ／どうやってを見出し＋本文、「次の一歩」を
/// 塗りカード、「未確認のこと」を末尾に静かに置く。
/// 編集は従来どおり可能で、各セクションをタップするとその場が入力欄に
/// 切り替わる（フォーカスが外れたら文書表示に戻る）。
/// 下書きを作り直したときは呼び出し側でキーを変える。
class MemoReviewPane extends StatefulWidget {
  const MemoReviewPane({
    super.key,
    required this.idea,
    required this.memo,
    required this.busy,
    required this.canSave,
    required this.onChanged,
    required this.onBlur,
    required this.onSave,
    this.onReturnToQuestions,
    this.onEditLastAnswer,
  });

  final Idea idea;
  final PlanMemo memo;
  final bool busy;
  final bool canSave;
  final ValueChanged<PlanMemo> onChanged;
  final VoidCallback onBlur;
  final VoidCallback onSave;
  final VoidCallback? onReturnToQuestions;
  final VoidCallback? onEditLastAnswer;

  @override
  State<MemoReviewPane> createState() => _MemoReviewPaneState();
}

class _MemoReviewPaneState extends State<MemoReviewPane> {
  late final _catch = _createField('catch', widget.memo.catchCopy);
  late final _what = _createField('what', widget.memo.what);
  late final _who = _createField('who', widget.memo.who);
  late final _why = _createField('why', widget.memo.why);
  late final _how = _createField('how', widget.memo.how);
  late final _features = _createField('features', widget.memo.features);
  late final _scope = _createField('scope', widget.memo.scope);
  late final _openQuestions = _createField(
    'open',
    widget.memo.openQuestions ?? '',
  );
  late final _nextStep = _createField('step', widget.memo.nextStep);

  /// いま入力欄になっているセクションのキー。null は全て文書表示。
  String? _editing;

  _ReviewField _createField(String key, String text) {
    final focus = FocusNode();
    var hadFocus = false;
    focus.addListener(() {
      final hasFocus = focus.hasFocus;
      final blurred = hadFocus && !hasFocus;
      hadFocus = hasFocus;
      if (blurred && mounted) {
        widget.onBlur();
        if (_editing == key) setState(() => _editing = null);
      }
    });
    return (controller: TextEditingController(text: text), focus: focus);
  }

  @override
  void dispose() {
    for (final field in [
      _catch,
      _what,
      _who,
      _why,
      _how,
      _features,
      _scope,
      _openQuestions,
      _nextStep,
    ]) {
      field.focus.dispose();
      field.controller.dispose();
    }
    super.dispose();
  }

  void _emitChanges() {
    widget.onChanged(
      widget.memo.copyWith(
        catchCopy: _catch.controller.text,
        what: _what.controller.text,
        who: _who.controller.text,
        why: _why.controller.text,
        how: _how.controller.text,
        features: _features.controller.text,
        scope: _scope.controller.text,
        openQuestions: _openQuestions.controller.text,
        nextStep: _nextStep.controller.text,
      ),
    );
  }

  void _startEdit(String key, _ReviewField field) {
    if (widget.busy) return;
    setState(() => _editing = key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) field.focus.requestFocus();
    });
  }

  Widget _input(String label, _ReviewField field, {String? hintText}) {
    return TextField(
      controller: field.controller,
      focusNode: field.focus,
      enabled: !widget.busy,
      autofocus: true,
      // 行数上限でテキストが隠れないよう、全文が見える高さまで伸びる
      // （画面側はスクロールで追える）。
      minLines: 1,
      maxLines: null,
      onChanged: (_) => _emitChanges(),
      onTapOutside: (_) => field.focus.unfocus(),
      decoration: glassInputDecoration(
        context,
        labelText: label,
        hintText: hintText,
      ),
    );
  }

  /// タップで編集に入れる、文書表示の1ブロック。
  Widget _tappable({
    required String keyName,
    required _ReviewField field,
    required String label,
    required Widget child,
  }) {
    return Semantics(
      button: true,
      label: '$labelを編集',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: widget.busy ? null : () => _startEdit(keyName, field),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: child,
        ),
      ),
    );
  }

  /// 空欄セクション用の、静かな「書く」タイル。
  Widget _emptyTile({
    required String keyName,
    required _ReviewField field,
    required String text,
  }) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return _tappable(
      keyName: keyName,
      field: field,
      label: text,
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 14, height: 1.5, color: muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeading(String label, {String? subtitle, Color? color}) {
    final heading = Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.bold,
        letterSpacing: 1.2,
        color: color ?? accentTextColor(context),
      ),
    );
    if (subtitle == null || subtitle.isEmpty) return heading;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        heading,
        Text(subtitle, style: TextStyle(fontSize: 12, color: muted)),
      ],
    );
  }

  /// 見出し＋本文のセクション（なぜ／誰に／どうやって／主な機能と使い方／こだわりとやらないこと／未確認のこと）。
  Widget _section({
    required String keyName,
    required _ReviewField field,
    required String label,
    required String emptyText,
    String? subtitle,
    String? hintText,
    bool mutedBody = false,
  }) {
    if (_editing == keyName) return _input(label, field, hintText: hintText);
    final theme = Theme.of(context);
    final text = field.controller.text.trim();
    if (text.isEmpty) {
      return _emptyTile(keyName: keyName, field: field, text: emptyText);
    }
    final bodyColor = mutedBody
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onSurface;
    return _tappable(
      keyName: keyName,
      field: field,
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading(
            label,
            subtitle: subtitle,
            color: mutedBody ? theme.colorScheme.onSurfaceVariant : null,
          ),
          const SizedBox(height: 6),
          Text(
            text,
            style: TextStyle(fontSize: 16, height: 1.75, color: bodyColor),
          ),
        ],
      ),
    );
  }

  /// 一番上の見出し（コンセプト or キャッチコピー）。
  Widget _headline() {
    final concept = widget.idea.conceptSet?.concept.trim() ?? '';
    final catchText = _catch.controller.text.trim();
    final accent = accentTextColor(context);
    final children = <Widget>[];
    if (concept.isNotEmpty) {
      children.addAll([
        _sectionHeading('コンセプト'),
        const SizedBox(height: 6),
        Semantics(
          header: true,
          child: Text(
            concept,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              height: 1.45,
              color: accent,
            ),
          ),
        ),
      ]);
      // コンセプトがある場合、キャッチコピーは一段小さい見出しとして添える。
      if (_editing == 'catch') {
        children.addAll([
          const SizedBox(height: 14),
          _input('キャッチコピー', _catch),
        ]);
      } else if (catchText.isNotEmpty) {
        children.addAll([
          const SizedBox(height: 14),
          _tappable(
            keyName: 'catch',
            field: _catch,
            label: 'キャッチコピー',
            child: Text(
              catchText,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                height: 1.5,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ]);
      } else {
        children.addAll([
          const SizedBox(height: 10),
          _emptyTile(keyName: 'catch', field: _catch, text: 'キャッチコピーを足す'),
        ]);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      );
    }
    // コンセプトもキャッチコピーも無いときは、本人の題名を顔にする。
    // 空の「書いて」が最初に来ると、まとめたあとに宿題に見える。
    if (_editing == 'catch') return _input('キャッチコピー', _catch);
    if (catchText.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              widget.idea.title,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                height: 1.45,
                color: accent,
              ),
            ),
          ),
          const SizedBox(height: 8),
          _emptyTile(keyName: 'catch', field: _catch, text: 'キャッチコピーを足す'),
        ],
      );
    }
    return _tappable(
      keyName: 'catch',
      field: _catch,
      label: 'キャッチコピー',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading('キャッチコピー'),
          const SizedBox(height: 6),
          Semantics(
            header: true,
            child: Text(
              catchText,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                height: 1.45,
                color: accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 「何を作る」は企画の概要としてリード位置に置く。
  Widget _lead() {
    if (_editing == 'what') {
      return _input('何を作る', _what, hintText: '例：1行メモからAIとの対話で詳細な企画書に育てるアプリ');
    }
    final text = _what.controller.text.trim();
    if (text.isEmpty) {
      return _emptyTile(keyName: 'what', field: _what, text: '何を作るか（空欄）');
    }
    return _tappable(
      keyName: 'what',
      field: _what,
      label: '何を作る',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading('何を作る', subtitle: '企画の概要'),
          const SizedBox(height: 6),
          Text(
            text,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w500,
              height: 1.72,
            ),
          ),
        ],
      ),
    );
  }

  /// 「次の一歩」は塗りカードで目立たせる。
  Widget _nextStepCard() {
    if (_editing == 'step') {
      return _input('次に試すこと', _nextStep, hintText: '例：まず紙やメモで1回試してみる');
    }
    final text = _nextStep.controller.text.trim();
    if (text.isEmpty) {
      return _emptyTile(keyName: 'step', field: _nextStep, text: '次の一歩（空欄）');
    }
    return Semantics(
      button: true,
      label: '次の一歩を編集',
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: widget.busy ? null : () => _startEdit('step', _nextStep),
        child: Container(
          decoration: BoxDecoration(
            color: kButtonFill,
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '次の一歩',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                  color: kAccentDeep,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                text,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  height: 1.6,
                  color: kButtonInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final returnToQuestions = widget.onReturnToQuestions;
    final editLastAnswer = widget.onEditLastAnswer;
    final intro = switch (widget.memo.source) {
      AnswerSource.local || null => '下書きを企画メモにまとめました。タップすると直せます。',
      _ => 'AIがまとめた企画メモです。タップすると直せます。',
    };
    final openEmpty =
        _openQuestions.controller.text.trim().isEmpty && _editing != 'open';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '企画メモ',
                      style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 2,
                        color: muted,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (widget.memo.source case final source?)
                      Expanded(
                        child: Text(
                          source.label,
                          textAlign: TextAlign.end,
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                      )
                    else
                      const Spacer(),
                  ],
                ),
                const SizedBox(height: 6),
                Text(intro, style: TextStyle(fontSize: 13, color: muted)),
                const SizedBox(height: 20),
                _headline(),
                const SizedBox(height: 18),
                _lead(),
                const SizedBox(height: 22),
                _section(
                  keyName: 'why',
                  field: _why,
                  label: 'なぜ',
                  subtitle: '背景と解きたい困りごと',
                  emptyText: 'なぜ（空欄）',
                  hintText: '思いついたきっかけや不便さと、解消したあとの理想の状態',
                ),
                const SizedBox(height: 18),
                _section(
                  keyName: 'who',
                  field: _who,
                  label: '誰に',
                  subtitle: '使う人と場面',
                  emptyText: '誰に（空欄）',
                  hintText: 'どんな人が、いつ・どこで・どんな気持ちのときに使うか',
                ),
                const SizedBox(height: 18),
                _section(
                  keyName: 'how',
                  field: _how,
                  label: 'どうやって',
                  subtitle: '解決の仕組みと工夫',
                  emptyText: 'どうやって（空欄）',
                  hintText: '困りごとを無理なく解く仕組みと、続けやすくする工夫',
                ),
                const SizedBox(height: 18),
                _section(
                  keyName: 'features',
                  field: _features,
                  label: '主な機能と使い方',
                  subtitle: '体験の流れ',
                  emptyText: '主な機能と使い方を足す',
                  hintText: '・アプリを開いてから目的を果たすまでの流れと中心機能',
                ),
                const SizedBox(height: 18),
                _section(
                  keyName: 'scope',
                  field: _scope,
                  label: 'こだわりとやらないこと',
                  subtitle: '最初の版の範囲',
                  emptyText: 'こだわりとやらないことを足す',
                  hintText: '守りたい使い心地と、最初の版ではあえて入れない機能',
                ),
                const SizedBox(height: 22),
                _nextStepCard(),
                if (!openEmpty) ...[
                  const SizedBox(height: 22),
                  Divider(color: muted.withValues(alpha: 0.3)),
                  const SizedBox(height: 10),
                  _section(
                    keyName: 'open',
                    field: _openQuestions,
                    label: '未確認のこと',
                    emptyText: '未確認（空欄）',
                    mutedBody: true,
                  ),
                ] else ...[
                  const SizedBox(height: 14),
                  _emptyTile(
                    keyName: 'open',
                    field: _openQuestions,
                    text: '未確認（空欄）',
                  ),
                ],
                if (widget.memo.input case final input?) ...[
                  const SizedBox(height: 18),
                  MemoInputView(input: input, idea: widget.idea),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!widget.canSave) ...[
                Text(
                  'どれか1つの欄を書くと保存できます。',
                  style: TextStyle(fontSize: 13, color: muted),
                ),
                const SizedBox(height: 8),
              ] else if (!widget.memo.hasReviewContent) ...[
                Text(
                  'このまま保存できます。「実」は、欄を書いて保存したときに付きます。',
                  style: TextStyle(fontSize: 13, color: muted),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton(
                onPressed: widget.busy || !widget.canSave
                    ? null
                    : widget.onSave,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: kButtonFill,
                  foregroundColor: kButtonInk,
                ),
                child: const Text('企画メモを保存'),
              ),
              if (returnToQuestions != null)
                TextButton(
                  onPressed: widget.busy ? null : returnToQuestions,
                  child: const Text('質問に戻る'),
                )
              else if (editLastAnswer != null)
                TextButton(
                  onPressed: widget.busy ? null : editLastAnswer,
                  child: const Text('最後の回答を直す'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
