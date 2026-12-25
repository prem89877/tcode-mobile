// Real clone on Android: Dart -> method channel -> JGit -> app storage, from
// local fixtures. Local sources are accepted by debug builds only.
//
//   flutter test integration_test/git_clone_test.dart --flavor full -d <id>
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/git/channel_git_engine.dart';
import 'package:pocket_code/services/git/git_clone.dart';
import 'package:pocket_code/services/git/git_engine.dart';

const GitIdentity _identity =
    GitIdentity(name: 'Clone', email: 'clone@example.invalid');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const ChannelGitEngine engine =
      ChannelGitEngine(MethodChannel('dev.tcode.mobile/git'), true);
  late Directory folder;
  late Directory source;

  setUp(() async {
    final Directory documents = await getApplicationDocumentsDirectory();
    folder = await documents.createTemp('git_clone_');
    source = Directory('${folder.path}/source')..createSync();
  });

  tearDown(() async {
    await folder.delete(recursive: true);
  });

  void write(String path, String text) {
    File('${source.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  Future<void> commitSource() async {
    await engine.init(source.path);
    await engine.commitAll(source.path, message: 'Fixture', identity: _identity);
  }

  /// Turns the fixture's `.git` into a bare repository.
  String bare() {
    final String path = '${folder.path}/origin.git';
    Directory('${source.path}/.git').renameSync(path);
    final File config = File('$path/config');
    config.writeAsStringSync(
      config.readAsStringSync().replaceFirst('bare = false', 'bare = true'),
    );
    return path;
  }

  List<String> leftovers() => folder
      .listSync()
      .map((FileSystemEntity e) => e.path.split('/').last)
      .where((String name) => name != 'source' && name != 'origin.git')
      .toList();

  testWidgets('clones nested and hidden files and opens them', (_) async {
    write('a.txt', 'one\n');
    write('src/deep/er/b.txt', 'two\n');
    write('.gitignore', '*.log\n');
    write('.config/settings.json', '{}\n');
    await commitSource();
    final String target = '${folder.path}/work/copy';
    final List<GitCloneProgress> seen = <GitCloneProgress>[];

    await engine.clone(bare(), target, onProgress: seen.add);

    expect(File('$target/a.txt').readAsStringSync(), 'one\n');
    expect(File('$target/src/deep/er/b.txt').readAsStringSync(), 'two\n');
    expect(File('$target/.gitignore').existsSync(), isTrue);
    expect(File('$target/.config/settings.json').existsSync(), isTrue);
    expect((await engine.status(target)).isClean, isTrue);
    final GitDiscovery found =
        await engine.discover(target, boundary: target);
    expect((found as GitRepositoryFound).repository.branch, 'main');
    expect(seen, isNotEmpty);
  });

  testWidgets('clones an empty repository', (_) async {
    await engine.init(source.path);
    final String target = '${folder.path}/copy';

    await engine.clone(bare(), target);

    expect(Directory('$target/.git').existsSync(), isTrue);
  });

  testWidgets('a symbolic link is checked out as a plain file', (_) async {
    Link('${source.path}/link').createSync('/data/local/tmp/nowhere');
    await commitSource();
    final String target = '${folder.path}/copy';

    await engine.clone(source.path, target);

    expect(
      FileSystemEntity.typeSync('$target/link', followLinks: false),
      FileSystemEntityType.file,
    );
  });

  testWidgets('an existing destination is left alone', (_) async {
    write('a.txt', 'one\n');
    await commitSource();
    File('${folder.path}/copy/mine.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('mine');

    await expectLater(
      engine.clone(source.path, '${folder.path}/copy'),
      throwsA(isA<AlreadyExistsFailure>()),
    );
    expect(File('${folder.path}/copy/mine.txt').readAsStringSync(), 'mine');
  });

  testWidgets('bad sources fail and leave nothing', (_) async {
    final String target = '${folder.path}/copy';

    await expectLater(
      engine.clone('http://example.invalid/a.git', target),
      throwsA(isA<InvalidNameFailure>()),
    );
    await expectLater(
      engine.clone('${folder.path}/missing', target),
      throwsA(isA<RepositoryNotFoundFailure>()),
    );
    await expectLater(
      engine.clone('https://nothing.invalid/a/b.git', target),
      throwsA(isA<NetworkFailure>()),
    );
    expect(leftovers(), isEmpty);
  });

  testWidgets('an interrupted clone is cleaned up', (_) async {
    write('a.txt', 'one\n');
    await commitSource();
    final String origin = bare();
    Directory('$origin/objects').deleteSync(recursive: true);
    Directory('$origin/objects').createSync();
    // What a clone killed by Android would have left.
    File('${folder.path}/.tcode-clone-old/x').createSync(recursive: true);

    await expectLater(
      engine.clone(origin, '${folder.path}/copy'),
      throwsA(isA<AppFailure>()),
    );
    expect(leftovers(), isEmpty);
  });

  testWidgets('cancelling keeps nothing', (_) async {
    for (int i = 0; i < 4000; i++) {
      write('d${i % 40}/f$i.txt', 'file $i\n');
    }
    await commitSource();
    final CancellationToken token = CancellationToken();

    await expectLater(
      engine.clone(
        source.path,
        '${folder.path}/copy',
        cancellation: token,
        onProgress: (_) => token.cancel(),
      ),
      throwsA(isA<CancelledFailure>()),
    );
    expect(leftovers(), isEmpty);
  });
}
