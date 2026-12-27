// Branch operations on Android with real refs.
//
//   flutter test integration_test/git_branch_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_remote.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Branch', email: 'branch@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  const GitBranchService service = GitBranchService(engine, engine);
  late Directory folder;
  late String repo;

  Future<String> commit(String path, String file, [String? text]) async {
    File('$path/$file').writeAsStringSync(text ?? '$file\n');
    return (await engine.commitAll(path, message: file, identity: _identity))
        .id;
  }

  String read(String file) => File('$repo/$file').readAsStringSync();

  Future<GitLocalBranch> branch(String name, [String? path]) async =>
      (await service.list(path ?? repo))
          .local
          .firstWhere((GitLocalBranch b) => b.name == name);

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('branch');
    repo = '${folder.path}/repo';
    Directory(repo).createSync(recursive: true);
    await engine.init(repo);
    await commit(repo, 'base');
  });

  tearDown(() => folder.delete(recursive: true));

  testWidgets('create, switch, rename and delete', (_) async {
    await service.create(repo, 'topic', checkout: true);
    expect((await service.list(repo)).current, 'topic');
    await service.rename(repo, 'topic', 'feature/one');
    expect((await service.list(repo)).current, 'feature/one');
    await expectLater(service.delete(repo, 'feature/one'),
        throwsA(isA<GitCurrentBranchFailure>()));
    await service.checkout(repo, 'main');
    await service.delete(repo, 'feature/one');
    expect((await service.list(repo)).local.single.name, 'main');
  });

  testWidgets('checking out a commit detaches HEAD safely', (_) async {
    final String first = (await branch('main')).id;
    await commit(repo, 'second');

    File('$repo/second').writeAsStringSync('edited\n');
    await expectLater(service.checkoutCommit(repo, first),
        throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(read('second'), 'edited\n');

    File('$repo/second').writeAsStringSync('second\n');
    await service.checkoutCommit(repo, first);
    expect(File('$repo/second').existsSync(), isFalse);
    expect((await service.list(repo)).current, isNull);

    await service.checkout(repo, 'main');
    expect(read('second'), 'second\n');
  });

  testWidgets('invalid and taken names are refused', (_) async {
    for (final String name in <String>['a..b', 'x.lock', 'a b', '-x', 'HEAD']) {
      await expectLater(engine.createBranch(repo, name),
          throwsA(isA<InvalidNameFailure>()), reason: name);
    }
    for (final String name in <String>['main', 'Main', 'main/sub']) {
      await expectLater(service.create(repo, name),
          throwsA(isA<AlreadyExistsFailure>()), reason: name);
    }
  });

  testWidgets('an unmerged branch needs its commit confirmed', (_) async {
    await service.create(repo, 'topic', checkout: true);
    final String tip = await commit(repo, 'only-here');
    await service.checkout(repo, 'main');
    expect((await branch('topic')).isMerged, isFalse);
    await expectLater(service.delete(repo, 'topic'),
        throwsA(isA<GitBranchNotMergedFailure>()));
    await expectLater(service.delete(repo, 'topic', confirmedTip: '0' * 40),
        throwsA(isA<GitBranchNotMergedFailure>()));
    await service.delete(repo, 'topic', confirmedTip: tip);
    expect((await service.list(repo)).local, hasLength(1));
  });

  testWidgets('a detached HEAD is not a branch, and a commit can be chosen',
      (_) async {
    final String first = (await service.list(repo)).head!;
    await commit(repo, 'second');
    await service.create(repo, 'old', start: first);
    expect((await branch('old')).id, first);
    File('$repo/.git/HEAD').writeAsStringSync('$first\n');
    final GitBranchList list = await service.list(repo);
    expect(list.current, isNull);
    expect(list.isDetached, isTrue);
    expect(list.head, first);
    expect(list.local.any((GitLocalBranch b) => b.isCurrent), isFalse);
  });

  testWidgets('uncommitted changes are never lost by switching', (_) async {
    await service.create(repo, 'other', checkout: true);
    await commit(repo, 'base', 'other\n');
    await commit(repo, 'extra');
    await service.checkout(repo, 'main');

    // A change to a file that differs blocks the switch, even with keep.
    File('$repo/base').writeAsStringSync('edited\n');
    await expectLater(service.checkout(repo, 'other', keepChanges: true),
        throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(read('base'), 'edited\n');
    File('$repo/base').writeAsStringSync('base\n');

    // So does an untracked file in the way.
    File('$repo/extra').writeAsStringSync('mine\n');
    await expectLater(service.checkout(repo, 'other'),
        throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(read('extra'), 'mine\n');
    File('$repo/extra').deleteSync();

    // Unrelated staged and unstaged changes are carried over on request.
    File('$repo/staged').writeAsStringSync('s\n');
    await engine.stage(repo, <String>['staged']);
    await expectLater(service.checkout(repo, 'other'),
        throwsA(isA<GitUncommittedChangesFailure>()));
    expect((await service.list(repo)).current, 'main');
    await service.checkout(repo, 'other', keepChanges: true);
    expect((await service.list(repo)).current, 'other');
    expect(read('staged'), 's\n');
    expect(read('base'), 'other\n');
    expect((await engine.status(repo)).added, contains('staged'));
  });

  testWidgets('upstream, tracking, update and prune', (_) async {
    final String bare = '${folder.path}/bare.git';
    Directory('$bare/objects').createSync(recursive: true);
    Directory('$bare/refs/heads').createSync(recursive: true);
    File('$bare/HEAD').writeAsStringSync('ref: refs/heads/main\n');
    File('$bare/config').writeAsStringSync('[core]\n\tbare = true\n');
    await engine.addRemote(repo, 'origin', 'https://x.invalid/a.git');
    final File config = File('$repo/.git/config');
    config.writeAsStringSync(config
        .readAsStringSync()
        .replaceFirst('https://x.invalid/a.git', bare));
    const GitRemoteService remotes = GitRemoteService(engine);
    await remotes.push(repo);

    // A new branch is pushed and starts tracking.
    await service.create(repo, 'topic', checkout: true);
    await commit(repo, 'topic-file');
    await remotes.push(repo, branch: 'topic');
    expect((await branch('topic')).upstream, 'origin/topic');

    final String two = '${folder.path}/two';
    await engine.clone(bare, two);
    await service.track(two, 'origin/topic', 'topic', checkout: false);
    expect((await branch('topic', two)).upstream, 'origin/topic');
    await service.removeUpstream(two, 'topic');
    expect((await branch('topic', two)).upstream, isNull);
    await service.setUpstream(two, 'topic', 'origin/topic');

    // Updating a branch that is not checked out moves only its ref.
    final String newer = await commit(repo, 'newer');
    await remotes.push(repo, branch: 'topic');
    final GitLocalBranch behind = await branch('topic', two);
    expect(await service.update(two, behind), GitBranchUpdate.fastForward);
    expect((await branch('topic', two)).id, newer);
    expect(File('$two/newer').existsSync(), isFalse);
    expect(await service.update(two, await branch('topic', two)),
        GitBranchUpdate.upToDate);

    // A branch deleted on the remote is pruned.
    File('$bare/refs/heads/topic').deleteSync();
    expect(await service.prune(two, 'origin'), <String>['origin/topic']);
    expect((await branch('topic', two)).upstreamGone, isTrue);
  });
}
