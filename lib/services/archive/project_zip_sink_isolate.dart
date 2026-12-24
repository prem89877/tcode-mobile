/// Native: compression and archive writing on a background isolate.
///
/// The files are still read on the calling isolate, because a SAF provider
/// works through a platform channel. Each entry is acknowledged before the next
/// is read, so unread work never queues up in memory. The archive is written to
/// a temporary file, which is deleted unless [finish] hands it over.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/archive/project_zip_writer.dart';

const String kProjectZipTempPrefix = 'tcode_export_';

/// POSIX `ENOSPC`.
const int _noSpace = 28;

/// A null [bytes] with a [path] is a folder; a null [path] means finish, or
/// give up when [abort] is set.
typedef _Command = ({String? path, TransferableTypedData? bytes, bool abort});

Future<ProjectZipSink> createProjectZipSink({String? tempDirectory}) =>
    _IsolateZipSink.spawn(
      tempDirectory == null ? Directory.systemTemp : Directory(tempDirectory),
    );

/// A finished archive in its own temporary folder.
class ProjectZipFile implements ProjectZipArchive {
  const ProjectZipFile(this.filePath, this.length);

  @override
  final String filePath;

  @override
  final int length;

  @override
  Uint8List readBytesSync() => File(filePath).readAsBytesSync();

  @override
  Future<void> dispose() => _delete(File(filePath).parent);
}

/// Maps a failed write of the temporary archive to what the user is told.
@visibleForTesting
AppFailure projectZipWriteFailure(int? osCode, [Object? cause]) =>
    osCode == _noSpace
        ? StorageFullFailure(cause: cause)
        : UnknownFailure(
            detail:
                'The ZIP could not be written. Check free space and try again.',
            cause: cause,
          );

Future<void> _delete(Directory dir) async {
  try {
    await dir.delete(recursive: true);
  } on FileSystemException {
    // Already gone. A leftover is swept by a later export.
  }
}

/// Removes folders left behind when the app was killed mid-export.
Future<void> _sweep(Directory base) async {
  final DateTime cutoff = DateTime.now().subtract(const Duration(days: 1));
  try {
    await for (final FileSystemEntity entry in base.list(followLinks: false)) {
      final String name = entry.path.split(Platform.pathSeparator).last;
      if (entry is Directory &&
          name.startsWith(kProjectZipTempPrefix) &&
          (await entry.stat()).modified.isBefore(cutoff)) {
        await _delete(entry);
      }
    }
  } on FileSystemException {
    // Best effort.
  }
}

class _IsolateZipSink implements ProjectZipSink {
  _IsolateZipSink._(
    this._dir,
    this._isolate,
    this._port,
    this._replies,
    this._commands,
  );

  static Future<_IsolateZipSink> spawn(Directory base) async {
    await _sweep(base);
    final Directory dir;
    try {
      dir = await base.createTemp(kProjectZipTempPrefix);
    } on FileSystemException catch (error) {
      throw projectZipWriteFailure(error.osError?.errorCode, error);
    }
    final ReceivePort port = ReceivePort();
    final StreamIterator<Object?> replies = StreamIterator<Object?>(port);
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        _run,
        (port.sendPort, '${dir.path}/project.zip'),
        onExit: port.sendPort,
        onError: port.sendPort,
      );
      if (await replies.moveNext() && replies.current is SendPort) {
        return _IsolateZipSink._(
          dir,
          isolate,
          port,
          replies,
          replies.current! as SendPort,
        );
      }
    } on Object {
      // Reported below, after cleaning up.
    }
    isolate?.kill();
    port.close();
    await _delete(dir);
    throw const UnknownFailure(detail: 'The ZIP worker could not start.');
  }

  final Directory _dir;
  final Isolate _isolate;
  final ReceivePort _port;
  final StreamIterator<Object?> _replies;
  final SendPort _commands;

  int _entries = 0;
  bool _handedOver = false;
  bool _stopped = false;

  String get _path => '${_dir.path}/project.zip';

  Future<void> _send(String? path, Uint8List? bytes) async {
    _commands.send((
      path: path,
      bytes: bytes == null
          ? null
          : TransferableTypedData.fromList(<TypedData>[bytes]),
      abort: false,
    ));
    final bool alive = await _replies.moveNext();
    final Object? reply = alive ? _replies.current : null;
    if (reply == true) {
      return;
    }
    _stopped = true;
    // A list is the worker's own report; anything else is it dying.
    final Object? code =
        reply is List<Object?> && reply.first == 'fs' ? reply[1] : null;
    throw projectZipWriteFailure(code as int?);
  }

  @override
  Future<void> addDirectory(String path) async {
    await _send(path, null);
    _entries++;
  }

  @override
  Future<void> addFile(String path, Uint8List bytes) async {
    await _send(path, bytes);
    _entries++;
  }

  @override
  Future<ProjectZipArchive> finish() async {
    await _send(null, null);
    _stopped = true;
    final int length = await _validate();
    _handedOver = true;
    return ProjectZipFile(_path, length);
  }

  /// Checks the signatures and the entry count of what reached the disk.
  Future<int> _validate() async {
    const UnknownFailure invalid = UnknownFailure(
      detail: 'The ZIP that was produced is not valid. Export again.',
    );
    try {
      final RandomAccessFile file = await File(_path).open();
      try {
        final int length = await file.length();
        if (length < 22) {
          throw invalid;
        }
        final Uint8List head = await file.read(2);
        await file.setPosition(length - 22);
        final Uint8List end = await file.read(22);
        final int count = end[10] | (end[11] << 8);
        if (head[0] != 0x50 ||
            head[1] != 0x4b ||
            end[0] != 0x50 ||
            end[1] != 0x4b ||
            end[2] != 0x05 ||
            end[3] != 0x06 ||
            (count != 0xffff && count != _entries)) {
          throw invalid;
        }
        return length;
      } finally {
        await file.close();
      }
    } on FileSystemException catch (error) {
      throw projectZipWriteFailure(error.osError?.errorCode, error);
    }
  }

  @override
  Future<void> close() async {
    if (!_stopped) {
      _stopped = true;
      // Lets the worker close its file before it goes.
      _commands.send((path: null, bytes: null, abort: true));
      await _replies.moveNext();
    }
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
    if (!_handedOver) {
      await _delete(_dir);
    }
  }

  static Future<void> _run((SendPort, String) start) async {
    final (SendPort replyTo, String target) = start;
    final ReceivePort commands = ReceivePort();
    replyTo.send(commands.sendPort);
    OutputFileStream? output;
    try {
      output = OutputFileStream(target, bufferSize: 64 * 1024);
      final ProjectZipWriter writer = ProjectZipWriter(output);
      await for (final Object? message in commands) {
        final _Command command = message! as _Command;
        final String? path = command.path;
        final TransferableTypedData? bytes = command.bytes;
        if (command.abort) {
          break;
        }
        if (path == null) {
          writer.end();
          await output.close();
          replyTo.send(true);
          break;
        }
        if (bytes == null) {
          writer.addDirectory(path);
        } else {
          writer.addFile(path, bytes.materialize().asUint8List());
        }
        replyTo.send(true);
      }
    } on FileSystemException catch (error) {
      replyTo.send(<Object?>['fs', error.osError?.errorCode]);
    } on Object {
      replyTo.send(<Object?>['other', null]);
    } finally {
      try {
        output?.closeSync();
      } on Object {
        // The failure that matters has already been reported.
      }
      commands.close();
    }
  }
}
