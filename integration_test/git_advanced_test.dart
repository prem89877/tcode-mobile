// Stash, revert and cherry-pick on Android with real repositories.
//
//   flutter test integration_test/git_advanced_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_advanced.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_conflict.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Advanced', email: 'advanced@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  const ChannelGitHistory history = ChannelGitHistory();
  const GitBranchService branches = GitBranchService(engine, engine);
  late Directory folder;
  late String repo;

  File file(String name) => File('$repo/$name');

  void write(String name, String text) => file(name).writeAsStringSync(text);

  String read(String name) => file(name).readAsStringSync();

  Future<void> commit(String message) =>
      engine.commitAll(repo, message: message, identity: _identity);

  Future<GitCommitEntry> find(String summary) async =>
      (await engine.pickableCommits(repo))
          .firstWhere((GitCommitEntry c) => c.summary == summary);

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('advanced');
    repo = '${folder.path}/repo';
    Directory(repo).createSync(recursive: true);
    await engine.init(repo);
    await history.setIdentity(repo, _identity);
    write('f', 'base\n');
    await commit('base');
  });

  tearDown(() => folder.deleteSync(recursive: true));

  testWidgets('stash: create, show, apply, pop, drop', (_) async {
    write('f', 'work\n');
    await engine.stashCreate(repo, message: "it's {mine}");
    expect(read('f'), 'base\n');
    GitCommitEntry stash = (await engine.stashList(repo)).single;
    expect(stash.summary, "it's {mine}");
    expect(await engine.stashFiles(repo, stash.id), <String>['f']);

    expect((await engine.stashApply(repo, stash.id)).outcome,
        GitApplyOutcome.completed);
    expect(read('f'), 'work\n');
    expect(await engine.stashList(repo), hasLength(1));

    // A dirty tree refuses a second apply.
    await expectLater(
        engine.stashApply(repo, stash.id), throwsA(isA<AppFailure>()));
    write('f', 'base\n');
    await engine.stashApply(repo, stash.id, drop: true);
    expect(await engine.stashList(repo), isEmpty);

    await engine.stashCreate(repo);
    stash = (await engine.stashList(repo)).single;
    await engine.stashDrop(repo, stash.id);
    expect(await engine.stashList(repo), isEmpty);
  });

  testWidgets('stash: untracked files only when asked', (_) async {
    write('new', 'n\n');
    await expectLater(engine.stashCreate(repo), throwsA(isA<AppFailure>()));
    expect(read('new'), 'n\n');

    await engine.stashCreate(repo, includeUntracked: true);
    expect(file('new').existsSync(), isFalse);
    final GitCommitEntry stash = (await engine.stashList(repo)).single;
    expect(await engine.stashFiles(repo, stash.id), <String>['new']);

    // Never over a file that is in the way.
    write('new', 'other\n');
    await expectLater(
        engine.stashApply(repo, stash.id), throwsA(isA<AppFailure>()));
    expect(read('new'), 'other\n');
    file('new').deleteSync();
    await engine.stashApply(repo, stash.id, drop: true);
    expect(read('new'), 'n\n');
  });

  Future<GitCommitEntry> stashConflict() async {
    write('f', 'stashed\n');
    await engine.stashCreate(repo);
    write('f', 'committed\n');
    await commit('committed');
    final GitCommitEntry stash = (await engine.stashList(repo)).single;
    final GitApplyResult result =
        await engine.stashApply(repo, stash.id, drop: true);
    expect(result.outcome, GitApplyOutcome.conflicts);
    expect(result.conflicts, <String>['f']);
    return stash;
  }

  testWidgets('stash pop conflict: kept, blocks others, abort', (_) async {
    final GitCommitEntry stash = await stashConflict();
    expect((await engine.stashList(repo)).single.id, stash.id);
    expect((await engine.operationState(repo)).kind, GitOperationKind.stash);
    await expectLater(engine.cherryPick(repo, (await find('base')).id),
        throwsA(isA<AppFailure>()));

    await engine.abortOperation(repo);
    expect(read('f'), 'committed\n');
    expect((await engine.operationState(repo)).kind, GitOperationKind.none);
    expect(await engine.stashList(repo), hasLength(1));
  });

  testWidgets('stash conflict is resolved like any other', (_) async {
    await stashConflict();
    final GitConflictDetail detail = await engine.conflictDetail(repo, 'f');
    expect(detail.canAccept, isTrue);
    await engine.acceptSide(repo, 'f', GitConflictSide.theirs);
    expect(read('f'), 'stashed\n');
    expect((await engine.operationState(repo)).kind, GitOperationKind.none);
  });

  testWidgets('revert makes a new commit', (_) async {
    write('f', 'second\n');
    await commit('second');
    final GitCommitEntry second = await find('second');
    expect(second.inHead, isTrue);

    expect((await engine.revert(repo, second.id)).outcome,
        GitApplyOutcome.completed);
    expect(read('f'), 'base\n');
    expect((await find('second')).inHead, isTrue);
    expect((await find('Revert "second"')).inHead, isTrue);
  });

  testWidgets('revert conflict: abort, then resolve and commit', (_) async {
    write('f', 'second\n');
    await commit('second');
    final String second = (await find('second')).id;
    write('f', 'third\n');
    await commit('third');

    expect((await engine.revert(repo, second)).outcome,
        GitApplyOutcome.conflicts);
    expect((await engine.operationState(repo)).kind, GitOperationKind.revert);
    await engine.abortOperation(repo);
    expect(read('f'), 'third\n');
    expect((await engine.operationState(repo)).kind, GitOperationKind.none);

    await engine.revert(repo, second);
    await engine.acceptSide(repo, 'f', GitConflictSide.theirs);
    final GitOperationState state = await engine.operationState(repo);
    expect(state.canContinue, isTrue);
    await history.commit(repo, state.message!);
    expect((await engine.operationState(repo)).kind, GitOperationKind.none);
    expect(read('f'), 'base\n');
  });

  Future<String> topic(String name, String text) async {
    await branches.create(repo, 'topic', checkout: true);
    write(name, text);
    await commit('topic change');
    final String id = (await find('topic change')).id;
    await branches.checkout(repo, 'main');
    return id;
  }

  testWidgets('cherry-pick, then the same change is empty', (_) async {
    final String id = await topic('g', 'g\n');
    expect((await find('topic change')).inHead, isFalse);
    expect((await engine.cherryPick(repo, id)).outcome,
        GitApplyOutcome.completed);
    expect(read('g'), 'g\n');
    expect((await engine.cherryPick(repo, id)).outcome, GitApplyOutcome.empty);
  });

  testWidgets('cherry-pick conflict: protect, abort, continue', (_) async {
    final String id = await topic('f', 'topic\n');
    write('f', 'main\n');
    await commit('main change');

    expect((await engine.cherryPick(repo, id)).outcome,
        GitApplyOutcome.conflicts);
    expect(
        (await engine.operationState(repo)).kind, GitOperationKind.cherryPick);
    await expectLater(
        engine.stashCreate(repo), throwsA(isA<AppFailure>()));
    await expectLater(
        engine.revert(repo, id), throwsA(isA<AppFailure>()));
    await engine.abortOperation(repo);
    expect(read('f'), 'main\n');

    await engine.cherryPick(repo, id);
    write('f', 'both\n');
    await engine.stage(repo, <String>['f']);
    final GitOperationState state = await engine.operationState(repo);
    await history.commit(repo, state.message!);
    expect((await engine.operationState(repo)).kind, GitOperationKind.none);
    expect(read('f'), 'both\n');
  });
}
