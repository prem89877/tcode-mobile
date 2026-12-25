import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_merge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('test/git_merge');
  const GitMergeService service = GitMergeService(ChannelGitEngine(channel));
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

  Map<Object?, Object?> arguments() =>
      calls.single.arguments as Map<Object?, Object?>;

  test('full ref names and the mode reach the engine', () async {
    answer = (_) => <String, Object?>{
          'outcome': 'conflicts',
          'head': 'a',
          'conflicts': <Object?>['f'],
        };
    final GitMergeResult result = await service.mergeRemote('/r', 'origin/x',
        mode: GitMergeMode.noFastForward);
    expect(arguments()['ref'], 'refs/remotes/origin/x');
    expect(arguments()['mode'], 'noFastForward');
    expect(result.outcome, GitMergeOutcome.conflicts);
    expect(result.conflicts, <String>['f']);
    expect(result.needsCommit, isFalse);
  });

  test('a true merge without conflicts needs a commit', () async {
    answer = (_) => <String, Object?>{
          'outcome': 'completed',
          'conflicts': <Object?>[],
        };
    final GitMergeResult result = await service.mergeLocal('/r', 'topic');
    expect(arguments()['ref'], 'refs/heads/topic');
    expect(result.needsCommit, isTrue);
  });

  test('the merge state is parsed', () async {
    answer = (_) => <String, Object?>{
          'state': 'MERGING_RESOLVED',
          'mergeHead': 'b',
          'message': "Merge branch 'topic'",
          'conflicts': <Object?>[],
          'valid': true,
        };
    final GitMergeState state = await service.state('/r');
    expect(state.state, GitRepositoryState.merging);
    expect(state.canCommit, isTrue);
    expect(state.mergeHead, 'b');
  });

  test('refusals are typed and an unknown outcome is rejected', () async {
    answer = (_) => throw PlatformException(code: 'dirtyWorktree');
    await expectLater(
        service.abort('/r'), throwsA(isA<GitDirtyWorktreeFailure>()));
    answer = (_) => <String, Object?>{'outcome': 'nope'};
    await expectLater(
        service.mergeLocal('/r', 'x'), throwsA(isA<UnknownFailure>()));
  });
}
