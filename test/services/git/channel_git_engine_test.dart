import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('dev.tcode.mobile/git');
  const ChannelGitEngine engine = ChannelGitEngine();
  final List<MethodCall> calls = <MethodCall>[];

  void answer(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(calls.clear);
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('status maps the lists and knows when it is clean', () async {
    answer((MethodCall _) async => <Object?, Object?>{
          'branch': 'main',
          'untracked': <Object?>['a.txt'],
        });

    final GitStatus status = await engine.status('/repo');

    expect(status.branch, 'main');
    expect(status.untracked, <String>['a.txt']);
    expect(status.modified, isEmpty);
    expect(status.isClean, isFalse);
    expect(const GitStatus(branch: 'main').isClean, isTrue);
  });

  test('commitAll sends the identity and returns the commit', () async {
    answer((MethodCall _) async =>
        <Object?, Object?>{'id': 'abc', 'message': 'First'});

    final GitCommit commit = await engine.commitAll(
      '/repo',
      message: 'First',
      identity: const GitIdentity(name: 'A', email: 'a@example.invalid'),
    );

    expect(commit.id, 'abc');
    expect(calls.single.method, 'commitAll');
    expect(calls.single.arguments, <String, Object?>{
      'path': '/repo',
      'message': 'First',
      'name': 'A',
      'email': 'a@example.invalid',
    });
  });

  test('error codes become typed failures', () async {
    final Map<String, TypeMatcher<AppFailure>> expected =
        <String, TypeMatcher<AppFailure>>{
      'notARepository': isA<NotARepositoryFailure>(),
      'alreadyExists': isA<AlreadyExistsFailure>(),
      'nothingToCommit': isA<NothingToCommitFailure>(),
      'conflict': isA<MergeConflictFailure>(),
      'locked': isA<RepositoryLockedFailure>(),
      'permission': isA<PermissionDeniedFailure>(),
      'invalidPath': isA<NotFoundFailure>(),
      'unsupported': isA<UnsupportedOperationFailure>(),
      'engineError': isA<UnknownFailure>(),
    };
    for (final MapEntry<String, TypeMatcher<AppFailure>> entry
        in expected.entries) {
      answer((MethodCall _) async => throw PlatformException(code: entry.key));
      await expectLater(engine.status('/repo'), throwsA(entry.value));
    }
  });

  test('an answer of the wrong shape is a failure, not a crash', () async {
    answer((MethodCall _) async => 'nonsense');

    await expectLater(engine.status('/repo'), throwsA(isA<UnknownFailure>()));
  });

  test('a platform without the channel is unsupported', () async {
    await expectLater(
      engine.init('/repo'),
      throwsA(isA<UnsupportedOperationFailure>()),
    );
  });
}
