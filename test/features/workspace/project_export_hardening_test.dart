/// Progress, cancellation, duplicate protection, failures and temporary-file
/// cleanup of the complete-project export.
library;

import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/workspace/application/project_export.dart';
import 'package:pocket_code/features/workspace/application/project_export_root.dart';
import 'package:pocket_code/features/workspace/application/workspace_controller.dart';
import 'package:pocket_code/features/workspace/presentation/project_export_action.dart';
import 'package:pocket_code/services/archive/project_zip.dart';
import 'package:pocket_code/services/archive/zip_service.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/share/share_io.dart';

import '../../support/fake_file_system.dart';
import '../../support/harness.dart';

const MethodChannel _channel = MethodChannel('dev.tcode.mobile/saf');

void _platform(Future<Object?> Function(MethodCall call)? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
}

FakeFileSystemProvider _files([int count = 3]) => FakeFileSystemProvider()
  ..seed(<String, String>{
    for (int i = 0; i < count; i++) '/w/d${i % 20}/f$i.txt': 'line $i',
  });

ProjectZipResult _result({int files = 1}) => ProjectZipResult(
      bytes: Uint8List(0),
      fileCount: files,
      folderCount: 0,
      totalBytes: 0,
      excluded: const <String>[],
      skipped: const <ProjectZipSkip>[],
    );

/// Shows a button that runs the real command action.
Future<void> _pumpButton(WidgetTester tester, List<Override> overrides) async {
  await pumpInApp(
    tester,
    Scaffold(
      body: Consumer(
        builder: (BuildContext context, WidgetRef ref, _) => TextButton(
          onPressed: () => runProjectExport(context, ref),
          child: const Text('go'),
        ),
      ),
    ),
    overrides: <Override>[
      workspaceProvider.overrideWith(
        () => FixedWorkspaceController(
          workspaceFor(
            FakeFileSystemProvider()
              ..seed(<String, String>{'/workspace/a': '1'}),
          ),
        ),
      ),
      ...overrides,
    ],
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('service', () {
    late Directory temp;

    setUp(() => temp = Directory.systemTemp.createTempSync('hardening'));
    tearDown(() {
      _platform(null);
      temp.deleteSync(recursive: true);
    });

    Future<ProjectZipResult> run(
      FakeFileSystemProvider provider, {
      ProgressCallback? onProgress,
      CancellationToken? token,
      int? maxEntries,
    }) =>
        const ZipService().exportProject(
          provider: provider,
          rootId: '/w',
          options: ProjectZipOptions(
            tempDirectory: temp.path,
            maxEntries: maxEntries ?? 100000,
          ),
          onProgress: onProgress,
          token: token,
        );

    test('a large project streams to a file that dispose removes', () async {
      final List<FileOperationProgress> seen = <FileOperationProgress>[];

      final ProjectZipResult result =
          await run(_files(2000), onProgress: seen.add);

      expect(result.archive.filePath, startsWith(temp.path));
      expect(result.archive.length, File(result.archive.filePath!).lengthSync());
      expect(ZipDecoder().decodeBytes(result.bytes).files, hasLength(2020));
      for (int i = 1; i < seen.length; i++) {
        expect(seen[i].completed, greaterThanOrEqualTo(seen[i - 1].completed));
      }
      expect(seen.first.stage, kStageCompressing);
      expect(seen.last.stage, kStageFinishing);
      expect(seen.last.completed, 2020);

      await result.archive.dispose();
      await result.archive.dispose();
      expect(temp.listSync(), isEmpty);
    });

    test('an empty project is a valid, empty archive', () async {
      final ProjectZipResult result =
          await run(FakeFileSystemProvider()..seed(<String, String>{'/w/': ''}));

      expect(ZipDecoder().decodeBytes(result.bytes).files, isEmpty);
      await result.archive.dispose();
      expect(temp.listSync(), isEmpty);
    });

    test('cancelled before starting, nothing is created', () async {
      final CancellationToken token = CancellationToken()..cancel();

      await expectLater(
        run(_files(), token: token),
        throwsA(isA<CancelledFailure>()),
      );
      expect(temp.listSync(), isEmpty);
    });

    for (final String stage in <String>[kStageCompressing, kStageFinishing]) {
      test('cancelled at "$stage", the temporary file is removed', () async {
        final CancellationToken token = CancellationToken();

        await expectLater(
          run(
            _files(),
            token: token,
            onProgress: (FileOperationProgress progress) {
              if (progress.stage == stage) {
                token.cancel();
              }
            },
          ),
          throwsA(isA<CancelledFailure>()),
        );
        expect(temp.listSync(), isEmpty);
      });
    }

    test('a failed export leaves no temporary file', () async {
      await expectLater(
        run(_files(), maxEntries: 2),
        throwsA(isA<UnsupportedOperationFailure>()),
      );
      expect(temp.listSync(), isEmpty);
    });

    group('streaming save', () {
      const IoShareService service = IoShareService(
        isAndroid: true,
        pollInterval: Duration(milliseconds: 5),
      );

      File source() =>
          File('${temp.path}/a.zip')..writeAsBytesSync(List<int>.filled(10, 1));

      test('cancel before the destination write never opens it', () async {
        final List<String> calls = <String>[];
        _platform((MethodCall call) async {
          calls.add(call.method);
          return null;
        });

        await expectLater(
          service.saveDocumentFromFile(
            name: 'a.zip',
            path: source().path,
            token: CancellationToken()..cancel(),
          ),
          throwsA(isA<CancelledFailure>()),
        );
        expect(calls, isEmpty);
      });

      test('reports progress and asks the platform to cancel', () async {
        final CancellationToken token = CancellationToken();
        final Completer<void> cancelled = Completer<void>();
        final List<int> progress = <int>[];
        _platform((MethodCall call) async {
          switch (call.method) {
            case 'saveProgress':
              return 4;
            case 'cancelSave':
              if (!cancelled.isCompleted) {
                cancelled.complete();
              }
              return null;
          }
          await cancelled.future;
          throw PlatformException(code: 'cancelled');
        });

        await expectLater(
          service.saveDocumentFromFile(
            name: 'a.zip',
            path: source().path,
            token: token,
            onProgress: (FileOperationProgress p) {
              progress.add(p.completed);
              token.cancel();
            },
          ),
          throwsA(isA<CancelledFailure>()),
        );
        expect(progress, <int>[4]);
      });

      test('maps a full destination', () async {
        _platform((_) async => throw PlatformException(code: 'storage_full'));

        await expectLater(
          service.saveDocumentFromFile(name: 'a.zip', path: source().path),
          throwsA(isA<StorageFullFailure>()),
        );
      });

      test('a missing temporary file is a typed failure', () async {
        await expectLater(
          service.saveDocumentFromFile(
            name: 'a.zip',
            path: '${temp.path}/gone.zip',
          ),
          throwsA(isA<UnknownFailure>()),
        );
      });
    });
  });

  group('command', () {
    testWidgets('runs one export at a time, then allows the next', (
      WidgetTester tester,
    ) async {
      final Completer<ProjectZipResult> pending = Completer<ProjectZipResult>();
      int exports = 0;
      late WidgetRef captured;
      late BuildContext context;
      await _pumpButton(tester, <Override>[
        projectZipExporterProvider.overrideWithValue(
          (
            ProjectExportRoot root, {
            ProgressCallback? onProgress,
            CancellationToken? token,
          }) {
            exports++;
            return pending.future;
          },
        ),
        projectZipDeliveryProvider.overrideWithValue(
          ({required String name, required Uint8List bytes}) async =>
              const ProjectZipShared(),
        ),
      ]);
      context = tester.element(find.text('go'));
      captured = tester.element(find.byType(Consumer)) as WidgetRef;

      unawaited(runProjectExport(context, captured));
      unawaited(runProjectExport(context, captured));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(exports, 1);
      expect(find.text('An export is already running'), findsOneWidget);

      pending.complete(_result());
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(exports, 2);
      expect(find.byType(AlertDialog), findsNothing);
    });

    for (final AppFailure failure in <AppFailure>[
      const CancelledFailure(),
      const StorageFullFailure(),
    ]) {
      testWidgets('resets after ${failure.runtimeType}', (
        WidgetTester tester,
      ) async {
        int exports = 0;
        await _pumpButton(tester, <Override>[
          projectZipExporterProvider.overrideWithValue(
            (
              ProjectExportRoot root, {
              ProgressCallback? onProgress,
              CancellationToken? token,
            }) async {
              exports++;
              throw failure;
            },
          ),
        ]);

        for (int i = 0; i < 2; i++) {
          await tester.tap(find.text('go'));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
        }

        expect(exports, 2);
      });
    }

    testWidgets('does not deliver a project with nothing in it', (
      WidgetTester tester,
    ) async {
      bool delivered = false;
      await _pumpButton(tester, <Override>[
        projectZipExporterProvider.overrideWithValue(
          (
            ProjectExportRoot root, {
            ProgressCallback? onProgress,
            CancellationToken? token,
          }) async =>
              _result(files: 0),
        ),
        projectZipDeliveryProvider.overrideWithValue(
          ({required String name, required Uint8List bytes}) async {
            delivered = true;
            return const ProjectZipShared();
          },
        ),
      ]);

      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(delivered, isFalse);
      expect(
        find.text('There is nothing to export in this project.'),
        findsOneWidget,
      );
    });
  });
}
