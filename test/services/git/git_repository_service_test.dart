import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/workspace.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_repository_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('dev.tcode.mobile/git');
  const ChannelGitEngine engine = ChannelGitEngine();
  const GitRepositoryService service = GitRepositoryService(engine);
  const WorkspaceRoot root =
      WorkspaceRoot(providerScheme: 'io', rootId: '/work', name: 'work');
  final List<MethodCall> calls = <MethodCall>[];

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answer(Future<Object?> Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) {
      calls.add(call);
      return handler(call);
    });
  }

  Map<Object?, Object?> repository({
    bool detached = false,
    String state = 'SAFE',
    Object? head = 'abc',
  }) =>
      <Object?, Object?>{
        'workTree': '/work',
        'gitDir': '/work/.git',
        'branch': detached ? null : 'main',
        'detached': detached,
        'head': head,
        'headSummary': head == null ? null : 'First',
        'state': state,
        'remotes': <Object?>[
          <Object?, Object?>{
            'name': 'origin',
            'url': 'https://example.invalid/a.git',
            'pushUrl': null,
          },
        ],
      };

  setUp(calls.clear);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<GitRepositoryInfo> open() async =>
      ((await service.lookUp(root)) as GitProjectRepository).repository;

  test('reads the metadata and keeps the lookup inside the root', () async {
    answer((MethodCall _) async => repository());

    final GitProjectLookup found =
        await service.lookUp(root, folder: '/work/src');
    final GitRepositoryInfo info = (found as GitProjectRepository).repository;

    final Map<Object?, Object?> sent =
        calls.single.arguments as Map<Object?, Object?>;
    expect(sent['path'], '/work/src');
    expect(sent['boundary'], '/work');
    expect(
      info.identity,
      const GitRepositoryIdentity(workTree: '/work', gitDir: '/work/.git'),
    );
    expect(info.branch, 'main');
    expect(info.isDetached, isFalse);
    expect(info.headCommit, 'abc');
    expect(info.headSummary, 'First');
    expect(info.state, GitRepositoryState.clean);
    expect(info.remotes.single.name, 'origin');
    expect(info.remotes.single.url, 'https://example.invalid/a.git');
    expect(info.remotes.single.pushUrl, isNull);
  });

  test('detached and unborn heads, and an operation in progress', () async {
    answer((MethodCall _) async => repository(detached: true));
    GitRepositoryInfo info = await open();
    expect(info.isDetached, isTrue);
    expect(info.branch, isNull);

    answer((MethodCall _) async => repository(head: null, state: 'MERGING'));
    info = await open();
    expect(info.hasCommits, isFalse);
    expect(info.state, GitRepositoryState.merging);
  });

  test('no repository is a result, not a failure', () async {
    answer((MethodCall _) async => null);

    expect(await service.lookUp(root), isA<GitProjectWithoutRepository>());
  });

  test('roots without a real path never reach the engine', () async {
    answer((MethodCall _) async => null);

    final GitProjectLookup saf = await service.lookUp(
      const WorkspaceRoot(
        providerScheme: 'saf',
        rootId: 'content://x/tree/y',
        name: 'y',
      ),
    );
    final GitProjectLookup gone =
        await service.lookUp(root.copyWith(available: false));

    expect((saf as GitProjectUnsupported).needsLocalCopy, isTrue);
    expect((gone as GitProjectUnsupported).needsLocalCopy, isFalse);
    expect(calls, isEmpty);
  });

  test('damaged, unreadable and escaping repositories are typed', () async {
    final Map<String, TypeMatcher<AppFailure>> expected =
        <String, TypeMatcher<AppFailure>>{
      'corrupt': isA<CorruptRepositoryFailure>(),
      'outsideWorkspace': isA<OutsideWorkspaceFailure>(),
      'permission': isA<PermissionDeniedFailure>(),
      'invalidPath': isA<NotFoundFailure>(),
      'unsupported': isA<UnsupportedOperationFailure>(),
      'cancelled': isA<CancelledFailure>(),
    };
    for (final MapEntry<String, TypeMatcher<AppFailure>> entry
        in expected.entries) {
      answer((MethodCall _) async => throw PlatformException(code: entry.key));
      await expectLater(service.lookUp(root), throwsA(entry.value));
    }
  });

  test('a malformed answer is a failure', () async {
    for (final Object bad in <Object>[
      'nonsense',
      <Object?, Object?>{},
      repository(state: 'SOMETHING_NEW'),
    ]) {
      answer((MethodCall _) async => bad);
      await expectLater(service.lookUp(root), throwsA(isA<UnknownFailure>()));
    }
  });

  test('progress from the engine reaches the caller', () async {
    answer((MethodCall call) async {
      final Object? id = (call.arguments as Map<Object?, Object?>)['id'];
      for (final String stage in <String>['locating', 'reading']) {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('progress', <String, Object?>{'id': id, 'stage': stage}),
          ),
          null,
        );
      }
      return repository();
    });
    final List<GitStage> stages = <GitStage>[];

    await service.lookUp(root, onProgress: (GitProgress p) {
      stages.add(p.stage);
    });

    expect(stages, <GitStage>[GitStage.locating, GitStage.reading]);
  });

  test('a token cancelled beforehand stops the call being made', () async {
    answer((MethodCall _) async => repository());

    await expectLater(
      service.lookUp(root, cancellation: CancellationToken()..cancel()),
      throwsA(isA<CancelledFailure>()),
    );
    expect(calls, isEmpty);
  });

  test('cancelling while the engine works tells it to stop', () async {
    final Completer<Object?> engineAnswer = Completer<Object?>();
    final Completer<void> told = Completer<void>();
    answer((MethodCall call) async {
      if (call.method == 'cancel') {
        told.complete();
        return null;
      }
      return engineAnswer.future;
    });
    final CancellationToken token = CancellationToken();

    final Future<void> expectation = expectLater(
      service.lookUp(root, cancellation: token),
      throwsA(isA<CancelledFailure>()),
    );
    token.cancel();
    await told.future;
    engineAnswer.complete(repository());
    await expectation;

    expect(
      (calls.last.arguments as Map<Object?, Object?>)['id'],
      (calls.first.arguments as Map<Object?, Object?>)['id'],
    );
  });
}
