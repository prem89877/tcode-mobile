import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('dev.tcode.mobile/git');
  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          if (call.method != 'status') {
            return null;
          }
          return <Object?, Object?>{
            'branch': 'main',
            'entries': <Object?>[
              <Object?, Object?>{'path': 'a.txt', 'unstaged': 'modified'},
              <Object?, Object?>{'path': 'b.txt', 'unstaged': 'untracked'},
              <Object?, Object?>{'path': 'c.txt', 'conflict': 'BOTH_MODIFIED'},
              <Object?, Object?>{'path': 'd.txt', 'staged': 'modified'},
            ],
          };
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  List<Object?> stagedFiles() => <Object?>[
    for (final MethodCall c in calls)
      if (c.method == 'stage') (c.arguments as Map<Object?, Object?>)['files'],
  ];

  GitStatusStore store(Set<String>? held) {
    final GitStatusStore s = GitStatusStore(
      const ChannelGitEngine(),
      '/repo',
      heldBack: held,
    );
    addTearDown(s.dispose);
    return s;
  }

  test('stages changed and new files, not conflicts', () async {
    await store(<String>{}).refresh();
    expect(stagedFiles(), <Object?>[
      <String>['a.txt', 'b.txt'],
    ]);
  });

  test('a file unstaged by hand stays unstaged in a new store', () async {
    final Set<String> held = <String>{};
    final GitStatusStore first = store(held);
    await first.refresh();
    await first.unstage(first.value.status!.entries.first);
    calls.clear();

    await store(held).refresh();
    expect(stagedFiles(), <Object?>[
      <String>['b.txt'],
    ]);
  });

  test('is off without a held-back set', () async {
    await store(null).refresh();
    expect(stagedFiles(), isEmpty);
  });
}
