// Status and staging on real repositories, on a device or emulator:
//
//   flutter test integration_test/git_status_test.dart --flavor full -d <id>
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_engine.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Test', email: 'test@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const GitEngine engine = ChannelGitEngine();
  late Directory folder;

  setUp(() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    folder = await documents.createTemp('git_status_');
    await engine.init(folder.path);
  });

  tearDown(() async {
    await folder.delete(recursive: true);
  });

  File file(String path) => File('${folder.path}/$path');
  void write(String path, String text) => file(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  Future<void> commit() async {
    await engine.commitAll(folder.path, message: 'm', identity: _identity);
  }

  /// `path: staged/unstaged` for every entry.
  Future<Map<String, String>> changes() async => <String, String>{
        for (final GitFileChange c
            in (await engine.status(folder.path)).entries)
          c.path: '${c.staged?.name ?? '-'}/${c.unstaged?.name ?? '-'}',
      };

  testWidgets('index and work tree are told apart', (WidgetTester _) async {
    write('m.txt', '1\n');
    write('d.txt', '2\n');
    await commit();
    write('m.txt', 'staged\n');
    write('n.txt', 'new\n');
    await engine.stage(folder.path, <String>['m.txt']);
    write('m.txt', 'edited again\n');
    file('d.txt').deleteSync();

    expect(await changes(), <String, String>{
      'd.txt': '-/deleted',
      'm.txt': 'modified/modified',
      'n.txt': '-/untracked',
    });
    expect(file('m.txt').readAsStringSync(), 'edited again\n');

    await engine.stage(folder.path, <String>['d.txt']);
    expect((await changes())['d.txt'], 'deleted/-');
    await engine.unstage(folder.path, <String>['d.txt', 'm.txt']);
    expect((await changes())['d.txt'], '-/deleted');
    expect((await changes())['m.txt'], '-/modified');
    expect(file('d.txt').existsSync(), isFalse);
  });

  testWidgets('special paths are literal, ignored files stay out',
      (WidgetTester _) async {
    const String odd = 'dir with space/ünï ☃ [1] #.txt';
    write(odd, 'x\n');
    write('a*.txt', 'star\n');
    write('ab.txt', 'b\n');
    write('.gitignore', '*.log\n');
    write('skip.log', 'no\n');

    await engine.stage(folder.path, <String>[odd, 'a*.txt', 'skip.log']);
    expect(await changes(), <String, String>{
      '.gitignore': '-/untracked',
      'a*.txt': 'added/-',
      'ab.txt': '-/untracked',
      odd: 'added/-',
    });

    // Before the first commit there is no HEAD to reset to.
    await engine.unstage(folder.path, <String>[odd]);
    expect((await changes())[odd], '-/untracked');
    await engine.stageAll(folder.path);
    expect((await changes()).values.toSet(), <String>{'added/-'});
    expect((await changes()).containsKey('skip.log'), isFalse);
    await engine.unstageAll(folder.path);
    expect((await changes()).values.toSet(), <String>{'-/untracked'});
    await engine.unstageAll(folder.path);
    expect(file('skip.log').readAsStringSync(), 'no\n');
  });

  testWidgets('renames and copies are found once staged',
      (WidgetTester _) async {
    write('old.txt', 'the same content\n' * 5);
    await commit();
    file('old.txt').renameSync('${folder.path}/new.txt');
    expect(await changes(), <String, String>{
      'new.txt': '-/untracked',
      'old.txt': '-/deleted',
    });

    await engine.stageAll(folder.path);
    GitFileChange moved = (await engine.status(folder.path)).entries.single;
    expect(moved.staged, GitChangeType.renamed);
    expect(moved.oldPath, 'old.txt');
    await engine.unstage(folder.path, <String>['new.txt', 'old.txt']);
    expect((await changes()).length, 2);

    write('copy.txt', 'the same content\n' * 5);
    await engine.stageAll(folder.path);
    final List<GitFileChange> both =
        (await engine.status(folder.path)).entries;
    expect(both.map((GitFileChange c) => c.staged).toSet(),
        <GitChangeType>{GitChangeType.renamed, GitChangeType.copied});
    moved = both.first;
    expect(moved.oldPath, 'old.txt');
  });

  testWidgets('a conflict is only resolved by staging that file',
      (WidgetTester _) async {
    write('c.txt', 'base\n');
    await commit();
    _writeConflict(folder, 'c.txt', 'base\n');
    write('other.txt', 'o\n');

    GitStatus status = await engine.status(folder.path);
    expect(status.conflicts.single.conflict, GitConflictType.bothModified);
    await expectLater(
      engine.unstage(folder.path, <String>['c.txt']),
      throwsA(isA<MergeConflictFailure>()),
    );
    await engine.stageAll(folder.path);
    await engine.unstageAll(folder.path);
    await engine.stageAll(folder.path);
    status = await engine.status(folder.path);
    expect(status.conflicting, <String>['c.txt']);
    expect((await changes())['other.txt'], 'added/-');

    await engine.stage(folder.path, <String>['c.txt']);
    expect((await engine.status(folder.path)).conflicting, isEmpty);
  });

  testWidgets('concurrent calls are serialized', (WidgetTester _) async {
    final List<String> names = <String>[
      for (int i = 0; i < 20; i++) 'f$i.txt',
    ];
    for (final String name in names) {
      write(name, name);
    }
    await Future.wait(<Future<Object?>>[
      for (final String name in names) ...<Future<Object?>>[
        engine.stage(folder.path, <String>[name]),
        engine.status(folder.path),
      ],
    ]);
    expect((await engine.status(folder.path)).added.length, 20);
  });

  testWidgets('paths outside the repository are refused',
      (WidgetTester _) async {
    for (final String path in <String>[
      '../x',
      '/etc/hosts',
      '.git/config',
      'a/../../x',
      '',
      '.',
    ]) {
      await expectLater(
        engine.stage(folder.path, <String>[path]),
        throwsA(isA<InvalidNameFailure>()),
        reason: path,
      );
    }
    expect(engine.stagingCapabilities.hunkStaging, isFalse);
  });
}

/// Replaces the index with the three stages of a merge conflict (format v2).
void _writeConflict(Directory folder, String name, String committed) {
  final List<int> blob =
      sha1.convert(utf8.encode('blob ${committed.length}\x00$committed')).bytes;
  final BytesBuilder out = BytesBuilder()..add(ascii.encode('DIRC'));
  void number(int value, [int size = 4]) {
    for (int shift = (size - 1) * 8; shift >= 0; shift -= 8) {
      out.addByte((value >> shift) & 0xff);
    }
  }

  number(2);
  number(3);
  final List<int> bytes = utf8.encode(name);
  for (int stage = 1; stage <= 3; stage++) {
    for (int field = 0; field < 10; field++) {
      number(field == 6 ? 0x81A4 : 0); // mode 100644
    }
    out.add(blob);
    number((stage << 12) | bytes.length, 2);
    out.add(bytes);
    // NUL padding to a multiple of eight, at least one.
    out.add(List<int>.filled(8 - (62 + bytes.length) % 8, 0));
  }
  final Uint8List body = out.toBytes();
  File('${folder.path}/.git/index')
      .writeAsBytesSync(<int>[...body, ...sha1.convert(body).bytes]);
}
