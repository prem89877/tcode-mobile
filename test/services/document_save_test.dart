/// "Save as" for the project ZIP: the share seam over a fake platform channel,
/// where the archive is delivered, and SAF writes to encoded document ids.
library;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/features/workspace/application/project_export.dart';
import 'package:pocket_code/services/filesystem/io/saf_file_system_provider.dart';
import 'package:pocket_code/services/share/share_io.dart';
import 'package:pocket_code/services/share/share_service.dart';

const MethodChannel _channel = MethodChannel('dev.tcode.mobile/saf');

/// An id with encoded separators, which must come back byte for byte.
const String _uri = 'content://com.android.externalstorage.documents/document/'
    'primary%3ADownload%2FMy%20Project.zip';

final Uint8List _bytes = Uint8List.fromList(<int>[80, 75, 3, 4]);

void _platform(Future<Object?> Function(MethodCall call)? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
}

class _FakeShare implements ShareService {
  _FakeShare({required this.canSaveDocument, this.saved});

  @override
  final bool canSaveDocument;

  final SavedDocument? saved;
  final List<String> calls = <String>[];

  @override
  Future<SavedDocument?> saveDocument({
    required String name,
    required Uint8List bytes,
  }) async {
    calls.add('save $name');
    return saved;
  }

  @override
  Future<void> shareFile({
    required String name,
    required Uint8List bytes,
  }) async {
    calls.add('share $name');
  }

  @override
  Future<void> shareText(String text, {String? subject}) async {}

  @override
  Future<bool> openWith({
    required String name,
    required Uint8List bytes,
  }) async =>
      false;

  @override
  bool get canOpenWith => false;
}

Future<ProjectZipOutcome> _deliver(_FakeShare share) {
  final ProviderContainer container = ProviderContainer(
    overrides: [projectZipShareServiceProvider.overrideWithValue(share)],
  );
  addTearDown(container.dispose);
  return container.read(projectZipDeliveryProvider)(
    name: 'demo.zip',
    bytes: _bytes,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => _platform(null));

  group('saveDocument', () {
    const IoShareService service = IoShareService(isAndroid: true);

    Future<SavedDocument?> save() =>
        service.saveDocument(name: 'My Project.zip', bytes: _bytes);

    test('sends the bytes and keeps the returned URI untouched', () async {
      final List<MethodCall> calls = <MethodCall>[];
      _platform((MethodCall call) async {
        calls.add(call);
        return <String, Object?>{'uri': _uri, 'name': 'My Project (1).zip'};
      });

      final SavedDocument? saved = await save();

      expect(saved!.uri, _uri);
      expect(saved.name, 'My Project (1).zip');
      expect(calls.single.method, 'saveDocument');
      final Map<Object?, Object?> args =
          calls.single.arguments as Map<Object?, Object?>;
      expect(args['name'], 'My Project.zip');
      expect(args['mime'], 'application/zip');
      expect(args['bytes'], _bytes);
    });

    test('keeps the suggested name when the provider reports none', () async {
      _platform((_) async => <String, Object?>{'uri': _uri, 'name': null});

      expect((await save())!.name, 'My Project.zip');
    });

    test('returns null when the picker is dismissed', () async {
      _platform((_) async => null);

      expect(await save(), isNull);
    });

    final Map<String, Matcher> errors = <String, Matcher>{
      'permission': isA<PermissionDeniedFailure>(),
      'storage_full': isA<StorageFullFailure>(),
      'busy': isA<UnsupportedOperationFailure>(),
      'unsupported': isA<UnsupportedOperationFailure>(),
      'not_found': isA<UnknownFailure>(),
      'io': isA<UnknownFailure>(),
    };
    for (final MapEntry<String, Matcher> entry in errors.entries) {
      test('turns a ${entry.key} error into a typed failure', () async {
        _platform((_) async => throw PlatformException(code: entry.key));

        await expectLater(save(), throwsA(entry.value));
      });
    }

    test('is refused off Android without touching the channel', () async {
      bool called = false;
      _platform((_) async {
        called = true;
        return null;
      });

      await expectLater(
        const IoShareService(isAndroid: false)
            .saveDocument(name: 'a.zip', bytes: _bytes),
        throwsA(isA<UnsupportedOperationFailure>()),
      );
      expect(called, isFalse);
    });
  });

  group('project ZIP destination', () {
    test('saves where the platform has a picker', () async {
      final _FakeShare share = _FakeShare(
        canSaveDocument: true,
        saved: const SavedDocument(uri: _uri, name: 'demo (1).zip'),
      );

      final ProjectZipOutcome outcome = await _deliver(share);

      expect((outcome as ProjectZipSaved).name, 'demo (1).zip');
      expect(share.calls, <String>['save demo.zip']);
    });

    test('reports a dismissed picker and does not share instead', () async {
      final _FakeShare share = _FakeShare(canSaveDocument: true);

      expect(await _deliver(share), isA<ProjectZipSaveCancelled>());
      expect(share.calls, <String>['save demo.zip']);
    });

    test('still shares where there is no picker', () async {
      final _FakeShare share = _FakeShare(canSaveDocument: false);

      expect(await _deliver(share), isA<ProjectZipShared>());
      expect(share.calls, <String>['share demo.zip']);
    });
  });

  group('SAF writes', () {
    const SafFileSystemProvider provider = SafFileSystemProvider();
    const String id = 'content://com.android.externalstorage.documents/tree/'
        'primary%3ACode/document/primary%3ACode%2Fdemo.zip';

    test('pass an encoded document id through unchanged', () async {
      Object? sent;
      _platform((MethodCall call) async {
        sent = (call.arguments as Map<Object?, Object?>)['uri'];
        return null;
      });

      await provider.writeBytes(id, _bytes);

      expect(sent, id);
    });

    test('surface a write failure as a typed failure', () async {
      _platform((_) async => throw PlatformException(code: 'permission'));

      await expectLater(
        provider.writeBytes(id, _bytes),
        throwsA(isA<PermissionDeniedFailure>()),
      );
    });
  });
}
