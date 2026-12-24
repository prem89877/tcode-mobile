/// Native: compression on a background isolate.
///
/// The files are still read on the calling isolate, because a SAF provider
/// works through a platform channel. Each entry is acknowledged before the next
/// is read, so unread work never queues up in memory. Killing the isolate
/// discards the partial archive, which only ever lives in memory.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:pocket_code/core/errors/failures.dart';
import 'package:pocket_code/services/archive/project_zip_writer.dart';

/// A null [bytes] with a [path] is a folder; a null [path] means finish.
typedef _Command = ({String? path, TransferableTypedData? bytes});

Future<ProjectZipSink> createProjectZipSink() => _IsolateZipSink.spawn();

class _IsolateZipSink implements ProjectZipSink {
  _IsolateZipSink._(this._isolate, this._port, this._replies, this._commands);

  static Future<_IsolateZipSink> spawn() async {
    final ReceivePort port = ReceivePort();
    final StreamIterator<Object?> replies = StreamIterator<Object?>(port);
    final Isolate isolate = await Isolate.spawn(
      _run,
      port.sendPort,
      onExit: port.sendPort,
      onError: port.sendPort,
    );
    if (await replies.moveNext() && replies.current is SendPort) {
      return _IsolateZipSink._(
        isolate,
        port,
        replies,
        replies.current! as SendPort,
      );
    }
    isolate.kill();
    port.close();
    throw const UnknownFailure(detail: 'The ZIP worker could not start.');
  }

  final Isolate _isolate;
  final ReceivePort _port;
  final StreamIterator<Object?> _replies;
  final SendPort _commands;

  Future<Object?> _send(String? path, Uint8List? bytes) async {
    _commands.send((
      path: path,
      bytes: bytes == null
          ? null
          : TransferableTypedData.fromList(<TypedData>[bytes]),
    ));
    final bool alive = await _replies.moveNext();
    final Object? reply = alive ? _replies.current : null;
    // `true` acknowledges an entry and typed data is the archive. Anything else
    // is the isolate exiting or reporting an error.
    if (reply == true || reply is TransferableTypedData) {
      return reply;
    }
    throw UnknownFailure(detail: 'The ZIP could not be written.', cause: reply);
  }

  @override
  Future<void> addDirectory(String path) => _send(path, null);

  @override
  Future<void> addFile(String path, Uint8List bytes) => _send(path, bytes);

  @override
  Future<Uint8List> finish() async {
    final Object? reply = await _send(null, null);
    return (reply! as TransferableTypedData).materialize().asUint8List();
  }

  @override
  Future<void> close() async {
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
  }

  static Future<void> _run(SendPort replyTo) async {
    final ReceivePort commands = ReceivePort();
    replyTo.send(commands.sendPort);
    final ProjectZipWriter writer = ProjectZipWriter();
    await for (final Object? message in commands) {
      final _Command command = message! as _Command;
      final String? path = command.path;
      final TransferableTypedData? bytes = command.bytes;
      if (path == null) {
        replyTo.send(
          TransferableTypedData.fromList(<TypedData>[writer.finish()]),
        );
        commands.close();
        return;
      }
      if (bytes == null) {
        writer.addDirectory(path);
      } else {
        writer.addFile(path, bytes.materialize().asUint8List());
      }
      replyTo.send(true);
    }
  }
}
