/// Incremental ZIP encoding for the project export.
///
/// One entry is compressed and appended at a time, so memory holds the archive
/// so far plus the single file being added, never the whole project.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Where the project walk sends its entries.
abstract interface class ProjectZipSink {
  /// [path] is relative, without a trailing slash.
  Future<void> addDirectory(String path);

  Future<void> addFile(String path, Uint8List bytes);

  /// Writes the central directory and returns the archive.
  Future<Uint8List> finish();

  /// Releases everything. Safe to call after [finish] or a failure.
  Future<void> close();
}

/// The synchronous encoder both sinks are built on.
class ProjectZipWriter {
  ProjectZipWriter() {
    _encoder.startEncode(_output);
  }

  final ZipEncoder _encoder = ZipEncoder();
  final OutputMemoryStream _output = OutputMemoryStream();

  void addDirectory(String path) =>
      _encoder.add(ArchiveFile.directory('$path/'));

  void addFile(String path, Uint8List bytes) =>
      _encoder.add(ArchiveFile.bytes(path, bytes));

  Uint8List finish() {
    _encoder.endEncode();
    return _output.getBytes();
  }
}
