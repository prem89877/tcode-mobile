import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/features/git/application/git_status_store.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('dev.tcode.mobile/git');
  const ChannelGitEngine engine = ChannelGitEngine();
  final List<MethodCall> calls = <MethodCall>[];

  void answer(Object? Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(calls.clear);
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Map<Object?, Object?> status() => <Object?, Object?>{
        'branch': 'main',
        'entries': <Object?>[
          <Object?, Object?>{
            'path': 'new name ü.txt',
            'oldPath': 'old.txt',
            'staged': 'renamed',
            'unstaged': 'modified',
          },
          <Object?, Object?>{'path': 'c.txt', 'conflict': 'BOTH_MODIFIED'},
        ],
      };

  test('entries are typed and split by side', () async {
    answer((MethodCall _) => status());

    final GitStatus result = await engine.status('/repo');

    expect(result.stagedChanges.single.staged, GitChangeType.renamed);
    expect(result.stagedChanges.single.oldPath, 'old.txt');
    expect(result.unstagedChanges.single.unstaged, GitChangeType.modified);
    expect(result.conflicts.single.conflict, GitConflictType.bothModified);
  });

  test('hunk staging is reported as unsupported', () {
    expect(engine.stagingCapabilities.hunkStaging, isFalse);
    expect(engine.stagingCapabilities.hunkStagingReason, isNotEmpty);
  });

  test('unstaging a rename sends both paths, then rescans', () async {
    answer((MethodCall call) => call.method == 'status' ? status() : null);
    final GitStatusStore store = GitStatusStore(engine, '/repo');
    addTearDown(store.dispose);
    await store.refresh();

    await store.unstage(store.value.status!.stagedChanges.single);

    expect(calls.map((MethodCall c) => c.method),
        <String>['status', 'unstage', 'status']);
    expect((calls[1].arguments as Map<Object?, Object?>)['files'],
        <String>['new name ü.txt', 'old.txt']);
  });

  test('bursts are debounced and scans never overlap', () async {
    answer((MethodCall _) => status());
    final GitStatusStore store = GitStatusStore(
      engine,
      '/repo',
      delay: const Duration(milliseconds: 10),
    );
    addTearDown(store.dispose);

    for (int i = 0; i < 20; i++) {
      store.invalidate();
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(calls.length, 1);

    await Future.wait(<Future<void>>[
      store.refresh(),
      store.refresh(),
      store.refresh(),
    ]);
    expect(calls.length, 3);
  });
}
