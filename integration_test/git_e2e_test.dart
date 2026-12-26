// Whole Source Control flows on Android, against a bare repository on the
// device. Authentication failures are covered by git_remote_test.dart and
// cancellation by git_clone_test.dart.
//
//   flutter test integration_test/git_e2e_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_advanced.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_merge.dart';
import 'package:pocket_code/services/git/git_remote.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Flow', email: 'flow@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  const ChannelGitHistory history = ChannelGitHistory();
  const GitBranchService branches = GitBranchService(engine, engine);
  const GitMergeService merges = GitMergeService(engine);
  const GitRemoteService remotes = GitRemoteService(engine);
  late Directory folder;
  late String bare;
  late String one;

  void write(String repo, String name, String text) =>
      File('$repo/$name').writeAsStringSync(text);

  String read(String repo, String name) =>
      File('$repo/$name').readAsStringSync();

  String head(String gitDir, [String branch = 'main']) =>
      File('$gitDir/refs/heads/$branch').readAsStringSync().trim();

  /// Stages everything and commits it, as the Source Control screen does.
  Future<void> commit(String repo, String message) async {
    await engine.stageAll(repo);
    await history.commit(repo, message);
  }

  Future<List<String>> log(String repo) async => <String>[
        for (final GitCommitInfo c in (await history.log(repo)).commits)
          c.summary,
      ];

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('e2e');
    bare = '${folder.path}/bare.git';
    one = '${folder.path}/one';
    Directory(one).createSync(recursive: true);
    Directory('$bare/objects').createSync(recursive: true);
    Directory('$bare/refs/heads').createSync(recursive: true);
    write(bare, 'HEAD', 'ref: refs/heads/main\n');
    write(bare, 'config', '[core]\n\tbare = true\n');

    await engine.init(one);
    await history.setIdentity(one, _identity);
    write(one, 'f', 'base\n');
    await commit(one, 'base');
    // Only https can be saved through the app, so the config is edited here.
    await engine.addRemote(one, 'origin', 'https://x.invalid/a.git');
    final File config = File('$one/.git/config');
    config.writeAsStringSync(config
        .readAsStringSync()
        .replaceFirst('https://x.invalid/a.git', bare));
    await remotes.push(one);
  });

  tearDown(() => folder.delete(recursive: true));

  Future<String> cloneTwo() async {
    final String two = '${folder.path}/two';
    await engine.clone(bare, two);
    await history.setIdentity(two, _identity);
    return two;
  }

  testWidgets('init, edit, stage, commit, branch, push', (_) async {
    await branches.create(one, 'topic', checkout: true);
    write(one, 'f', 'topic\n');
    await commit(one, 'on topic');
    await remotes.push(one, branch: 'topic', remoteBranch: 'topic');
    expect(head(bare, 'topic'), head('$one/.git', 'topic'));
    expect(head(bare), head('$one/.git'));
  });

  testWidgets('clone, commit, push, then fetch and fast-forward', (_) async {
    final String two = await cloneTwo();
    write(two, 'g', 'two\n');
    await commit(two, 'from two');
    await remotes.push(two);
    expect(head(bare), head('$two/.git'));

    await engine.fetch(one, 'origin');
    expect(File('$one/g').existsSync(), isFalse);
    expect((await remotes.pull(one)).outcome, GitPullOutcome.fastForward);
    expect(read(one, 'g'), 'two\n');
  });

  testWidgets('diverged, conflict, resolve, merge commit, push', (_) async {
    final String two = await cloneTwo();
    write(one, 'f', 'theirs\n');
    await commit(one, 'theirs');
    await remotes.push(one);
    write(two, 'f', 'ours\n');
    await commit(two, 'ours');

    await engine.fetch(two, 'origin');
    expect((await merges.mergeRemote(two, 'origin/main')).outcome,
        GitMergeOutcome.conflicts);
    await expectLater(history.commit(two, 'early'),
        throwsA(isA<MergeConflictFailure>()));

    write(two, 'f', 'both\n');
    await engine.stage(two, <String>['f']);
    await history.commit(two, 'merged');
    expect((await merges.state(two)).isMerging, isFalse);
    expect(await log(two), containsAll(<String>['merged', 'ours', 'theirs']));
    await remotes.push(two);
    expect(head(bare), head('$two/.git'));
  });

  testWidgets('stash, modify, apply', (_) async {
    write(one, 'f', 'work\n');
    await engine.stashCreate(one);
    write(one, 'other', 'meanwhile\n');
    await commit(one, 'meanwhile');
    final GitCommitEntry stash = (await engine.stashList(one)).single;
    expect((await engine.stashApply(one, stash.id)).outcome,
        GitApplyOutcome.completed);
    expect(read(one, 'f'), 'work\n');
    expect(read(one, 'other'), 'meanwhile\n');
  });

  testWidgets('cherry-pick, then revert it', (_) async {
    await branches.create(one, 'topic', checkout: true);
    write(one, 'picked', 'p\n');
    await commit(one, 'pick me');
    final String id = (await history.log(one)).commits.first.id;
    await branches.checkout(one, 'main');

    expect((await engine.cherryPick(one, id)).outcome,
        GitApplyOutcome.completed);
    expect(read(one, 'picked'), 'p\n');
    final String picked = (await history.log(one)).commits.first.id;
    expect((await engine.revert(one, picked)).outcome,
        GitApplyOutcome.completed);
    expect(File('$one/picked').existsSync(), isFalse);
    expect(await log(one), hasLength(3));
  });

  testWidgets('a missing remote fails without touching local work', (_) async {
    write(one, 'f', 'local\n');
    await commit(one, 'local');
    final String before = head('$one/.git');
    Directory(bare).deleteSync(recursive: true);
    await expectLater(remotes.push(one), throwsA(isA<AppFailure>()));
    await expectLater(remotes.pull(one), throwsA(isA<AppFailure>()));
    expect(head('$one/.git'), before);
    expect(read(one, 'f'), 'local\n');
  });
}
