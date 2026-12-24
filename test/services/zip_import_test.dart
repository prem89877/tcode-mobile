/// Import ZIP: structure, conflicts, safety and rollback.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/archive/zip_import.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';

import '../support/fake_file_system.dart';

const ZipImporter importer = ZipImporter();

Uint8List zipOf(Map<String, String> files) {
  final Archive archive = Archive();
  files.forEach((String path, String content) {
    archive.addFile(
      ArchiveFile.bytes(path, Uint8List.fromList(content.codeUnits)),
    );
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

FakeFileSystemProvider project([Map<String, String>? files]) =>
    FakeFileSystemProvider()
      ..seed(<String, String>{'/w/src/etc/': '', ...?files});

String text(FakeFileSystemProvider p, String path) =>
    p.fs.file(path).readAsStringSync();

Future<ZipImportReport> run(
  FakeFileSystemProvider provider,
  Map<String, String> files, {
  ZipConflictChoice? onConflict,
  CancellationToken? token,
  void Function()? onFirstProgress,
}) async {
  final ZipImportPlan plan = await importer.plan(
    provider: provider,
    folderId: '/w',
    contents: await importer.read(zipOf(files)),
  );
  return importer.execute(
    provider: provider,
    folderId: '/w',
    plan: plan,
    choices: <String, ZipConflictChoice>{
      if (onConflict != null)
        for (final String path in plan.conflicts) path: onConflict,
    },
    token: token,
    onProgress: (_) => onFirstProgress?.call(),
  );
}

/// Runs out of space when asked to write [failOn].
class FullDisk extends FakeFileSystemProvider {
  FullDisk(this.failOn);

  final String failOn;
  bool failed = false;

  @override
  Future<void> writeBytes(String id, Uint8List bytes) async {
    if (id == failOn && !failed) {
      failed = true;
      throw StorageFullFailure(path: id);
    }
    await super.writeBytes(id, bytes);
  }
}

void main() {
  test('creates missing folders and reuses existing ones', () async {
    final FakeFileSystemProvider p = project();

    final ZipImportReport report = await run(p, <String, String>{
      'src/etc/bling/newfile.js': 'a',
      'src/etc/bling/components/deep.js': 'b',
      'src/top.js': 'c',
      'root.md': 'd',
    });

    expect(report.imported, 4);
    expect(report.foldersCreated, 2);
    expect(text(p, '/w/src/etc/bling/newfile.js'), 'a');
    expect(text(p, '/w/src/etc/bling/components/deep.js'), 'b');
    expect(text(p, '/w/src/top.js'), 'c');
    expect(text(p, '/w/root.md'), 'd');
  });

  test('skip and unanswered conflicts leave the file alone', () async {
    for (final ZipConflictChoice? choice in <ZipConflictChoice?>[
      ZipConflictChoice.skip,
      null,
    ]) {
      final FakeFileSystemProvider p =
          project(<String, String>{'/w/a.txt': 'old'});

      final ZipImportReport report = await run(
        p,
        <String, String>{'a.txt': 'new', 'b.txt': 'b'},
        onConflict: choice,
      );

      expect(report.skipped, 1);
      expect(report.imported, 1);
      expect(text(p, '/w/a.txt'), 'old');
    }
  });

  test('replace overwrites', () async {
    final FakeFileSystemProvider p =
        project(<String, String>{'/w/a.txt': 'old'});

    final ZipImportReport report = await run(
      p,
      <String, String>{'a.txt': 'new'},
      onConflict: ZipConflictChoice.replace,
    );

    expect(report.replaced, 1);
    expect(text(p, '/w/a.txt'), 'new');
  });

  test('keep both adds a second file', () async {
    final FakeFileSystemProvider p =
        project(<String, String>{'/w/a.txt': 'old'});

    await run(
      p,
      <String, String>{'a.txt': 'new'},
      onConflict: ZipConflictChoice.keepBoth,
    );

    expect(text(p, '/w/a.txt'), 'old');
    expect(p.fs.directory('/w').listSync().length, 3);
  });

  test('rejects traversal paths and writes the safe ones', () async {
    final FakeFileSystemProvider p = project();

    final ZipImportReport report = await run(p, <String, String>{
      '../escape.sh': 'x',
      'src/../../escape2.sh': 'x',
      '/etc/passwd': 'x',
      'ok.txt': 'ok',
    });

    expect(report.unsafe, hasLength(3));
    expect(report.imported, 1);
    expect(p.fs.file('/escape.sh').existsSync(), isFalse);
    expect(p.fs.file('/escape2.sh').existsSync(), isFalse);
  });

  test('refuses invalid, truncated and damaged archives', () async {
    final Uint8List good = zipOf(<String, String>{'a.txt': 'hello' * 50});
    final Uint8List damaged = Uint8List.fromList(good)..[40] ^= 0xff;
    for (final Uint8List bytes in <Uint8List>[
      Uint8List.fromList(<int>[1, 2, 3, 4]),
      Uint8List.sublistView(good, 0, 20),
      damaged,
    ]) {
      await expectLater(importer.read(bytes), throwsA(isA<UnknownFailure>()));
    }
  });

  test('a file where a folder is needed is reported, not destroyed', () async {
    final FakeFileSystemProvider p =
        project(<String, String>{'/w/lib': 'a file'});

    final ZipImportReport report =
        await run(p, <String, String>{'lib/x.dart': 'x', 'ok.txt': 'ok'});

    expect(report.blocked, <String>['lib/x.dart']);
    expect(report.imported, 1);
    expect(text(p, '/w/lib'), 'a file');
  });

  test('a full disk rolls everything back', () async {
    final FullDisk p = FullDisk('/w/new/two.txt')
      ..seed(<String, String>{'/w/a.txt': 'old'});

    final ZipImportReport report = await run(
      p,
      <String, String>{'a.txt': 'new', 'new/one.txt': '1', 'new/two.txt': '2'},
      onConflict: ZipConflictChoice.replace,
    );

    expect(report.failure, isA<StorageFullFailure>());
    expect(report.unrestored, isEmpty);
    expect(report.imported, 0);
    expect(text(p, '/w/a.txt'), 'old');
    expect(p.fs.directory('/w/new').existsSync(), isFalse);
  });

  test('cancel part way rolls back', () async {
    final FakeFileSystemProvider p = project();
    final CancellationToken token = CancellationToken();

    final ZipImportReport report = await run(
      p,
      <String, String>{'x/1.txt': '1', 'x/2.txt': '2'},
      token: token,
      onFirstProgress: token.cancel,
    );

    expect(report.cancelled, isTrue);
    expect(p.fs.directory('/w/x').existsSync(), isFalse);
  });

  group('wrapper folder', () {
    Future<ZipWrapperAdvice> advise(
      Map<String, String> files, {
      FakeFileSystemProvider? provider,
    }) async =>
        adviseZipWrapper(
          provider: provider ?? project(),
          folderId: '/w',
          folderName: 'MyProject',
          contents: await importer.read(zipOf(files)),
        );

    test('real structure is kept', () async {
      expect(
        await advise(<String, String>{'src/etc/a.js': ''}),
        ZipWrapperAdvice.keep,
      );
      expect(
        await advise(<String, String>{'bling/a.js': ''}),
        ZipWrapperAdvice.keep,
      );
    });

    test('the project name is stripped', () async {
      expect(
        await advise(<String, String>{'MyProject/src/a.js': ''}),
        ZipWrapperAdvice.strip,
      );
    });

    test('a likely wrapper is asked about', () async {
      expect(
        await advise(<String, String>{'MyProject-main/a.js': ''}),
        ZipWrapperAdvice.ask,
      );
      expect(
        await advise(<String, String>{'update/src/a.js': ''}),
        ZipWrapperAdvice.ask,
      );
    });

    test('stripping removes exactly one level', () async {
      final ZipImportPlan plan = await importer.plan(
        provider: project(),
        folderId: '/w',
        contents: await importer.read(
          zipOf(<String, String>{'MyProject/src/a.js': ''}),
        ),
        stripPrefix: 'MyProject',
      );
      expect(plan.entries.single.path, 'src/a.js');
    });
  });
}
