import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_remote.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_sync');
  const ChannelGitEngine engine = ChannelGitEngine(channel);
  final List<MethodCall> calls = <MethodCall>[];
  Object? Function(MethodCall call) answer = (_) => null;

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return answer(call);
    });
  });

  Map<String, Object?> list() => <String, Object?>{
        'branch': 'main',
        'defaultFetch': 'origin',
        'defaultPush': 'origin',
        'remotes': <Object?>[
          <String, Object?>{'name': 'origin', 'url': 'https://x.invalid/a.git'},
        ],
      };

  test('pull does not merge unless asked', () async {
    answer = (_) =>
        <String, Object?>{'outcome': 'fastForward', 'branch': 'main'};
    final GitPullResult result = await engine.pull('/r', 'origin');
    expect(result.outcome, GitPullOutcome.fastForward);
    expect((calls.single.arguments as Map<Object?, Object?>)['allowMerge'],
        isFalse);
  });

  final Map<String, Matcher> failures = <String, Matcher>{
    'nonFastForward': isA<GitNonFastForwardFailure>(),
    'protectedBranch': isA<GitProtectedBranchFailure>(),
    'pushRejected': isA<GitPushRejectedFailure>(),
    'dns': isA<GitDnsFailure>(),
    'timeout': isA<GitTimeoutFailure>(),
    'authRejected': isA<GitAuthRejectedFailure>(),
    'storageFull': isA<StorageFullFailure>(),
    'diverged': isA<GitDivergedFailure>(),
    'noUpstream': isA<GitNoUpstreamFailure>(),
    'remoteBranchMissing': isA<GitRemoteBranchMissingFailure>(),
    'pullConflict': isA<GitPullConflictFailure>(),
    'dirtyWorktree': isA<GitDirtyWorktreeFailure>(),
    'cancelled': isA<CancelledFailure>(),
  };
  for (final MapEntry<String, Matcher> entry in failures.entries) {
    test('${entry.key} is a typed failure without the token', () async {
      answer = (_) => throw PlatformException(
          code: entry.key, message: 'https://u:tok@x.invalid/a.git');
      Object? thrown;
      try {
        await engine.pull('/r', 'origin');
      } on AppFailure catch (failure) {
        thrown = failure;
        expect(failure.hint, isNot(contains('tok@')));
      }
      expect(thrown, entry.value);
    });
  }

  test('a cancelled token stops a pull before it starts', () async {
    final CancellationToken token = CancellationToken()..cancel();
    await expectLater(engine.pull('/r', 'origin', cancellation: token),
        throwsA(isA<CancelledFailure>()));
    expect(calls, isEmpty);
  });

  test('pushing a new branch sets its upstream', () async {
    answer = (MethodCall call) => switch (call.method) {
          'remotes' => list(),
          'push' => <String, Object?>{
              'branch': 'other',
              'localBranch': 'topic',
              'hasUpstream': false,
              'upToDate': false,
            },
          _ => null,
        };
    await const GitRemoteService(engine)
        .push('/r', branch: 'topic', remoteBranch: 'other');
    final Map<Object?, Object?> saved =
        calls.last.arguments as Map<Object?, Object?>;
    expect(calls.last.method, 'setUpstream');
    expect(saved['branch'], 'topic');
    expect(saved['remoteBranch'], 'other');
  });

  test('a failed upstream save does not turn a push into a failure',
      () async {
    answer = (MethodCall call) => switch (call.method) {
          'remotes' => list(),
          'push' => <String, Object?>{'branch': 'main', 'upToDate': false},
          _ => throw PlatformException(code: 'locked'),
        };
    final GitPushResult result =
        await const GitRemoteService(engine).push('/r');
    expect(result.upstreamFailed, isTrue);
  });
}
