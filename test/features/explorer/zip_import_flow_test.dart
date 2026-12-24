/// The Import ZIP dialogs, driven end to end against the fake file system.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/features/explorer/presentation/zip_import_flow.dart';

import '../../support/fake_file_system.dart';

Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<FakeFileSystemProvider> start(WidgetTester tester) async {
  final FakeFileSystemProvider provider = FakeFileSystemProvider()
    ..seed(<String, String>{'/w/a.txt': 'old', '/w/b.txt': 'old'});
  final Archive archive = Archive();
  for (final String name in <String>['a.txt', 'b.txt', 'n/c.txt']) {
    archive.addFile(
      ArchiveFile.bytes(name, Uint8List.fromList('new'.codeUnits)),
    );
  }
  final Uint8List bytes = Uint8List.fromList(ZipEncoder().encode(archive));

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => runZipImport(
            context,
            provider: provider,
            folderId: '/w',
            folderName: 'w',
            bytes: bytes,
          ),
          child: const Text('go'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  await settle(tester);
  return provider;
}

String text(FakeFileSystemProvider p, String path) =>
    p.fs.file(path).readAsStringSync();

void main() {
  testWidgets('Cancel import changes nothing', (WidgetTester tester) async {
    final FakeFileSystemProvider p = await start(tester);

    await tester.tap(find.text('Cancel import'));
    await settle(tester);

    expect(text(p, '/w/a.txt'), 'old');
    expect(p.fs.directory('/w/n').existsSync(), isFalse);
  });

  testWidgets('Apply to all replaces every conflict and summarises', (
    WidgetTester tester,
  ) async {
    final FakeFileSystemProvider p = await start(tester);

    await tester.tap(find.text('Apply to all 2 conflicts'));
    await tester.pump();
    await tester.tap(find.text('Replace'));
    await settle(tester);

    expect(text(p, '/w/a.txt'), 'new');
    expect(text(p, '/w/b.txt'), 'new');
    expect(text(p, '/w/n/c.txt'), 'new');
    expect(find.text('Import complete'), findsOneWidget);
    expect(find.textContaining('Imported 3 of 3 files'), findsOneWidget);
  });
}
