// Conflict stages and resolution on Android with real repositories.
//
//   flutter test integration_test/git_conflict_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_branch.dart';
import 'package:pocket_code/services/git/git_conflict.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_merge.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Conflict', email: 'conflict@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  const ChannelGitHistory history = ChannelGitHistory();
  const GitMergeService merges = GitMergeService(engine);
  const GitBranchService branches = GitBranchService(engine, engine);
  late Directory folder;
  late String repo;

  File file(String name) => File('$repo/$name');

  void write(String name, String text) => file(name).writeAsStringSync(text);

  Future<void> commit() =>
      engine.commitAll(repo, message: 'change', identity: _identity);

  /// Commits [base], applies [theirs] on `topic` and [ours] on `main`, merges.
  Future<void> diverge({
    required void Function() base,
    required void Function() theirs,
    required void Function() ours,
  }) async {
    base();
    await commit();
    await branches.create(repo, 'topic', checkout: true);
    theirs();
    await commit();
    await branches.checkout(repo, 'main');
    ours();
    await commit();
    final GitMergeResult result = await merges.mergeLocal(repo, 'topic');
    expect(result.outcome, GitMergeOutcome.conflicts);
  }

  Future<void> diverge3() => diverge(
        base: () => write('f', 'base\n'),
        theirs: () => write('f', 'theirs\n'),
        ours: () => write('f', 'ours\n'),
      );

  Future<GitConflictType?> type(String name) async =>
      (await engine.status(repo))
          .conflicts
          .where((GitFileChange c) => c.path == name)
          .firstOrNull
          ?.conflict;

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('conflict');
    repo = '${folder.path}/repo';
    Directory(repo).createSync(recursive: true);
    await engine.init(repo);
    await history.setIdentity(repo, _identity);
    write('keep', 'keep\n');
    await commit();
  });

  tearDown(() => folder.delete(recursive: true));

  testWidgets('text: stages, manual edit, commit with two parents', (_) async {
    await diverge3();
    final String marked = file('f').readAsStringSync();
    final GitConflictDetail detail = await engine.conflictDetail(repo, 'f');
    expect(detail.base?.text, 'base\n');
    expect(detail.ours?.text, 'ours\n');
    expect(detail.theirs?.text, 'theirs\n');
    expect(file('f').readAsStringSync(), marked, reason: 'reading only');
    await expectLater(history.commit(repo, 'too early'),
        throwsA(isA<MergeConflictFailure>()));

    write('f', 'both\n');
    await engine.stage(repo, <String>['f']);
    expect((await merges.state(repo)).canCommit, isTrue);
    await history.commit(repo, 'merged');
    expect((await merges.state(repo)).isMerging, isFalse);
    expect(file('f').readAsStringSync(), 'both\n');
  });

  for (final GitConflictSide side in GitConflictSide.values) {
    testWidgets('accept ${side.name} takes that version', (_) async {
      await diverge3();
      await engine.acceptSide(repo, 'f', side);
      expect(file('f').readAsStringSync(), '${side.name}\n');
      expect((await merges.state(repo)).canCommit, isTrue);
    });
  }

  testWidgets('delete/modify: keeping and deleting', (_) async {
    await diverge(
      base: () {
        write('f', 'base\n');
        write('g', 'base g\n');
      },
      theirs: () {
        file('f').deleteSync();
        file('g').deleteSync();
      },
      ours: () {
        write('f', 'ours\n');
        write('g', 'ours g\n');
      },
    );
    expect(await type('f'), GitConflictType.deletedByThem);
    expect((await engine.conflictDetail(repo, 'f')).theirs, isNull);
    await engine.acceptSide(repo, 'f', GitConflictSide.theirs);
    expect(file('f').existsSync(), isFalse);
    await engine.acceptSide(repo, 'g', GitConflictSide.ours);
    expect(file('g').readAsStringSync(), 'ours g\n');
    expect((await merges.state(repo)).canCommit, isTrue);
  });

  testWidgets('add/add', (_) async {
    await diverge(
      base: () => write('other', 'x\n'),
      theirs: () => write('f', 'theirs\n'),
      ours: () => write('f', 'ours\n'),
    );
    expect(await type('f'), GitConflictType.bothAdded);
    expect((await engine.conflictDetail(repo, 'f')).base, isNull);
    await engine.acceptSide(repo, 'f', GitConflictSide.theirs);
    expect(file('f').readAsStringSync(), 'theirs\n');
  });

  testWidgets('rename against edit shows as delete/modify', (_) async {
    await diverge(
      base: () => write('f', 'one\ntwo\nthree\n'),
      theirs: () => file('f').renameSync('$repo/renamed'),
      ours: () => write('f', 'one\ntwo\nours\n'),
    );
    expect(await type('f'), GitConflictType.deletedByThem);
    expect(file('renamed').existsSync(), isTrue);
  });

  testWidgets('binary: no text, a side is taken byte for byte', (_) async {
    void bytes(int v) => file('b').writeAsBytesSync(<int>[0, v, 0, v]);
    await diverge(
      base: () => bytes(1),
      theirs: () => bytes(2),
      ours: () => bytes(3),
    );
    final GitConflictDetail detail = await engine.conflictDetail(repo, 'b');
    expect(detail.isBinary, isTrue);
    expect(detail.ours?.text, isNull);
    await engine.acceptSide(repo, 'b', GitConflictSide.theirs);
    expect(file('b').readAsBytesSync(), <int>[0, 2, 0, 2]);
  });

  testWidgets('abort undoes resolutions; clean paths are refused', (_) async {
    await diverge3();
    await expectLater(
        engine.conflictDetail(repo, 'keep'), throwsA(isA<AppFailure>()));
    await engine.acceptSide(repo, 'f', GitConflictSide.theirs);
    await merges.abort(repo);
    expect(file('f').readAsStringSync(), 'ours\n');
    expect((await merges.state(repo)).isMerging, isFalse);
  });
}
