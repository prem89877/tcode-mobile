/// Incremental ZIP encoding for the project export.
///
/// One entry is compressed and appended at a time. Natively the output is a
/// temporary file, so memory holds only the single file being added; in the
/// browser it is a buffer.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';

/// A finished archive. Whoever receives it must call [dispose].
abstract interface class ProjectZipArchive {
  /// The temporary file holding the archive, or null when it is in memory.
  String? get filePath;

  /// Size of the archive in bytes.
  int get length;

  /// Loads the whole archive. Avoid where [filePath] can be used instead.
  Uint8List readBytesSync();

  /// Deletes the temporary file. Safe to call more than once.
  Future<void> dispose();
}

/// An archive held in memory.
class ProjectZipBytes implements ProjectZipArchive {
  const ProjectZipBytes(this._bytes);

  final Uint8List _bytes;

  @override
  String? get filePath => null;

  @override
  int get length => _bytes.length;

  @override
  Uint8List readBytesSync() => _bytes;

  @override
  Future<void> dispose() async {}
}

/// Where the project walk sends its entries.
abstract interface class ProjectZipSink {
  /// [path] is relative, without a trailing slash.
  Future<void> addDirectory(String path);

  Future<void> addFile(String path, Uint8List bytes);

  /// Writes the central directory and hands over the archive.
  Future<ProjectZipArchive> finish();

  /// Releases everything not handed over by [finish]. Safe after a failure.
  Future<void> close();
}

/// The synchronous encoder both sinks are built on.
class ProjectZipWriter {
  ProjectZipWriter(this._output) {
    _encoder.startEncode(_output);
  }

  final ZipEncoder _encoder = ZipEncoder();
  final OutputStream _output;

  void addDirectory(String path) =>
      _encoder.add(ArchiveFile.directory('$path/'));

  void addFile(String path, Uint8List bytes) =>
      _encoder.add(ArchiveFile.bytes(path, bytes));

  void end() => _encoder.endEncode();
}
