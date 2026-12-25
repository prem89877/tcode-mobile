// Merge, merge state and abort on Android with real repositories.
//
//   flutter test integration_test/git_merge_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_merge.dart';
import 'package:pocket_code/services/git/git_remote.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Merge', email: 'merge@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  const ChannelGitHistory history = ChannelGitHistory();
  const GitMergeService merges = GitMergeService(engine);
  const GitBranchService branches = GitBranchService(engine, engine);
  late Directory folder;
  late String repo;

  void write(String file, String text) =>
      File('$repo/$file').writeAsStringSync(text);

  String read(String file) => File('$repo/$file').readAsStringSync();

  Future<String> commit(String file, String text) async {
    write(file, text);
    return (await engine.commitAll(repo, message: file, identity: _identity))
        .id;
  }

  Future<String> head() async => (await branches.list(repo)).head!;

  /// `topic` changes [file]; with [diverge], `main` then changes [other].
  Future<String> topic(
      {String file = 'topic', String? diverge, String other = 'main\n'}) async {
    await branches.create(repo, 'topic', checkout: true);
    final String tip = await commit(file, 'topic\n');
    await branches.checkout(repo, 'main');
    if (diverge != null) {
      await commit(diverge, other);
    }
    return tip;
  }

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('merge');
    repo = '${folder.path}/repo';
    Directory(repo).createSync(recursive: true);
    await engine.init(repo);
    await history.setIdentity(repo, _identity);
    await commit('base', 'base\n');
  });

  tearDown(() => folder.delete(recursive: true));

  testWidgets('fast-forward, then already up to date', (_) async {
    final String tip = await topic();
    final GitMergeResult result = await merges.mergeLocal(repo, 'topic');
    expect(result.outcome, GitMergeOutcome.completed);
    expect(result.fastForward, isTrue);
    expect(await head(), tip);
    expect((await merges.mergeLocal(repo, 'topic')).outcome,
        GitMergeOutcome.upToDate);
  });

  testWidgets('a clean three-way merge is not committed by itself', (_) async {
    final String tip = await topic(diverge: 'main');
    final String before = await head();
    final GitMergeResult result = await merges.mergeLocal(repo, 'topic');
    expect(result.needsCommit, isTrue);
    expect(await head(), before);
    final GitMergeState state = await merges.state(repo);
    expect(state.canCommit, isTrue);
    expect(state.mergeHead, tip);
    expect(state.message, contains('topic'));
    final GitCommit made = await history.commit(repo, state.message!);
    expect((await history.show(repo, made.id)).commit.parents,
        <String>[before, tip]);
    expect((await merges.state(repo)).state, GitRepositoryState.clean);
  });

  testWidgets('fast-forward modes', (_) async {
    await topic();
    final String before = await head();
    expect(
        (await merges.mergeLocal(repo, 'topic',
                mode: GitMergeMode.noFastForward))
            .needsCommit,
        isTrue);
    expect(await head(), before);
    await merges.abort(repo);
    await commit('main', 'main\n');
    await expectLater(
        merges.mergeLocal(repo, 'topic', mode: GitMergeMode.fastForwardOnly),
        throwsA(isA<GitDivergedFailure>()));
  });

  testWidgets('conflicts keep the merge state until aborted', (_) async {
    final String tip = await topic(file: 'base', diverge: 'base');
    final String before = await head();
    final GitMergeResult result = await merges.mergeLocal(repo, 'topic');
    expect(result.outcome, GitMergeOutcome.conflicts);
    expect(result.conflicts, <String>['base']);
    expect(read('base'), contains('<<<<<<<'));
    final GitMergeState state = await merges.state(repo);
    expect(state.isMerging, isTrue);
    expect(state.canCommit, isFalse);
    expect(state.mergeHead, tip);
    expect(state.conflicts, <String>['base']);

    // No second merge.
    await expectLater(merges.mergeLocal(repo, 'topic'),
        throwsA(isA<UnsupportedOperationFailure>()));

    write('base', 'half resolved\n');
    expect((await merges.abort(repo)).outcome, GitMergeOutcome.aborted);
    expect(read('base'), 'main\n');
    expect(await head(), before);
    expect((await engine.status(repo)).isClean, isTrue);
    expect((await merges.state(repo)).state, GitRepositoryState.clean);
    await expectLater(
        merges.abort(repo), throwsA(isA<UnsupportedOperationFailure>()));
  });

  testWidgets('abort never drops changes the merge did not make', (_) async {
    await topic(diverge: 'main');
    await merges.mergeLocal(repo, 'topic');
    write('base', 'mine\n');
    await expectLater(
        merges.abort(repo), throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(read('base'), 'mine\n');
    write('base', 'base\n');
    write('notes', 'untracked\n');
    await merges.abort(repo);
    expect(File('$repo/topic').existsSync(), isFalse);
    expect(read('notes'), 'untracked\n');
  });

  testWidgets('a dirty work tree or index refuses the merge', (_) async {
    await topic(diverge: 'main');
    final String before = await head();
    Future<void> refused() => expectLater(merges.mergeLocal(repo, 'topic'),
        throwsA(isA<GitDirtyWorktreeFailure>()));

    write('base', 'edited\n');
    await refused();
    await engine.stage(repo, <String>['base']);
    await refused();
    expect(read('base'), 'edited\n');
    write('base', 'base\n');
    await engine.stage(repo, <String>['base']);

    write('topic', 'in the way\n');
    await refused();
    expect(read('topic'), 'in the way\n');
    expect(await head(), before);
    expect((await merges.state(repo)).state, GitRepositoryState.clean);
  });

  testWidgets('a locked repository and a damaged MERGE_HEAD', (_) async {
    await topic(diverge: 'main');
    File('$repo/.git/index.lock').writeAsStringSync('');
    await expectLater(merges.mergeLocal(repo, 'topic'),
        throwsA(isA<RepositoryLockedFailure>()));
    File('$repo/.git/index.lock').deleteSync();

    // Written by hand only to build the broken fixture.
    File('$repo/.git/MERGE_HEAD').writeAsStringSync('${'0' * 40}\n');
    final GitMergeState state = await merges.state(repo);
    expect(state.isMerging, isTrue);
    expect(state.isValid, isFalse);
    expect(state.canCommit, isFalse);
    await expectLater(merges.mergeLocal(repo, 'topic'),
        throwsA(isA<UnsupportedOperationFailure>()));
    await merges.abort(repo);
    expect((await merges.state(repo)).state, GitRepositoryState.clean);
  });

  testWidgets('a fetched remote-tracking branch is merged', (_) async {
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
    final String two = '${folder.path}/two';
    await engine.clone(bare, two);
    final String newer = await commit('newer', 'n\n');
    await remotes.push(repo);

    await engine.fetch(two, 'origin');
    final GitMergeResult result = await merges.mergeRemote(two, 'origin/main');
    expect(result.fastForward, isTrue);
    expect(result.head, newer);
    expect(File('$two/newer').existsSync(), isTrue);
  });
}
