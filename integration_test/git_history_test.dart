// Commit, diff, history and reset on real repositories, on a device or emulator:
//
//   flutter test integration_test/git_history_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';
import 'package:pocket_code/services/git/git_history.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const GitEngine engine = ChannelGitEngine();
  const GitHistoryEngine history = ChannelGitHistory();
  const GitIdentity identity =
      GitIdentity(name: 'Test', email: 'test@example.invalid');
  late Directory folder;

  setUp(() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    folder = await documents.createTemp('git_history_');
    await engine.init(folder.path);
  });

  tearDown(() async {
    await folder.delete(recursive: true);
  });

  File file(String path) => File('${folder.path}/$path');
  void write(String path, String text) => file(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  Future<String> commit(String message) async {
    await engine.stageAll(folder.path);
    return (await history.commit(folder.path, message)).id;
  }

  Future<List<GitFileDiff>> diff({required bool staged}) async =>
      (await history.diff(folder.path, staged: staged)).files;

  testWidgets('identity and staged-only commits', (WidgetTester _) async {
    write('a.txt', '1\n');
    await engine.stageAll(folder.path);
    expect(await history.identity(folder.path), isNull);
    await expectLater(history.commit(folder.path, 'm'),
        throwsA(isA<GitIdentityMissingFailure>()));
    await history.setIdentity(folder.path, identity);
    expect((await history.identity(folder.path))?.email, identity.email);
    expect(file('.git/config').readAsStringSync(), isNot(contains('hooksPath')));

    write('b.txt', 'not staged\n');
    await history.commit(folder.path, 'नमस्ते');
    final GitCommitInfo first = (await history.log(folder.path)).commits.single;
    expect(first.message, 'नमस्ते');
    expect(first.parents, isEmpty);
    expect(first.files.map((GitChangedFile f) => f.path), <String>['a.txt']);
    await expectLater(history.commit(folder.path, 'again'),
        throwsA(isA<NothingToCommitFailure>()));
  });

  testWidgets('staged and unstaged diffs, renames and endings',
      (WidgetTester _) async {
    await history.setIdentity(folder.path, identity);
    write('m.txt', 'one\r\ntwo\r\n');
    write('old.txt', 'same content\n' * 5);
    await commit('base');
    write('m.txt', 'one\r\nदो\r\n');
    file('old.txt').renameSync(file('new.txt').path);
    await engine.stageAll(folder.path);
    write('m.txt', 'one\r\nदो\r\nthree');
    write('u.txt', 'untracked\n');

    final List<GitFileDiff> staged = await diff(staged: true);
    final GitFileDiff renamed =
        staged.firstWhere((GitFileDiff f) => f.path == 'new.txt');
    expect(renamed.change, GitDiffChange.renamed);
    expect(renamed.oldPath, 'old.txt');
    final List<GitDiffLine> lines = staged
        .firstWhere((GitFileDiff f) => f.path == 'm.txt')
        .hunks
        .single
        .lines;
    expect(lines.map((GitDiffLine l) => l.text),
        <String>['one\r', 'two\r', 'दो\r']);

    final List<GitFileDiff> unstaged = await diff(staged: false);
    expect(unstaged.map((GitFileDiff f) => f.path), <String>['m.txt', 'u.txt']);
    expect(unstaged.first.hunks.single.lines.last.noNewline, isTrue);
    expect(unstaged.last.change, GitDiffChange.untracked);
  });

  testWidgets('binary and large files are flagged, not loaded',
      (WidgetTester _) async {
    file('bin').writeAsBytesSync(<int>[0, 1, 2, 0]);
    write('big.txt', 'x\n' * (600 * 1024));
    final List<GitFileDiff> files = await diff(staged: false);
    expect(files.firstWhere((GitFileDiff f) => f.path == 'bin').binary, isTrue);
    final GitFileDiff big =
        files.firstWhere((GitFileDiff f) => f.path == 'big.txt');
    expect(big.tooLarge, isTrue);
    expect(big.hunks, isEmpty);
  });

  testWidgets('pages, merge commits and details', (WidgetTester _) async {
    await history.setIdentity(folder.path, identity);
    write('a.txt', 'a\n');
    final String a = await commit('a');
    write('b.txt', 'b\n');
    final String b = await commit('b');
    await history.reset(folder.path, a, GitResetMode.mixed);
    file('b.txt').deleteSync();
    write('c.txt', 'c\n');
    final String c = await commit('c');

    final GitLogPage page = await history.log(folder.path, limit: 1);
    expect(page.commits.single.id, c);
    expect(page.hasMore, isTrue);
    expect((await history.log(folder.path, skip: 1)).commits.single.id, a);

    write('.git/MERGE_HEAD', '$b\n');
    final String merge = await commit('merge');
    final GitCommitDetails details = await history.show(folder.path, merge);
    expect(details.commit.parents, <String>[c, b]);
    expect(details.commit.isMerge, isTrue);
    expect((await history.log(folder.path)).commits, hasLength(4));
  });

  testWidgets('soft, mixed and guarded hard reset', (WidgetTester _) async {
    await history.setIdentity(folder.path, identity);
    write('a.txt', '1\n');
    write('mine.txt', 'committed\n');
    final String first = await commit('first');
    write('a.txt', '2\n');
    file('mine.txt').deleteSync();
    final String second = await commit('second');

    await history.reset(folder.path, first, GitResetMode.soft);
    expect((await engine.status(folder.path)).changed, <String>['a.txt']);
    await history.reset(folder.path, second, GitResetMode.mixed);
    expect((await engine.status(folder.path)).isClean, isTrue);

    write('a.txt', 'work\n');
    write('keep.txt', 'untracked\n');
    final GitResetPreview stale =
        await history.resetPreview(folder.path, 'HEAD');
    expect(stale.lostFiles, <String>['a.txt']);
    write('a.txt', 'more work\n');
    await expectLater(
        history.reset(folder.path, 'HEAD', GitResetMode.hard, confirmed: stale),
        throwsA(isA<GitResetConfirmationFailure>()));
    expect(file('a.txt').readAsStringSync(), 'more work\n');

    write('mine.txt', 'do not lose me\n');
    final GitResetPreview blocked =
        await history.resetPreview(folder.path, first);
    expect(blocked.blockedFiles, <String>['mine.txt']);
    await expectLater(
        history.reset(folder.path, first, GitResetMode.hard,
            confirmed: blocked),
        throwsA(isA<InvalidNameFailure>()));
    expect(file('mine.txt').readAsStringSync(), 'do not lose me\n');
    file('mine.txt').deleteSync();

    await history.reset(folder.path, 'HEAD', GitResetMode.hard,
        confirmed: await history.resetPreview(folder.path, 'HEAD'));
    expect(file('a.txt').readAsStringSync(), '2\n');
    expect(file('keep.txt').readAsStringSync(), 'untracked\n');
  });
}
