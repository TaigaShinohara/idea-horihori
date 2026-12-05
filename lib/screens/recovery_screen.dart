import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../store.dart';
import '../widgets/glass.dart';

/// 退避した原文から、読める内容だけを一覧へ戻す。
class RecoveryScreen extends StatefulWidget {
  final IdeaStore store;
  const RecoveryScreen({super.key, required this.store});

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  bool _busy = false;
  String? _error;

  /// コピーした原文に戻せる内容が無く、案内を閉じられる。
  bool _canClose = false;

  Future<void> _copy() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final backup = await widget.store.exportIdeasBackup();
      await Clipboard.setData(ClipboardData(text: backup.text));
      if (!mounted) return;
      setState(() {
        _busy = false;
        _canClose = !backup.restorable;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('退避した原文をコピーしました。メモなどに貼り付けて保管できます。')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is StoreFailure
            ? error.message
            : 'コピーできませんでした。退避した原文は端末に残っています。';
      });
    }
  }

  Future<void> _close() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.store.closeUnreadableRecovery();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is StoreFailure ? error.message : '案内を閉じられませんでした。';
      });
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final outcome = await widget.store.restoreIdeasFromBackup();
      if (!mounted) return;
      final added = outcome.addedIdeas > 0 || outcome.addedPieces > 0;
      final message = widget.store.recoveryPending
          ? '読める内容は一覧にあります。まだ残っている原文があるので、案内は残ります。'
          : added
          ? '読める内容を一覧へ戻しました。今あったアイデアは消していません。'
          : '新しく足すものはありませんでした。読める内容は、すでに一覧に残っています。';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
      Navigator.pop(context);
    } on StoreFailure catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '戻せませんでした。今の一覧と退避した原文はそのままです。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return GlassBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('退避した内容を戻す'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              Text(
                '読み込めた企画メモと回答だけを、今の一覧へ足します。',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              Text(
                '今あるアイデアは消しません。壊れて読めない1件だけ飛ばします。退避した原文も端末に残します。',
                style: TextStyle(fontSize: 14, height: 1.6, color: muted),
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : _restore,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  backgroundColor: kButtonFill,
                  foregroundColor: Colors.white,
                ),
                child: Text(_busy ? '戻しています…' : '戻す'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _busy ? null : _copy,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                child: const Text('退避した原文をコピー'),
              ),
              if (_canClose)
                TextButton(
                  onPressed: _busy ? null : _close,
                  child: const Text('原文は残して案内を閉じる'),
                ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        Navigator.pop(context);
                      },
                child: const Text('今は戻さない'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
