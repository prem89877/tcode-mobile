/// The complete-project export: scope, exclusions, safety and limits.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/data/models/file_node.dart';
import 'package:pocket_code/services/archive/project_zip.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/filesystem/io/io_file_system_provider.dart';

import '../support/fake_file_system.dart';

const ZipService zip = ZipService();

class _FaultyProvider extends FakeFileSystemProvider {
  final Set<String> missing = <String>{};
  final Set<String> denied = <String>{};
  bool duplicate = false;

  @override
  Future<Uint8List> readBytes(String id) {
    if (missing.contains(id)) {
      throw NotFoundFailure(path: id);
    }
    if (denied.contains(id)) {
      throw PermissionDeniedFailure(path: id);
    }
    return super.readBytes(id);
  }

  @override
  Future<List<FileSystemNode>> list(String folderId) async {
    final List<FileSystemNode> nodes = await super.list(folderId);
    return duplicate ? <FileSystemNode>[...nodes, ...nodes] : nodes;
  }
}

Set<String> pathsIn(ProjectZipResult result) => ZipDecoder()
    .decodeBytes(result.bytes)
    .files
    .map((ArchiveFile f) => f.name)
    .toSet();

Future<ProjectZipResult> run(
  FakeFileSystemProvider provider, {
  ProjectZipOptions options = const ProjectZipOptions(),
}) => zip.exportProject(provider: provider, rootId: '/w', options: options);

void main() {
  test('keeps nested paths, dotfiles and empty folders', () async {
    final ProjectZipResult result = await run(
      FakeFileSystemProvider()..seed(<String, String>{
        '/w/a/b/c.txt': 'c',
        '/w/.env': 'K=V',
        '/w/.gitignore': 'x',
        '/w/empty/': '',
      }),
    );

    expect(pathsIn(result), <String>{
      'a/',
      'a/b/',
      'a/b/c.txt',
      '.env',
      '.gitignore',
      'empty/',
    });
    expect(result.fileCount, 3);
    expect(result.folderCount, 3);
    expect(result.isComplete, isTrue);
  });

  test('excludes heavy folders only, not lookalikes or files', () async {
    final ProjectZipResult result = await run(
      FakeFileSystemProvider()..seed(<String, String>{
        '/w/.git/config': 'x',
        '/w/.tcode/repo.json': 'x',
        '/w/web/node_modules/p/i.js': 'x',
        '/w/my_node_modules/i.js': 'x',
        '/w/.github/ci.yml': 'x',
        '/w/build/notes.md': 'x',
        '/w/sub/.git': 'gitdir: elsewhere',
      }),
    );

    expect(
      result.excluded,
      unorderedEquals(<String>['.git', '.tcode', 'web/node_modules']),
    );
    expect(
      pathsIn(result),
      containsAll(<String>[
        'my_node_modules/i.js',
        '.github/ci.yml',
        'build/notes.md',
        'sub/.git',
      ]),
    );
    expect(pathsIn(result), isNot(contains('.git/config')));
    expect(pathsIn(result), isNot(contains('.tcode/repo.json')));
  });

  test('exclusions are configurable', () async {
    final ProjectZipResult result = await run(
      FakeFileSystemProvider()..seed(<String, String>{'/w/.git/config': 'x'}),
      options: const ProjectZipOptions(excludedFolders: <String>{}),
    );

    expect(pathsIn(result), contains('.git/config'));
  });

  test('reports unreadable and vanished files and keeps the rest', () async {
    final _FaultyProvider provider = _FaultyProvider()
      ..seed(<String, String>{'/w/a': '1', '/w/b': '2', '/w/c': '3'})
      ..missing.add('/w/a')
      ..denied.add('/w/b');

    final ProjectZipResult result = await run(provider);

    expect(pathsIn(result), <String>{'c'});
    expect(
      result.skipped.map((ProjectZipSkip s) => s.reason),
      <ProjectZipSkipReason>[
        ProjectZipSkipReason.missing,
        ProjectZipSkipReason.unreadable,
      ],
    );
  });

  test(
    'an unreadable subfolder is reported, an unreadable root throws',
    () async {
      final FakeFileSystemProvider provider = FakeFileSystemProvider()
        ..seed(<String, String>{'/w/locked/a': '1', '/w/b': '2'})
        ..denyList.add('/w/locked');

      final ProjectZipResult result = await run(provider);
      expect(pathsIn(result), <String>{'b'});
      expect(result.skipped.single.path, 'locked');

      provider.denyList.add('/w');
      await expectLater(run(provider), throwsA(isA<PermissionDeniedFailure>()));
    },
  );

  test('a duplicate path is written once and reported', () async {
    final _FaultyProvider provider = _FaultyProvider()
      ..seed(<String, String>{'/w/a': '1'})
      ..duplicate = true;

    final ProjectZipResult result = await run(provider);

    expect(ZipDecoder().decodeBytes(result.bytes).files, hasLength(1));
    expect(result.skipped.single.reason, ProjectZipSkipReason.duplicatePath);
  });

  test('a large tree survives the round trip', () async {
    final FakeFileSystemProvider provider = FakeFileSystemProvider()
      ..seed(<String, String>{
        for (int d = 0; d < 40; d++)
          for (int i = 0; i < 25; i++) '/w/d$d/f$i.txt': '$d:$i',
      });

    final ProjectZipResult result = await run(provider);
    final FakeFileSystemProvider target = FakeFileSystemProvider()
      ..seed(<String, String>{'/out/': ''});
    final int written = await zip.import(
      provider: target,
      folderId: '/out',
      bytes: result.bytes,
    );

    expect(result.fileCount, 1000);
    expect(written, 1000);
    expect(target.fs.file('/out/d39/f24.txt').readAsStringSync(), '39:24');
  });

  test('limits fail the export rather than truncating it', () async {
    final FakeFileSystemProvider provider = FakeFileSystemProvider()
      ..seed(<String, String>{'/w/a': '12345', '/w/b': '12345'});

    await expectLater(
      run(provider, options: const ProjectZipOptions(maxEntries: 1)),
      throwsA(isA<UnsupportedOperationFailure>()),
    );
    await expectLater(
      run(provider, options: const ProjectZipOptions(maxTotalBytes: 9)),
      throwsA(isA<UnsupportedOperationFailure>()),
    );
  });

  test('cancellation stops the export', () async {
    final CancellationToken token = CancellationToken();

    await expectLater(
      zip.exportProject(
        provider: FakeFileSystemProvider()
          ..seed(<String, String>{'/w/a': '1', '/w/b': '2'}),
        rootId: '/w',
        token: token,
        onProgress: (_) => token.cancel(),
      ),
      throwsA(isA<CancelledFailure>()),
    );
  });

  test('never follows a symbolic link out of the project', () async {
    final Directory temp = Directory.systemTemp.createTempSync('project_zip');
    addTearDown(() => temp.deleteSync(recursive: true));
    File('${temp.path}/outside/secret.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('secret');
    File('${temp.path}/project/main.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('main');
    Link('${temp.path}/project/dir').createSync('${temp.path}/outside');
    Link('${temp.path}/project/file')
        .createSync('${temp.path}/outside/secret.txt');

    final ProjectZipResult result = await zip.exportProject(
      provider: const IoFileSystemProvider(),
      rootId: '${temp.path}/project',
    );

    expect(pathsIn(result), <String>{'main.dart'});
    expect(
      result.skipped.map((ProjectZipSkip s) => s.reason),
      everyElement(ProjectZipSkipReason.link),
    );
    expect(result.skipped, hasLength(2));
  });
}
