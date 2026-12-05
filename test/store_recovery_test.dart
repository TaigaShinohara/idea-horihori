import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:horihori/app_config.dart';
import 'package:horihori/screens/recovery_screen.dart';
import 'package:horihori/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
// 書き込み失敗の再現にだけ使う（shared_preferences が連れてくる）。
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'store_test.dart' show FakeSecretStore;

const _backup = AppConfig.prefsIdeasBackupKey;
const _pending = AppConfig.prefsIdeasRecoveryPendingKey;

Map<String, Object?> answer(String id, String text) => {
  'questionId': id,
  'question': '$id の質問',
  'answer': text,
};

Map<String, Object?> question(String id) => {
  'id': id,
  'text': '$id の質問',
  'choices': ['a', 'b', 'c'],
};

Map<String, Object?> draft(int count, {String what = '下書き'}) => {
  'revision': 'r$count',
  'memo': {
    'what': what,
    'openQuestions': '',
    'createdAt': '2026-01-03T00:00:00.000',
    'version': 1,
    'input': {
      'title': '企画',
      'note': '',
      'sessionId': 's',
      'answerCount': count,
    },
  },
};

Map<String, Object?> session(
  List<Object?> answers, [
  Map<String, Object?> extra = const {},
]) => {
  'id': 's',
  'startedAt': '2026-01-02T00:00:00.000',
  'answers': answers,
  ...extra,
};

Map<String, Object?> idea({
  String id = 'i',
  String title = '企画',
  String note = '',
  List<Object?> sessions = const [],
  List<Object?> memos = const [],
}) => {
  'id': id,
  'title': title,
  'note': note,
  'createdAt': '2026-01-01T00:00:00.000',
  'sessions': sessions,
  'memos': memos,
};

Future<IdeaStore> open() async {
  final store = IdeaStore(secrets: FakeSecretStore());
  await store.load();
  return store;
}

void seed({
  List<Object?>? current,
  Map<String, List<Object?>> backups = const {},
}) {
  SharedPreferences.setMockInitialValues({
    if (current != null) AppConfig.prefsIdeasKey: jsonEncode(current),
    for (final entry in backups.entries) entry.key: jsonEncode(entry.value),
    if (backups.isNotEmpty) _pending: true,
  });
}

class _FailingKeyStore extends InMemorySharedPreferencesStore {
  _FailingKeyStore(super.data) : super.withData();
  String? failKey;

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      key == failKey
      ? Future.value(false)
      : super.setValue(valueType, key, value);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> expectReviewUsable(IdeaStore store) async {
    final session = store.ideas.single.sessions.single;
    final current = session.reviewDraft;
    expect(
      current == null ||
          current.memo.input!.answerCount == session.answers.length,
      isTrue,
    );
    expect(current != null || !session.reviewOpen, isTrue);
  }

  test('1: 復元で回答数の合わない下書きと確認画面を戻さない', () async {
    seed(
      current: [
        idea(
          sessions: [
            session([answer('q1', 'A'), answer('q2', 'B')]),
          ],
        ),
      ],
      backups: {
        _backup: [
          idea(
            sessions: [
              session(
                [answer('q1', 'A')],
                {'reviewDraft': draft(1), 'reviewOpen': true},
              ),
            ],
          ),
        ],
      },
    );
    final store = await open();
    await store.restoreIdeasFromBackup();
    await expectReviewUsable(store);
    expect(store.ideas.single.sessions.single.reviewOpen, isFalse);
  });

  test('1: すでに壊れた状態で保存された端末は読み込み時に直す', () async {
    seed(
      current: [
        idea(
          sessions: [
            session(
              [answer('q1', 'A'), answer('q2', 'B')],
              {'reviewDraft': draft(1), 'reviewOpen': true},
            ),
          ],
        ),
      ],
    );
    final store = await open();
    await expectReviewUsable(store);
    expect(store.ideas.single.sessions.single.reviewDraft, isNull);
    expect(store.ideasRecoveryNotice, isNull);
  });

  test('2: 完全に削除したアイデアは戻らず、退避にも本文が残らない', () async {
    seed(
      current: [
        idea(id: 'secret', note: '秘密の本文'),
        idea(id: 'keep'),
      ],
      backups: {
        _backup: [idea(id: 'secret', note: '秘密の本文'), idea(id: 'keep')],
      },
    );
    final store = await open();
    await store.deleteIdea(store.ideas.firstWhere((e) => e.id == 'secret'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_backup), isNot(contains('秘密の本文')));
    expect(prefs.getString(_backup), contains('keep'));
    await store.restoreIdeasFromBackup();
    expect(store.ideas.map((e) => e.id), ['keep']);
  });

  test('2: 使い終えた退避は次の復元で合流しない', () async {
    seed(
      backups: {
        _backup: [idea(note: '古い本文')],
      },
    );
    final store = await open();
    await store.restoreIdeasFromBackup();
    store.ideas.single.note = '';
    await store.updateIdea(store.ideas.single);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${_backup}_2000000000000000', jsonEncode([]));
    await prefs.setBool(_pending, true);
    final reopened = await open();
    await reopened.restoreIdeasFromBackup();
    expect(reopened.ideas.single.note, '');
  });

  test('2: 修正前に戻し終えた退避も合流しない', () async {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefsIdeasKey: jsonEncode([idea()]),
      _backup: jsonEncode([idea(id: 'old')]),
      _pending: false,
    });
    await open();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${_backup}_2000000000000000', jsonEncode([]));
    await prefs.setBool(_pending, true);
    final store = await open();
    await store.restoreIdeasFromBackup();
    expect(store.ideas.map((e) => e.id), ['i']);
  });

  final wrongTypes = <String, Map<String, Object?>>{
    'archived': {...idea(), 'archived': 'true'},
    'createdAt': {...idea(), 'createdAt': 5},
    'finished': idea(
      sessions: [
        session([], {'finished': 'true'}),
      ],
    ),
    'reviewDraft': idea(
      sessions: [
        session([], {'reviewDraft': 'こわれた下書き'}),
      ],
    ),
    'reviewOpen': idea(
      sessions: [
        session([], {'reviewOpen': 1}),
      ],
    ),
    'memo.ease': idea(
      memos: [
        {'what': 'x', 'ease': '3'},
      ],
    ),
    'answer.undecided': idea(
      sessions: [
        session([
          {...answer('q', 'a'), 'undecided': 'true'},
        ]),
      ],
    ),
    'conceptSet.concept': {
      ...idea(),
      'conceptSet': {'concept': 3},
    },
  };
  for (final entry in wrongTypes.entries) {
    test('3: ${entry.key} の型違いは退避して案内する', () async {
      seed(current: [entry.value]);
      final store = await open();
      expect(store.recoveryPending, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_backup), jsonEncode([entry.value]));
    });
  }

  test('4: 退避が複数あるときは新しい版を優先する', () async {
    seed(
      backups: {
        _backup: [
          idea(
            title: '古い題',
            sessions: [
              session([answer('q1', '古い回答')]),
            ],
            memos: [
              {'what': '古いメモ', 'createdAt': '2026-01-01T00:00:00.000'},
            ],
          ),
        ],
        '${_backup}_2000000000000000': [
          idea(
            title: '新しい題',
            sessions: [
              session([answer('q1', '新しい回答')]),
            ],
            memos: [
              {'what': '新しいメモ', 'createdAt': '2026-02-01T00:00:00.000'},
            ],
          ),
        ],
      },
    );
    final store = await open();
    await store.restoreIdeasFromBackup();
    final restored = store.ideas.single;
    expect(restored.title, '新しい題');
    expect(restored.sessions.single.answers.map((a) => a.answer), ['新しい回答']);
    expect(restored.memos.map((m) => m.what), ['古いメモ', '新しいメモ']);
  });

  test('5: 回答済みの質問を復活させない', () async {
    seed(
      current: [
        idea(
          sessions: [
            session([answer('q1', 'A')]),
          ],
        ),
      ],
      backups: {
        _backup: [
          idea(
            sessions: [
              session([], {'pendingQuestion': question('q1')}),
            ],
          ),
        ],
      },
    );
    final store = await open();
    await store.restoreIdeasFromBackup();
    expect(store.ideas.single.sessions.single.pendingQuestion, isNull);
  });

  test('5: 回答済みの質問が保存済みでも読み込み時に外す', () async {
    seed(
      current: [
        idea(
          sessions: [
            session([answer('q1', 'A')], {'pendingQuestion': question('q1')}),
          ],
        ),
      ],
    );
    final store = await open();
    expect(store.ideas.single.sessions.single.pendingQuestion, isNull);
  });

  test('6: 全体が壊れた原文は書き出せて、残したまま案内を閉じられる', () async {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefsIdeasKey: '{broken json',
    });
    final store = await open();
    final exported = await store.exportIdeasBackup();
    expect(exported.text, '{broken json');
    expect(exported.restorable, isFalse);
    await store.closeUnreadableRecovery();
    expect(store.ideasRecoveryNotice, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_backup), '{broken json');
    final reopened = await open();
    expect(reopened.recoveryPending, isFalse);
    expect(reopened.ideasRecoveryNotice, isNull);
  });

  test('6: 戻せる内容があるうちは案内を閉じない', () async {
    seed(
      backups: {
        _backup: [idea()],
      },
    );
    final store = await open();
    await expectLater(
      store.closeUnreadableRecovery(),
      throwsA(isA<StoreFailure>()),
    );
    expect(store.recoveryPending, isTrue);
  });

  testWidgets('6: 復旧画面から原文をコピーして案内を閉じる', (tester) async {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefsIdeasKey: '{broken json',
    });
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    final store = await open();
    await tester.pumpWidget(MaterialApp(home: RecoveryScreen(store: store)));
    expect(find.text('原文は残して案内を閉じる'), findsNothing);
    await tester.tap(find.text('退避した原文をコピー'));
    await tester.pumpAndSettle();
    expect(copied, '{broken json');
    await tester.tap(find.text('原文は残して案内を閉じる'));
    await tester.pumpAndSettle();
    expect(store.ideasRecoveryNotice, isNull);
  });

  test('7: createdAt の無いメモは復元で重複しない', () async {
    final value = [
      idea(
        memos: [
          {'what': '日付なし'},
        ],
      ),
    ];
    seed(current: value, backups: {_backup: value});
    final store = await open();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await store.restoreIdeasFromBackup();
    expect(store.ideas.single.memos, hasLength(1));
  });

  test('8: 保存後のフラグ書き込み失敗でも、結果と表示が一致する', () async {
    final platform = _FailingKeyStore({
      'flutter.$_backup': jsonEncode([idea()]),
      'flutter.$_pending': true,
    });
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = platform;
    final store = await open();
    platform.failKey = 'flutter.$_pending';
    var notified = 0;
    store.addListener(() => notified++);
    final outcome = await store.restoreIdeasFromBackup();
    expect(outcome.addedIdeas, 1);
    expect(notified, greaterThan(0));
    expect(store.recoveryPending, isTrue);
  });
}
