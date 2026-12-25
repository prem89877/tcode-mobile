// Fetch, pull and push on Android against bare repositories on the device.
//
//   flutter test integration_test/git_sync_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';
import 'package:pocket_code/services/git/git_remote.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Sync', email: 'sync@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  late Directory folder;
  late String bare;
  late String one;
  late String two;

  Future<void> commit(String repository, String file, [String? text]) async {
    File('$repository/$file').writeAsStringSync(text ?? '$file\n');
    await engine.commitAll(repository, message: file, identity: _identity);
  }

  String head(String gitDir, [String branch = 'main']) =>
      File('$gitDir/refs/heads/$branch').readAsStringSync().trim();

  /// Only https can be saved through the app, so the config is edited here.
  Future<void> link(String repository) async {
    await engine.addRemote(repository, 'origin', 'https://x.invalid/a.git');
    final File config = File('$repository/.git/config');
    config.writeAsStringSync(config
        .readAsStringSync()
        .replaceFirst('https://x.invalid/a.git', bare));
  }

  Future<GitPushResult> push(String repository) =>
      const GitRemoteService(engine).push(repository);

  Future<GitPullResult> pull(String repository, {bool merge = false}) =>
      const GitRemoteService(engine).pull(repository, allowMerge: merge);

  setUp(() async {
    folder = await (await getTemporaryDirectory()).createTemp('sync');
    bare = '${folder.path}/bare.git';
    one = '${folder.path}/one';
    two = '${folder.path}/two';
    Directory(one).createSync(recursive: true);
    await engine.init(one);
    await commit(one, 'base');
    // A bare repository made by hand: HEAD, objects and refs.
    Directory('$bare/objects').createSync(recursive: true);
    Directory('$bare/refs/heads').createSync(recursive: true);
    File('$bare/HEAD').writeAsStringSync('ref: refs/heads/main\n');
    File('$bare/config').writeAsStringSync('[core]\n\tbare = true\n');
    await link(one);
    await push(one);
    await engine.clone(bare, two);
    await const ChannelGitHistory().setIdentity(two, _identity);
  });

  tearDown(() => folder.delete(recursive: true));

  testWidgets('push, fetch and a fast-forward pull', (_) async {
    expect((await engine.remotes(one)).upstream, 'origin');
    await commit(one, 'next');
    await push(one);
    expect(head(bare), head('$one/.git'));
    await engine.fetch(two, 'origin');
    expect(File('$two/next').existsSync(), isFalse);
    expect((await pull(two)).outcome, GitPullOutcome.fastForward);
    expect(File('$two/next').existsSync(), isTrue);
    expect((await pull(two)).outcome, GitPullOutcome.upToDate);
  });

  testWidgets('a diverged branch is rejected, then merged on request',
      (_) async {
    await commit(one, 'theirs');
    await push(one);
    await commit(two, 'ours');
    final String before = head('$two/.git');
    final String remote = head(bare);
    await expectLater(push(two), throwsA(isA<GitNonFastForwardFailure>()));
    expect(head(bare), remote);
    await expectLater(pull(two), throwsA(isA<GitDivergedFailure>()));
    expect(head('$two/.git'), before);
    expect((await pull(two, merge: true)).outcome, GitPullOutcome.merged);
    expect(File('$two/theirs').existsSync(), isTrue);
    await push(two);
    expect(head(bare), head('$two/.git'));
  });

  testWidgets('a conflicting merge changes nothing', (_) async {
    await commit(one, 'base', 'theirs\n');
    await push(one);
    await commit(two, 'base', 'ours\n');
    final String before = head('$two/.git');
    await expectLater(
        pull(two, merge: true), throwsA(isA<GitPullConflictFailure>()));
    expect(head('$two/.git'), before);
    expect(File('$two/base').readAsStringSync(), 'ours\n');
  });

  testWidgets('local and untracked files are never overwritten', (_) async {
    await commit(one, 'new');
    await push(one);
    File('$two/new').writeAsStringSync('mine\n');
    await expectLater(pull(two), throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(File('$two/new').readAsStringSync(), 'mine\n');
    File('$two/new').deleteSync();
    File('$two/base').writeAsStringSync('edited\n');
    await expectLater(pull(two), throwsA(isA<GitDirtyWorktreeFailure>()));
    expect(File('$two/base').readAsStringSync(), 'edited\n');
  });

  testWidgets('a new branch is pushed under a chosen name', (_) async {
    await const GitRemoteService(engine)
        .push(two, branch: 'main', remoteBranch: 'topic');
    expect(head(bare, 'topic'), head('$two/.git'));
  });

  testWidgets('a deleted remote branch or repository is reported', (_) async {
    File('$bare/refs/heads/main').deleteSync();
    await expectLater(
        pull(two), throwsA(isA<GitRemoteBranchMissingFailure>()));
    Directory(bare).deleteSync(recursive: true);
    await expectLater(pull(two), throwsA(isA<RepositoryNotFoundFailure>()));
  });
}
