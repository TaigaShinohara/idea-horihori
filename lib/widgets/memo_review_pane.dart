import 'package:flutter/material.dart';

import '../models.dart';
import 'glass.dart';
import 'memo_input_view.dart';
import 'own_words.dart';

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
  late final _value = _createField('value', widget.memo.value);
  late final _experience = _createField('experience', widget.memo.experience);
  late final _features = _createField('features', widget.memo.features);
  late final _scope = _createField('scope', widget.memo.scope);
  late final _openQuestions = _createField(
    'open',
    widget.memo.openQuestions ?? '',
  );
  late final _nextStep = _createField('step', widget.memo.nextStep);

  /// いま入力欄になっているセクションのキー。null は全て文書表示。
  String? _editing;
  String? _editingOrigin;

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
      _value,
      _experience,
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

  /// この欄を置くまとまり。書いている途中で欄が動かないよう、
  /// 編集中は書き始めたときの場所に留める。
  String? _originOf(String key) => _editing == key
      ? _editingOrigin
      : widget.memo.originTag(key == 'step' ? 'nextStep' : key);

  void _emitChanges() {
    final memo = widget.memo;
    final edited = {
      'catch': _catch.controller.text,
      'what': _what.controller.text,
      'who': _who.controller.text,
      'why': _why.controller.text,
      'how': _how.controller.text,
      'value': _value.controller.text,
      'experience': _experience.controller.text,
      'features': _features.controller.text,
      'scope': _scope.controller.text,
      'nextStep': _nextStep.controller.text,
    };
    bool untouched(String field) => edited[field] == memo.fieldText(field);
    widget.onChanged(
      memo.copyWith(
        // 本人が直した欄は、AIの文ではなく本人の言葉になる。
        suggested: memo.suggested?.where(untouched).toSet(),
        reworded: memo.reworded.where(untouched).toSet(),
        catchCopy: _catch.controller.text,
        what: _what.controller.text,
        who: _who.controller.text,
        why: _why.controller.text,
        how: _how.controller.text,
        value: _value.controller.text,
        experience: _experience.controller.text,
        features: _features.controller.text,
        scope: _scope.controller.text,
        openQuestions: _openQuestions.controller.text,
        nextStep: _nextStep.controller.text,
      ),
    );
  }

  void _startEdit(String key, _ReviewField field) {
    if (widget.busy) return;
    final origin = _originOf(key);
    setState(() {
      _editing = key;
      _editingOrigin = origin;
    });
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
    String? subtitle,
    String? hintText,
    bool mutedBody = false,
  }) {
    if (_editing == keyName) return _input(label, field, hintText: hintText);
    final theme = Theme.of(context);
    final text = field.controller.text.trim();
    if (text.isEmpty) {
      return const SizedBox.shrink();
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
    final catchText = _catchInHeadline ? _catch.controller.text.trim() : '';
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
      if (_editing == 'catch' && _catchInHeadline) {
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sectionHeading('キャッチコピー'),
                const SizedBox(height: 4),
                Text(
                  catchText,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    height: 1.5,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ]);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      );
    }
    // コンセプトもキャッチコピーも無いときは、本人の題名を顔にする。
    // 空の「書いて」が最初に来ると、まとめたあとに宿題に見える。
    if (_editing == 'catch' && _catchInHeadline) {
      return _input('キャッチコピー', _catch);
    }
    if (catchText.isEmpty) {
      if (_titleIsLead && _editing == 'what') {
        return const SizedBox.shrink();
      }
      final title = Semantics(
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
      );
      if (!_titleIsLead) return title;
      return _tappable(
        keyName: 'what',
        field: _what,
        label: '何を作る',
        child: title,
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

  /// AIが考えたキャッチコピーは見出しにせず、AIの文のまとまりに置く。
  bool get _catchInHeadline => _originOf('catch') == null;

  /// 作るものがまだ題名のままなら、見出しの題名と重ねて出さない。
  bool get _titleIsLead =>
      (widget.idea.conceptSet?.concept.trim() ?? '').isEmpty &&
      (!_catchInHeadline || _catch.controller.text.trim().isEmpty) &&
      _what.controller.text.trim() == widget.idea.title.trim();

  /// 「何を作る」は企画の概要としてリード位置に置く。
  Widget _lead() {
    if (_editing == 'what') {
      return _input('何を作る', _what, hintText: '例：1行メモからAIとの対話で詳細な企画書に育てるアプリ');
    }
    final text = _what.controller.text.trim();
    if (text.isEmpty || _titleIsLead) {
      return const SizedBox.shrink();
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
            style: TextStyle(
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
      return const SizedBox.shrink();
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
              Text(
                '次の一歩',
                style: const TextStyle(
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

  bool _visible(String key, _ReviewField field) =>
      _editing == key || field.controller.text.trim().isNotEmpty;

  /// 中身のある欄だけを並べる。空いた欄は [_addMore] にまとめる。
  List<Widget> _blocks() {
    final sections = <(String, Widget)>[
      if (!_catchInHeadline && _visible('catch', _catch))
        ('catch', _section(keyName: 'catch', field: _catch, label: 'キャッチコピー')),
      if (_visible('value', _value))
        (
          'value',
          _section(
            keyName: 'value',
            field: _value,
            label: 'アイデアの価値',
            hintText: 'これがあると何が変わり、なぜそれが大切か',
          ),
        ),
      if (_visible('experience', _experience))
        (
          'experience',
          _section(
            keyName: 'experience',
            field: _experience,
            label: '目指す体験',
            hintText: '使う前の気持ちが、使ったあとにどう変わるか',
          ),
        ),
      if (_visible('what', _what) && (_editing == 'what' || !_titleIsLead))
        ('what', _lead()),
      if (_visible('why', _why))
        (
          'why',
          _section(
            keyName: 'why',
            field: _why,
            label: 'なぜ',
            subtitle: '背景と解きたい困りごと',
            hintText: '思いついたきっかけや不便さと、解消したあとの理想の状態',
          ),
        ),
      if (_visible('who', _who))
        (
          'who',
          _section(
            keyName: 'who',
            field: _who,
            label: '誰に',
            subtitle: '使う人と場面',
            hintText: 'どんな人が、いつ・どこで・どんな気持ちのときに使うか',
          ),
        ),
      if (_visible('how', _how))
        (
          'how',
          _section(
            keyName: 'how',
            field: _how,
            label: 'どうやって',
            subtitle: '解決の仕組みと工夫',
            hintText: '困りごとを無理なく解く仕組みと、続けやすくする工夫',
          ),
        ),
      if (_visible('features', _features))
        (
          'features',
          _section(
            keyName: 'features',
            field: _features,
            label: '主な機能と使い方',
            subtitle: '体験の流れ',
            hintText: '・アプリを開いてから目的を果たすまでの流れと中心機能',
          ),
        ),
      if (_visible('scope', _scope))
        (
          'scope',
          _section(
            keyName: 'scope',
            field: _scope,
            label: 'こだわりとやらないこと',
            subtitle: '最初の版の範囲',
            hintText: '守りたい使い心地と、最初の版ではあえて入れない機能',
          ),
        ),
      if (_visible('step', _nextStep)) ('step', _nextStepCard()),
    ];
    return [
      _headline(),
      if (OwnWords.entriesFor(widget.idea, widget.memo).isNotEmpty)
        OwnWords(idea: widget.idea, memo: widget.memo),
      for (final origin in widget.memo.originOrder) ...[
        if (origin != null && sections.any((s) => _originOf(s.$1) == origin))
          OriginHeading(label: origin),
        for (final (key, section) in sections)
          if (_originOf(key) == origin) section,
      ],
      if (_visible('open', _openQuestions)) ...[
        Divider(
          height: 1,
          color: Theme.of(context).colorScheme.onSurfaceVariant
              .withValues(alpha: 0.3),
        ),
        _section(
          keyName: 'open',
          field: _openQuestions,
          label: '未確認のこと',
          mutedBody: true,
        ),
      ],
    ];
  }

  /// まだ書いていない欄。書きたいときだけ選べるよう、1か所に静かに置く。
  Widget _addMore() {
    final items = [
      ('catch', 'キャッチコピー', _catch),
      ('value', 'アイデアの価値', _value),
      ('experience', '目指す体験', _experience),
      ('what', '何を作る', _what),
      ('why', 'なぜ', _why),
      ('who', '誰に', _who),
      ('how', 'どうやって', _how),
      ('features', '主な機能と使い方', _features),
      ('scope', 'こだわりとやらないこと', _scope),
      ('step', '次の一歩', _nextStep),
      ('open', '未確認のこと', _openQuestions),
    ].where((item) => !_visible(item.$1, item.$3)).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('書き足す', style: TextStyle(fontSize: 13, color: muted)),
        Wrap(
          spacing: 4,
          children: [
            for (final (key, label, field) in items)
              TextButton(
                onPressed: widget.busy ? null : () => _startEdit(key, field),
                child: Text(label),
              ),
          ],
        ),
      ],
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
      _
          when (widget.memo.suggested?.isNotEmpty ?? false) ||
              widget.memo.reworded.isNotEmpty =>
        'AIが書いた欄は、直すと自分の言葉になります。',
      _ => 'AIがまとめた企画メモです。タップすると直せます。',
    };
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
                for (final block in _blocks()) ...[
                  block,
                  const SizedBox(height: 20),
                ],
                _addMore(),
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
