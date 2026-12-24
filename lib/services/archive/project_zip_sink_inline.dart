/// Web: compression on the only thread there is, into memory.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pocket_code/services/archive/project_zip_writer.dart';

/// [tempDirectory] is unused: the browser has no temporary files.
Future<ProjectZipSink> createProjectZipSink({String? tempDirectory}) async =>
    _InlineZipSink();

class _InlineZipSink implements ProjectZipSink {
  _InlineZipSink() {
    _writer = ProjectZipWriter(_output);
  }

  final OutputMemoryStream _output = OutputMemoryStream();
  ProjectZipWriter? _writer;

  @override
  Future<void> addDirectory(String path) async => _writer!.addDirectory(path);

  @override
  Future<void> addFile(String path, Uint8List bytes) async =>
      _writer!.addFile(path, bytes);

  @override
  Future<ProjectZipArchive> finish() async {
    _writer!.end();
    return ProjectZipBytes(_output.getBytes());
  }

  @override
  Future<void> close() async => _writer = null;
}
