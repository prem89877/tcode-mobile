/// Native implementation of [ShareService].
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/filesystem/cancellation.dart';
import 'package:pocket_code/services/share/share_service.dart';
import 'package:share_plus/share_plus.dart';

/// The cache subdirectory the Android FileProvider is allowed to serve.
///
/// Must stay in step with `android/app/src/main/res/xml/file_paths.xml`; that
/// file exposes this folder and nothing else.
const String kShareFolder = 'shared';

const UnsupportedOperationFailure _saveUnavailable =
    UnsupportedOperationFailure(
  what: 'Choosing where to save is only available on Android.',
);

ShareService createShareService() => const IoShareService();

class IoShareService implements FileShareService {
  const IoShareService({
    MethodChannel? channel,
    this.isAndroid,
    this.pollInterval = const Duration(milliseconds: 200),
  }) : _channel = channel ?? const MethodChannel('dev.tcode.mobile/saf');

  final MethodChannel _channel;

  /// Set by tests, which do not run on Android.
  final bool? isAndroid;

  /// How often a streaming save is asked how far it has got.
  final Duration pollInterval;

  @override
  bool get canOpenWith => Platform.isAndroid;

  @override
  bool get canSaveDocument => isAndroid ?? Platform.isAndroid;

  @override
  Future<void> shareText(String text, {String? subject}) async {
    if (text.isEmpty) {
      throw const UnsupportedOperationFailure(what: 'There is nothing to share.');
    }
    await SharePlus.instance.share(ShareParams(text: text, subject: subject));
  }

  @override
  Future<void> shareFile({
    required String name,
    required Uint8List bytes,
  }) async {
    final File file = await _stage(name, (File file) => file.writeAsBytes(bytes));
    await _share(file, name);
  }

  @override
  Future<void> shareLocalFile({
    required String name,
    required String path,
  }) async {
    final File file;
    try {
      file = await _stage(name, (File file) => File(path).copy(file.path));
    } on FileSystemException catch (e) {
      throw e.osError?.errorCode == 28
          ? StorageFullFailure(cause: e)
          : UnknownFailure(
              detail: 'The ZIP could not be prepared for sharing.',
              cause: e,
            );
    }
    await _share(file, name);
  }

  Future<void> _share(File file, String name) async {
    await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[
          XFile(file.path, name: name, mimeType: mimeTypeFor(name)),
        ],
        subject: name,
      ),
    );
  }

  @override
  Future<bool> openWith({
    required String name,
    required Uint8List bytes,
  }) async {
    if (!canOpenWith) {
      throw const UnsupportedOperationFailure(
        what: '"Open with" is only available on Android.',
      );
    }
    final File file = await _stage(name, (File file) => file.writeAsBytes(bytes));
    try {
      return await _channel.invokeMethod<bool>('openWith', <String, Object?>{
            'path': file.path,
            'mime': mimeTypeFor(name),
          }) ??
          false;
    } on PlatformException catch (e) {
      throw UnknownFailure(
        detail: e.message ?? 'No app could open this file.',
        path: name,
        cause: e,
      );
    } on MissingPluginException {
      throw const UnsupportedOperationFailure(
        what: '"Open with" is only available on Android.',
      );
    }
  }

  @override
  Future<SavedDocument?> saveDocument({
    required String name,
    required Uint8List bytes,
  }) async {
    if (!canSaveDocument) {
      throw _saveUnavailable;
    }
    return _save(name, 'saveDocument', <String, Object?>{'bytes': bytes});
  }

  @override
  Future<SavedDocument?> saveDocumentFromFile({
    required String name,
    required String path,
    ProgressCallback? onProgress,
    CancellationToken? token,
  }) async {
    if (!canSaveDocument) {
      throw _saveUnavailable;
    }
    token?.throwIfCancelled();
    final int total;
    try {
      total = await File(path).length();
    } on FileSystemException catch (e) {
      throw UnknownFailure(
        detail: 'The temporary ZIP is no longer there. Export again.',
        cause: e,
      );
    }

    int written = 0;
    bool polling = false;
    bool finished = false;
    Future<void> poll() async {
      if (polling || finished) {
        return;
      }
      polling = true;
      try {
        if (token?.isCancelled ?? false) {
          await _channel.invokeMethod<void>('cancelSave');
        } else if (onProgress != null) {
          final int now =
              await _channel.invokeMethod<int>('saveProgress') ?? written;
          if (!finished && now > written) {
            written = now;
            onProgress(
              FileOperationProgress(
                completed: written,
                total: total,
                currentPath: name,
                stage: 'Saving the ZIP',
                detail: '${(written / 1048576).toStringAsFixed(1)} of '
                    '${(total / 1048576).toStringAsFixed(1)} MB',
              ),
            );
          }
        }
      } on PlatformException {
        // Progress is a courtesy; the save call itself reports failures.
      } on MissingPluginException {
        // Likewise.
      } finally {
        polling = false;
      }
    }

    final Timer timer = Timer.periodic(pollInterval, (_) => poll());
    try {
      return await _save(
        name,
        'saveDocumentFromFile',
        <String, Object?>{'path': path},
      );
    } finally {
      finished = true;
      timer.cancel();
    }
  }

  Future<SavedDocument?> _save(
    String name,
    String method,
    Map<String, Object?> content,
  ) async {
    try {
      final Map<Object?, Object?>? saved = await _channel
          .invokeMapMethod<Object?, Object?>(method, <String, Object?>{
        'name': name,
        'mime': mimeTypeFor(name),
        ...content,
      });
      if (saved == null) {
        return null;
      }
      return SavedDocument(
        uri: saved['uri']! as String,
        name: saved['name'] as String? ?? name,
      );
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'cancelled' => CancelledFailure(path: name),
        'permission' => PermissionDeniedFailure(path: name, cause: e),
        'storage_full' => StorageFullFailure(path: name, cause: e),
        'busy' => const UnsupportedOperationFailure(
            what: 'A save dialog is already open.',
          ),
        'unsupported' => const UnsupportedOperationFailure(
            what: 'This device has no system file picker to save with.',
          ),
        'not_found' => UnknownFailure(
            detail: 'That destination is not available. Export again and '
                'choose another folder.',
            path: name,
            cause: e,
          ),
        _ => UnknownFailure(
            detail: 'The file could not be written. Export again and choose '
                'another folder.',
            path: name,
            cause: e,
          ),
      };
    } on MissingPluginException {
      throw _saveUnavailable;
    }
  }

  /// Fills a file in the share cache using [write] and returns it.
  ///
  /// The folder is wiped each time, so yesterday's shared copy is not left in
  /// cache where another app could still hold a URI for it. It is also the only
  /// path the FileProvider exposes, so another app never receives a handle on
  /// the user's working file — only on this copy.
  Future<File> _stage(
    String name,
    Future<Object?> Function(File file) write,
  ) async {
    final Directory cache = await getTemporaryDirectory();
    final Directory dir = Directory(p.join(cache.path, kShareFolder));
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);
    final File file = File(p.join(dir.path, name));
    await write(file);
    return file;
  }
}
